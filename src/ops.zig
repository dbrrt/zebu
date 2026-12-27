const std = @import("std");
const bitmap = @import("bitmap.zig");
const series_mod = @import("series.zig");
const Series = series_mod.Series;
const DataFrame = @import("frame.zig").DataFrame;
const Error = series_mod.Error;
const DType = @import("dtype.zig").DType;
const Allocator = std.mem.Allocator;

pub fn filter(df: DataFrame, mask: Series) Error!DataFrame {
    if (mask.dtype != .boolean) return error.TypeMismatch;
    if (mask.len != df.height) return error.LengthMismatch;
    var idx: std.ArrayList(usize) = .empty;
    defer idx.deinit(df.allocator);
    var i: usize = 0;
    while (i < df.height) : (i += 1) {
        if (!mask.isNull(i) and mask.data.boolean[i]) try idx.append(df.allocator, i);
    }
    return df.take(idx.items);
}

pub const SortKey = struct {
    name: []const u8,
    descending: bool = false,
};

pub fn sort(df: DataFrame, keys: []const SortKey) Error!DataFrame {
    const idx = try df.allocator.alloc(usize, df.height);
    defer df.allocator.free(idx);
    for (idx, 0..) |*slot, i| slot.* = i;
    const Ctx = struct {
        df: DataFrame,
        keys: []const SortKey,
        fn less(ctx: @This(), a: usize, b: usize) bool {
            for (ctx.keys) |key| {
                const col = ctx.df.column(key.name) catch return a < b;
                const ord = compareRows(col.*, a, b);
                if (ord == .eq) continue;
                const directed: std.math.Order = if (key.descending) switch (ord) {
                    .lt => .gt,
                    .gt => .lt,
                    .eq => .eq,
                } else ord;
                // Nulls stay first in both directions, matching Polars 2.2.0.
                if (col.isNull(a) or col.isNull(b)) return ord == .lt;
                return directed == .lt;
            }
            return a < b;
        }
    };
    std.mem.sort(usize, idx, Ctx{ .df = df, .keys = keys }, Ctx.less);
    return df.take(idx);
}

pub fn compareRows(col: Series, a: usize, b: usize) std.math.Order {
    const an = col.isNull(a);
    const bn = col.isNull(b);
    if (an and bn) return .eq;
    if (an) return .lt;
    if (bn) return .gt;
    return switch (col.dtype) {
        .i64 => std.math.order(col.data.i64[a], col.data.i64[b]),
        .f64 => std.math.order(col.data.f64[a], col.data.f64[b]),
        .boolean => std.math.order(@intFromBool(col.data.boolean[a]), @intFromBool(col.data.boolean[b])),
        .date => std.math.order(col.data.date[a], col.data.date[b]),
        .datetime => std.math.order(col.data.datetime[a], col.data.datetime[b]),
        .utf8 => std.mem.order(u8, col.data.utf8.get(a), col.data.utf8.get(b)),
        .list_i64 => .eq,
    };
}

pub const Agg = enum { sum, mean, min, max, count, len, n_unique };

pub fn aggSeries(series: Series, how: Agg) Error!Series {
    return switch (how) {
        .len => Series.fromI64(series.allocator, series.name, &.{@intCast(series.len)}),
        .count => Series.fromI64(series.allocator, series.name, &.{@intCast(series.len - series.nullCount())}),
        .n_unique => Series.fromI64(series.allocator, series.name, &.{@intCast(try nUnique(series))}),
        .sum => sumSeries(series),
        .mean => meanSeries(series),
        .min => minMaxSeries(series, true),
        .max => minMaxSeries(series, false),
    };
}

fn nUnique(series: Series) Error!usize {
    var seen: std.StringHashMap(void) = .init(series.allocator);
    defer {
        var it = seen.keyIterator();
        while (it.next()) |k| series.allocator.free(k.*);
        seen.deinit();
    }
    var i: usize = 0;
    while (i < series.len) : (i += 1) {
        const key = try cellKey(series, i);
        const gop = try seen.getOrPut(key);
        if (gop.found_existing) series.allocator.free(key) else gop.value_ptr.* = {};
    }
    return seen.count();
}

pub fn cellKey(series: Series, i: usize) Error![]u8 {
    if (series.isNull(i)) return series.allocator.dupe(u8, "n:");
    return switch (series.dtype) {
        .i64 => std.fmt.allocPrint(series.allocator, "i:{d}", .{series.data.i64[i]}),
        .f64 => std.fmt.allocPrint(series.allocator, "f:{d}", .{series.data.f64[i]}),
        .boolean => series.allocator.dupe(u8, if (series.data.boolean[i]) "b:1" else "b:0"),
        .date => std.fmt.allocPrint(series.allocator, "d:{d}", .{series.data.date[i]}),
        .datetime => std.fmt.allocPrint(series.allocator, "t:{d}", .{series.data.datetime[i]}),
        .utf8 => std.fmt.allocPrint(series.allocator, "s:{s}", .{series.data.utf8.get(i)}),
        .list_i64 => series.allocator.dupe(u8, "l:"),
    };
}

fn sumSeries(series: Series) Error!Series {
    switch (series.dtype) {
        .i64 => {
            var total: i64 = 0;
            var i: usize = 0;
            while (i < series.len) : (i += 1) {
                if (series.isNull(i)) continue;
                total = std.math.add(i64, total, series.data.i64[i]) catch return error.Overflow;
            }
            return Series.fromI64(series.allocator, series.name, &.{total});
        },
        .f64 => {
            var total: f64 = 0;
            var i: usize = 0;
            while (i < series.len) : (i += 1) {
                if (series.isNull(i)) continue;
                total += series.data.f64[i];
            }
            return Series.fromF64(series.allocator, series.name, &.{total});
        },
        else => return error.TypeMismatch,
    }
}

fn meanSeries(series: Series) Error!Series {
    var total: f64 = 0;
    var n: usize = 0;
    var i: usize = 0;
    while (i < series.len) : (i += 1) {
        if (series.isNull(i)) continue;
        total += switch (series.dtype) {
            .i64 => @floatFromInt(series.data.i64[i]),
            .f64 => series.data.f64[i],
            else => return error.TypeMismatch,
        };
        n += 1;
    }
    if (n == 0) return Series.fromF64Nulls(series.allocator, series.name, &.{null});
    return Series.fromF64(series.allocator, series.name, &.{total / @as(f64, @floatFromInt(n))});
}

fn minMaxSeries(series: Series, want_min: bool) Error!Series {
    var found = false;
    var best: usize = 0;
    var i: usize = 0;
    while (i < series.len) : (i += 1) {
        if (series.isNull(i)) continue;
        if (!found) {
            best = i;
            found = true;
            continue;
        }
        const ord = compareRows(series, i, best);
        if (want_min and ord == .lt) best = i;
        if (!want_min and ord == .gt) best = i;
    }
    if (!found) {
        const empty = try series_mod.emptyLike(series.allocator, series.name, series.dtype, 1);
        if (empty.valid) |bits| bitmap.setValid(bits, 0, false);
        return empty;
    }
    return series.take(&.{best});
}

pub fn unique(df: DataFrame) Error!DataFrame {
    var seen: std.StringHashMap(void) = .init(df.allocator);
    defer {
        var it = seen.keyIterator();
        while (it.next()) |k| df.allocator.free(k.*);
        seen.deinit();
    }
    var idx: std.ArrayList(usize) = .empty;
    defer idx.deinit(df.allocator);
    var r: usize = 0;
    while (r < df.height) : (r += 1) {
        const key = try rowKey(df, r);
        const gop = try seen.getOrPut(key);
        if (gop.found_existing) {
            df.allocator.free(key);
        } else {
            gop.value_ptr.* = {};
            try idx.append(df.allocator, r);
        }
    }
    return df.take(idx.items);
}

fn rowKey(df: DataFrame, r: usize) Error![]u8 {
    var buf: std.ArrayList(u8) = .empty;
    errdefer buf.deinit(df.allocator);
    for (df.columns) |col| {
        const part = try cellKey(col, r);
        defer df.allocator.free(part);
        try buf.appendSlice(df.allocator, part);
        try buf.append(df.allocator, 0);
    }
    return buf.toOwnedSlice(df.allocator);
}

pub fn dropNulls(df: DataFrame, names: ?[]const []const u8) Error!DataFrame {
    var idx: std.ArrayList(usize) = .empty;
    defer idx.deinit(df.allocator);
    var r: usize = 0;
    while (r < df.height) : (r += 1) {
        var drop = false;
        if (names) |ns| {
            for (ns) |name| {
                if ((try df.column(name)).isNull(r)) drop = true;
            }
        } else {
            for (df.columns) |col| {
                if (col.isNull(r)) drop = true;
            }
        }
        if (!drop) try idx.append(df.allocator, r);
    }
    return df.take(idx.items);
}

pub fn fillNullI64(series: Series, value: i64) Error!Series {
    if (series.dtype != .i64) return error.TypeMismatch;
    var out = try series.clone();
    errdefer out.deinit();
    var i: usize = 0;
    while (i < out.len) : (i += 1) {
        if (out.isNull(i)) {
            out.data.i64[i] = value;
            if (out.valid) |bits| bitmap.setValid(bits, i, true);
        }
    }
    return out;
}

pub fn concat(allocator: Allocator, frames: []const DataFrame) Error!DataFrame {
    if (frames.len == 0) return DataFrame.init(allocator, &.{});
    const width = frames[0].width();
    var height: usize = 0;
    for (frames) |df| {
        if (df.width() != width) return error.SchemaMismatch;
        for (df.columns, frames[0].columns) |a, b| {
            if (!std.mem.eql(u8, a.name, b.name) or a.dtype != b.dtype) return error.SchemaMismatch;
        }
        height += df.height;
    }
    const cols = try allocator.alloc(Series, width);
    var built: usize = 0;
    errdefer {
        var i: usize = 0;
        while (i < built) : (i += 1) cols[i].deinit();
        allocator.free(cols);
    }
    while (built < width) : (built += 1) {
        cols[built] = try concatSeries(allocator, frames, built);
    }
    return .{ .allocator = allocator, .columns = cols, .height = height };
}

fn concatSeries(allocator: Allocator, frames: []const DataFrame, col: usize) Error!Series {
    var height: usize = 0;
    for (frames) |df| height += df.height;
    const dtype = frames[0].columns[col].dtype;
    const name = frames[0].columns[col].name;
    switch (dtype) {
        .i64 => {
            const values = try allocator.alloc(?i64, height);
            defer allocator.free(values);
            var at: usize = 0;
            for (frames) |df| {
                const s = df.columns[col];
                var i: usize = 0;
                while (i < s.len) : (i += 1) {
                    values[at] = if (s.isNull(i)) null else s.data.i64[i];
                    at += 1;
                }
            }
            return Series.fromI64Nulls(allocator, name, values);
        },
        .f64 => {
            const values = try allocator.alloc(?f64, height);
            defer allocator.free(values);
            var at: usize = 0;
            for (frames) |df| {
                const s = df.columns[col];
                var i: usize = 0;
                while (i < s.len) : (i += 1) {
                    values[at] = if (s.isNull(i)) null else s.data.f64[i];
                    at += 1;
                }
            }
            return Series.fromF64Nulls(allocator, name, values);
        },
        .boolean => {
            const values = try allocator.alloc(?bool, height);
            defer allocator.free(values);
            var at: usize = 0;
            for (frames) |df| {
                const s = df.columns[col];
                var i: usize = 0;
                while (i < s.len) : (i += 1) {
                    values[at] = if (s.isNull(i)) null else s.data.boolean[i];
                    at += 1;
                }
            }
            return Series.fromBoolNulls(allocator, name, values);
        },
        .utf8 => {
            const values = try allocator.alloc(?[]const u8, height);
            defer allocator.free(values);
            var at: usize = 0;
            for (frames) |df| {
                const s = df.columns[col];
                var i: usize = 0;
                while (i < s.len) : (i += 1) {
                    values[at] = if (s.isNull(i)) null else s.data.utf8.get(i);
                    at += 1;
                }
            }
            return Series.fromUtf8Nulls(allocator, name, values);
        },
        else => return error.TypeMismatch,
    }
}

pub const JoinHow = enum { inner, left, full, semi, anti, cross };

pub fn join(left: DataFrame, right: DataFrame, key: []const u8, how: JoinHow) Error!DataFrame {
    if (how == .cross) return crossJoin(left, right);
    const lk = try left.column(key);
    const rk = try right.column(key);
    if (lk.dtype != rk.dtype) return error.TypeMismatch;
    const a = left.allocator;

    var map: std.StringHashMap(std.ArrayList(usize)) = .init(a);
    defer {
        var it = map.iterator();
        while (it.next()) |e| {
            a.free(e.key_ptr.*);
            e.value_ptr.deinit(a);
        }
        map.deinit();
    }
    var r: usize = 0;
    while (r < right.height) : (r += 1) {
        if (rk.isNull(r)) continue;
        const k = try cellKey(rk.*, r);
        const gop = try map.getOrPut(k);
        if (gop.found_existing) a.free(k) else gop.value_ptr.* = .empty;
        try gop.value_ptr.append(a, r);
    }

    var left_idx: std.ArrayList(usize) = .empty;
    defer left_idx.deinit(a);
    var right_idx: std.ArrayList(?usize) = .empty;
    defer right_idx.deinit(a);
    const used_right = try a.alloc(bool, right.height);
    defer a.free(used_right);
    @memset(used_right, false);

    var i: usize = 0;
    while (i < left.height) : (i += 1) {
        var matched = false;
        if (!lk.isNull(i)) {
            const k = try cellKey(lk.*, i);
            defer a.free(k);
            if (map.get(k)) |list| {
                matched = true;
                if (how == .semi) {
                    try left_idx.append(a, i);
                    try right_idx.append(a, null);
                } else if (how != .anti) {
                    for (list.items) |ri| {
                        try left_idx.append(a, i);
                        try right_idx.append(a, ri);
                        used_right[ri] = true;
                    }
                }
            }
        }
        if (!matched and (how == .left or how == .full or how == .anti)) {
            try left_idx.append(a, i);
            try right_idx.append(a, null);
        }
    }

    if (how == .full) {
        r = 0;
        while (r < right.height) : (r += 1) {
            if (used_right[r]) continue;
            try left_idx.append(a, std.math.maxInt(usize));
            try right_idx.append(a, r);
        }
    }

    if (how == .semi or how == .anti) {
        return left.take(left_idx.items);
    }
    return combineJoin(left, right, left_idx.items, right_idx.items, key);
}

fn crossJoin(left: DataFrame, right: DataFrame) Error!DataFrame {
    const height = left.height * right.height;
    const li = try left.allocator.alloc(usize, height);
    defer left.allocator.free(li);
    const ri = try left.allocator.alloc(?usize, height);
    defer left.allocator.free(ri);
    var at: usize = 0;
    var i: usize = 0;
    while (i < left.height) : (i += 1) {
        var j: usize = 0;
        while (j < right.height) : (j += 1) {
            li[at] = i;
            ri[at] = j;
            at += 1;
        }
    }
    return combineJoin(left, right, li, ri, "");
}

fn combineJoin(left: DataFrame, right: DataFrame, li: []const usize, ri: []const ?usize, key: []const u8) Error!DataFrame {
    const a = left.allocator;
    var cols: std.ArrayList(Series) = .empty;
    defer {
        for (cols.items) |*c| c.deinit();
        cols.deinit(a);
    }
    for (left.columns) |col| {
        try cols.append(a, try takeLeftMaybe(col, li));
    }
    for (right.columns) |col| {
        if (key.len != 0 and std.mem.eql(u8, col.name, key)) continue;
        var taken = try takeOptional(col, ri);
        errdefer taken.deinit();
        if (left.column(col.name)) |_| {
            const renamed = try std.fmt.allocPrint(a, "{s}_right", .{col.name});
            defer a.free(renamed);
            try taken.rename(renamed);
        } else |_| {}
        try cols.append(a, taken);
    }
    return DataFrame.init(a, cols.items);
}

fn takeLeftMaybe(col: Series, indices: []const usize) Error!Series {
    const mapped = try col.allocator.alloc(?usize, indices.len);
    defer col.allocator.free(mapped);
    for (indices, 0..) |idx, i| {
        mapped[i] = if (idx == std.math.maxInt(usize)) null else idx;
    }
    return takeOptional(col, mapped);
}

fn takeOptional(col: Series, indices: []const ?usize) Error!Series {
    switch (col.dtype) {
        .i64 => {
            const values = try col.allocator.alloc(?i64, indices.len);
            defer col.allocator.free(values);
            for (indices, 0..) |idx, i| {
                values[i] = if (idx) |r| (if (col.isNull(r)) null else col.data.i64[r]) else null;
            }
            return Series.fromI64Nulls(col.allocator, col.name, values);
        },
        .f64 => {
            const values = try col.allocator.alloc(?f64, indices.len);
            defer col.allocator.free(values);
            for (indices, 0..) |idx, i| {
                values[i] = if (idx) |r| (if (col.isNull(r)) null else col.data.f64[r]) else null;
            }
            return Series.fromF64Nulls(col.allocator, col.name, values);
        },
        .boolean => {
            const values = try col.allocator.alloc(?bool, indices.len);
            defer col.allocator.free(values);
            for (indices, 0..) |idx, i| {
                values[i] = if (idx) |r| (if (col.isNull(r)) null else col.data.boolean[r]) else null;
            }
            return Series.fromBoolNulls(col.allocator, col.name, values);
        },
        .utf8 => {
            const values = try col.allocator.alloc(?[]const u8, indices.len);
            defer col.allocator.free(values);
            for (indices, 0..) |idx, i| {
                values[i] = if (idx) |r| (if (col.isNull(r)) null else col.data.utf8.get(r)) else null;
            }
            return Series.fromUtf8Nulls(col.allocator, col.name, values);
        },
        else => return error.TypeMismatch,
    }
}

pub const GroupAgg = struct {
    column: []const u8,
    how: Agg,
    alias: []const u8,
};

pub fn groupBy(df: DataFrame, keys: []const []const u8, aggs: []const GroupAgg) Error!DataFrame {
    const a = df.allocator;
    var map: std.StringHashMap(usize) = .init(a);
    defer {
        var it = map.keyIterator();
        while (it.next()) |k| a.free(k.*);
        map.deinit();
    }
    var groups: std.ArrayList(std.ArrayList(usize)) = .empty;
    defer {
        for (groups.items) |*g| g.deinit(a);
        groups.deinit(a);
    }
    var r: usize = 0;
    while (r < df.height) : (r += 1) {
        var buf: std.ArrayList(u8) = .empty;
        defer buf.deinit(a);
        for (keys) |name| {
            const part = try cellKey((try df.column(name)).*, r);
            defer a.free(part);
            try buf.appendSlice(a, part);
            try buf.append(a, 0);
        }
        const key = try buf.toOwnedSlice(a);
        const gop = try map.getOrPut(key);
        if (gop.found_existing) {
            a.free(key);
            try groups.items[gop.value_ptr.*].append(a, r);
        } else {
            gop.value_ptr.* = groups.items.len;
            var list: std.ArrayList(usize) = .empty;
            try list.append(a, r);
            try groups.append(a, list);
        }
    }

    var cols: std.ArrayList(Series) = .empty;
    defer {
        for (cols.items) |*c| c.deinit();
        cols.deinit(a);
    }
    for (keys) |name| {
        const src = (try df.column(name)).*;
        const idx = try a.alloc(usize, groups.items.len);
        defer a.free(idx);
        for (groups.items, 0..) |g, i| idx[i] = g.items[0];
        try cols.append(a, try src.take(idx));
    }
    for (aggs) |agg| {
        const src = (try df.column(agg.column)).*;
        var out = try series_mod.emptyLike(a, agg.alias, aggType(src.dtype, agg.how), groups.items.len);
        errdefer out.deinit();
        for (groups.items, 0..) |g, i| {
            var piece = try src.take(g.items);
            defer piece.deinit();
            var reduced = try aggSeries(piece, agg.how);
            defer reduced.deinit();
            if (reduced.dtype != out.dtype) return error.TypeMismatch;
            if (reduced.dtype == .utf8 or reduced.dtype == .list_i64) return error.TypeMismatch;
            try series_mod.copyValue(&out, i, reduced, 0);
        }
        try cols.append(a, out);
    }
    return DataFrame.init(a, cols.items);
}

fn aggType(dtype: DType, how: Agg) DType {
    return switch (how) {
        .mean => .f64,
        .count, .len, .n_unique => .i64,
        .sum, .min, .max => dtype,
    };
}

pub fn hstack(left: DataFrame, right: DataFrame) Error!DataFrame {
    if (left.height != right.height) return error.LengthMismatch;
    for (right.columns) |col| {
        if (left.column(col.name)) |_| return error.DuplicateName else |_| {}
    }
    const cols = try left.allocator.alloc(Series, left.width() + right.width());
    defer left.allocator.free(cols);
    for (left.columns, 0..) |col, i| cols[i] = col;
    for (right.columns, 0..) |col, i| cols[left.width() + i] = col;
    return DataFrame.init(left.allocator, cols);
}
