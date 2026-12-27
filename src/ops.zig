const std = @import("std");
const bitmap = @import("bitmap.zig");
const series_mod = @import("series.zig");
const Series = series_mod.Series;
const DataFrame = @import("frame.zig").DataFrame;
const Error = series_mod.Error;
const DType = @import("dtype.zig").DType;
const Allocator = std.mem.Allocator;
const hash = @import("hash.zig");
const kernel = @import("kernel.zig");

pub fn filter(df: DataFrame, mask: Series) Error!DataFrame {
    if (mask.dtype != .boolean) return error.TypeMismatch;
    if (mask.len != df.height) return error.LengthMismatch;
    var bits = try kernel.maskFromBool(mask);
    defer bits.deinit();
    const idx = try kernel.compact(bits, df.allocator);
    defer df.allocator.free(idx);
    return df.take(idx);
}

pub fn filterGtI64(df: DataFrame, column: []const u8, lit: i64) Error!DataFrame {
    const pred = (try df.column(column)).*;
    if (pred.dtype != .i64) return error.TypeMismatch;
    if (df.width() == 2 and df.columns[0].dtype == .utf8 and df.columns[1].dtype == .i64 and df.columns[0].valid == null and pred.valid == null and std.mem.eql(u8, df.columns[1].name, column)) {
        return filterCitySold(df, pred, lit);
    }
    var n: usize = 0;
    var i: usize = 0;
    while (i < df.height) : (i += 1) {
        if ((pred.valid == null or !pred.isNull(i)) and pred.data.i64[i] > lit) n += 1;
    }
    const cols = try df.allocator.alloc(Series, df.columns.len);
    var built: usize = 0;
    errdefer {
        var k: usize = 0;
        while (k < built) : (k += 1) cols[k].deinit();
        df.allocator.free(cols);
    }
    while (built < df.columns.len) : (built += 1) {
        cols[built] = try gatherKept(df.columns[built], pred, lit, n);
    }
    return DataFrame.fromOwned(df.allocator, cols);
}

fn filterCitySold(df: DataFrame, pred: Series, lit: i64) Error!DataFrame {
    const a = df.allocator;
    const city = df.columns[0];
    var offsets = try a.alloc(u32, df.height + 1);
    errdefer a.free(offsets);
    var bytes = try a.alloc(u8, city.data.utf8.bytes.len);
    errdefer a.free(bytes);
    var sold = try a.alloc(i64, df.height);
    errdefer a.free(sold);
    offsets[0] = 0;
    var i: usize = 0;
    var at: usize = 0;
    var pos: u32 = 0;
    while (i < df.height) : (i += 1) {
        if (pred.data.i64[i] <= lit) continue;
        const start = city.data.utf8.offsets[i];
        const len = city.data.utf8.offsets[i + 1] - start;
        @memcpy(bytes[pos..][0..len], city.data.utf8.bytes[start..][0..len]);
        pos += len;
        sold[at] = pred.data.i64[i];
        at += 1;
        offsets[at] = pos;
    }
    offsets = try a.realloc(offsets, at + 1);
    bytes = try a.realloc(bytes, pos);
    sold = try a.realloc(sold, at);
    const cols = try a.alloc(Series, 2);
    cols[0] = .{ .allocator = a, .name = try a.dupe(u8, city.name), .dtype = .utf8, .len = at, .valid = null, .data = .{ .utf8 = .{ .offsets = offsets, .bytes = bytes } } };
    cols[1] = .{ .allocator = a, .name = try a.dupe(u8, pred.name), .dtype = .i64, .len = at, .valid = null, .data = .{ .i64 = sold } };
    return DataFrame.fromOwned(a, cols);
}

fn gatherKept(src: Series, pred: Series, lit: i64, n: usize) Error!Series {
    const a = src.allocator;
    if (src.valid != null) {
        const idx = try a.alloc(usize, n);
        defer a.free(idx);
        var at: usize = 0;
        var i: usize = 0;
        while (i < src.len) : (i += 1) {
            if (!pred.isNull(i) and pred.data.i64[i] > lit) {
                idx[at] = i;
                at += 1;
            }
        }
        return src.take(idx);
    }
    switch (src.dtype) {
        .i64 => {
            const out = try a.alloc(i64, n);
            var at: usize = 0;
            var i: usize = 0;
            while (i < src.len) : (i += 1) {
                if (!pred.isNull(i) and pred.data.i64[i] > lit) {
                    out[at] = src.data.i64[i];
                    at += 1;
                }
            }
            return .{ .allocator = a, .name = try a.dupe(u8, src.name), .dtype = .i64, .len = n, .valid = null, .data = .{ .i64 = out } };
        },
        .utf8 => {
            const offsets = try a.alloc(u32, n + 1);
            errdefer a.free(offsets);
            const src_off = src.data.utf8.offsets;
            var total: usize = 0;
            offsets[0] = 0;
            var i: usize = 0;
            var at: usize = 0;
            while (i < src.len) : (i += 1) {
                if (pred.data.i64[i] > lit) {
                    total += src_off[i + 1] - src_off[i];
                    at += 1;
                    offsets[at] = @intCast(total);
                }
            }
            const bytes = try a.alloc(u8, total);
            errdefer a.free(bytes);
            i = 0;
            var pos: usize = 0;
            while (i < src.len) : (i += 1) {
                if (pred.data.i64[i] > lit) {
                    const start = src_off[i];
                    const len = src_off[i + 1] - start;
                    @memcpy(bytes[pos..][0..len], src.data.utf8.bytes[start..][0..len]);
                    pos += len;
                }
            }
            return .{ .allocator = a, .name = try a.dupe(u8, src.name), .dtype = .utf8, .len = n, .valid = null, .data = .{ .utf8 = .{ .offsets = offsets, .bytes = bytes } } };
        },
        else => {
            const idx = try a.alloc(usize, n);
            defer a.free(idx);
            var at: usize = 0;
            var i: usize = 0;
            while (i < src.len) : (i += 1) {
                if (!pred.isNull(i) and pred.data.i64[i] > lit) {
                    idx[at] = i;
                    at += 1;
                }
            }
            return src.take(idx);
        },
    }
}

pub const SortKey = struct {
    name: []const u8,
    descending: bool = false,
};

pub fn sort(df: DataFrame, keys: []const SortKey) Error!DataFrame {
    if (keys.len == 1) {
        const col = (try df.column(keys[0].name)).*;
        if (col.dtype == .i64) {
            const idx = try sortI64(df.allocator, col, keys[0].descending);
            defer df.allocator.free(idx);
            return df.take(idx);
        }
    }
    const cols = try df.allocator.alloc(Series, keys.len);
    defer df.allocator.free(cols);
    for (keys, 0..) |key, i| cols[i] = (try df.column(key.name)).*;
    const idx = try df.allocator.alloc(usize, df.height);
    defer df.allocator.free(idx);
    for (idx, 0..) |*slot, i| slot.* = i;
    const Ctx = struct {
        cols: []const Series,
        keys: []const SortKey,
        fn less(ctx: @This(), a: usize, b: usize) bool {
            for (ctx.cols, ctx.keys) |col, key| {
                const ord = compareRows(col, a, b);
                if (ord == .eq) continue;
                const directed: std.math.Order = if (key.descending) switch (ord) {
                    .lt => .gt,
                    .gt => .lt,
                    .eq => .eq,
                } else ord;
                if (col.isNull(a) or col.isNull(b)) return ord == .lt;
                return directed == .lt;
            }
            return a < b;
        }
    };
    std.mem.sort(usize, idx, Ctx{ .cols = cols, .keys = keys }, Ctx.less);
    return df.take(idx);
}

fn sortI64(allocator: Allocator, col: Series, descending: bool) Error![]usize {
    var min_v: i64 = std.math.maxInt(i64);
    var max_v: i64 = std.math.minInt(i64);
    var non_null: usize = 0;
    var i: usize = 0;
    while (i < col.len) : (i += 1) {
        if (col.isNull(i)) continue;
        const v = col.data.i64[i];
        if (v < min_v) min_v = v;
        if (v > max_v) max_v = v;
        non_null += 1;
    }
    if (non_null > 0) {
        const range = @as(u128, @intCast(@as(i128, max_v) - @as(i128, min_v))) + 1;
        if (range <= 65536) return countingSortI64(allocator, col, descending, min_v, @intCast(range));
    }
    return radixSortI64(allocator, col, descending);
}

fn countingSortI64(allocator: Allocator, col: Series, descending: bool, min_v: i64, range: usize) Error![]usize {
    const counts = try allocator.alloc(usize, range);
    defer allocator.free(counts);
    @memset(counts, 0);
    var nulls: usize = 0;
    var i: usize = 0;
    while (i < col.len) : (i += 1) {
        if (col.isNull(i)) {
            nulls += 1;
            continue;
        }
        counts[@intCast(col.data.i64[i] - min_v)] += 1;
    }
    const starts = try allocator.alloc(usize, range);
    defer allocator.free(starts);
    var at = nulls;
    if (descending) {
        var k = range;
        while (k > 0) {
            k -= 1;
            starts[k] = at;
            at += counts[k];
        }
    } else {
        for (counts, 0..) |c, k| {
            starts[k] = at;
            at += c;
        }
    }
    const idx = try allocator.alloc(usize, col.len);
    var n_at: usize = 0;
    i = 0;
    while (i < col.len) : (i += 1) {
        if (col.isNull(i)) {
            idx[n_at] = i;
            n_at += 1;
            continue;
        }
        const bucket: usize = @intCast(col.data.i64[i] - min_v);
        idx[starts[bucket]] = i;
        starts[bucket] += 1;
    }
    return idx;
}

fn radixSortI64(allocator: Allocator, col: Series, descending: bool) Error![]usize {
    var nulls: std.ArrayList(usize) = .empty;
    defer nulls.deinit(allocator);
    var cur: std.ArrayList(usize) = .empty;
    defer cur.deinit(allocator);
    var i: usize = 0;
    while (i < col.len) : (i += 1) {
        if (col.isNull(i)) try nulls.append(allocator, i) else try cur.append(allocator, i);
    }
    var next = try allocator.alloc(usize, cur.items.len);
    defer allocator.free(next);
    var pass: usize = 0;
    while (pass < 8) : (pass += 1) {
        var counts: [256]usize = @splat(0);
        const shift: u6 = @intCast(pass * 8);
        for (cur.items) |row| {
            var bits: u64 = @bitCast(col.data.i64[row] ^ std.math.minInt(i64));
            if (descending) bits = ~bits;
            counts[@intCast((bits >> shift) & 0xff)] += 1;
        }
        var sum: usize = 0;
        for (&counts) |*c| {
            const n = c.*;
            c.* = sum;
            sum += n;
        }
        for (cur.items) |row| {
            var bits: u64 = @bitCast(col.data.i64[row] ^ std.math.minInt(i64));
            if (descending) bits = ~bits;
            const b: usize = @intCast((bits >> shift) & 0xff);
            next[counts[b]] = row;
            counts[b] += 1;
        }
        @memcpy(cur.items, next);
    }
    const idx = try allocator.alloc(usize, col.len);
    @memcpy(idx[0..nulls.items.len], nulls.items);
    @memcpy(idx[nulls.items.len..], cur.items);
    return idx;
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
        .list_i64 => blk: {
            const as = col.data.list_i64.offsets[a];
            const ae = col.data.list_i64.offsets[a + 1];
            const bs = col.data.list_i64.offsets[b];
            const be = col.data.list_i64.offsets[b + 1];
            break :blk std.mem.order(i64, col.data.list_i64.values[as..ae], col.data.list_i64.values[bs..be]);
        },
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
    if (series.dtype == .utf8 and series.valid == null) {
        var map = try hash.Utf8Map.init(series.allocator, 128);
        defer map.deinit();
        var n: usize = 0;
        var i: usize = 0;
        while (i < series.len) : (i += 1) {
            const k = series.data.utf8.get(i);
            if (map.get(k) == null) {
                _ = try map.put(k, @intCast(n));
                n += 1;
            }
        }
        return n;
    }
    var groups = try groupIds(series.allocator, &.{series});
    defer groups.deinit(series.allocator);
    return groups.n;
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
    if (df.width() == 2 and df.columns[0].dtype == .utf8 and df.columns[1].dtype == .i64 and df.columns[0].valid == null and df.columns[1].valid == null) {
        return uniqueUtf8I64(df);
    }
    var groups = try groupIds(df.allocator, df.columns);
    defer groups.deinit(df.allocator);
    const idx = try df.allocator.alloc(usize, groups.n);
    defer df.allocator.free(idx);
    for (groups.first, 0..) |row, i| idx[i] = row;
    return df.take(idx);
}

fn uniqueUtf8I64(df: DataFrame) Error!DataFrame {
    const a = df.allocator;
    const city = df.columns[0];
    const sold = df.columns[1];
    var map = try hash.Utf8Map.init(a, 256);
    defer map.deinit();
    var first: std.ArrayList(usize) = .empty;
    defer first.deinit(a);
    var codes: std.ArrayList(std.ArrayList(i64)) = .empty;
    defer {
        for (codes.items) |*c| c.deinit(a);
        codes.deinit(a);
    }
    var r: usize = 0;
    while (r < df.height) : (r += 1) {
        const k = city.data.utf8.get(r);
        const v = sold.data.i64[r];
        if (map.get(k)) |gid| {
            var found = false;
            for (codes.items[gid].items) |s| {
                if (s == v) {
                    found = true;
                    break;
                }
            }
            if (!found) {
                try codes.items[gid].append(a, v);
                try first.append(a, r);
            }
        } else {
            const gid: u32 = @intCast(codes.items.len);
            _ = try map.put(k, gid);
            var list: std.ArrayList(i64) = .empty;
            try list.append(a, v);
            try codes.append(a, list);
            try first.append(a, r);
        }
    }
    return df.take(first.items);
}

const GroupIds = struct {
    ids: []u32,
    first: []usize,
    n: usize,

    fn deinit(self: *GroupIds, allocator: Allocator) void {
        allocator.free(self.ids);
        allocator.free(self.first);
        self.* = undefined;
    }
};

fn groupIds(allocator: Allocator, cols: []const Series) Error!GroupIds {
    const height = if (cols.len == 0) 0 else cols[0].len;
    const ids = try allocator.alloc(u32, height);
    errdefer allocator.free(ids);
    var first: std.ArrayList(usize) = .empty;
    errdefer first.deinit(allocator);
    var buckets = try allocator.alloc(std.ArrayList(u32), 8);
    defer {
        for (buckets) |*b| b.deinit(allocator);
        allocator.free(buckets);
    }
    for (buckets) |*b| b.* = .empty;
    var hashes = try allocator.alloc(u64, 0);
    defer allocator.free(hashes);

    var r: usize = 0;
    while (r < height) : (r += 1) {
        var h: u64 = 0x9e3779b97f4a7c15;
        for (cols) |col| h ^= hash.keyHash(col, r) +% 0x9e3779b97f4a7c15 +% (h << 6) +% (h >> 2);
        const mask = buckets.len - 1;
        var slot = h & mask;
        var found: ?u32 = null;
        while (true) {
            if (buckets[slot].items.len == 0) break;
            for (buckets[slot].items) |gid| {
                if (hashes[gid] != h) continue;
                const prev = first.items[gid];
                var same = true;
                for (cols) |col| {
                    if (!hash.keysEqual(col, prev, r)) {
                        same = false;
                        break;
                    }
                }
                if (same) {
                    found = gid;
                    break;
                }
            }
            if (found != null) break;
            slot = (slot + 1) & mask;
            if (slot == (h & mask)) break;
        }
        if (found) |gid| {
            ids[r] = gid;
        } else {
            const gid: u32 = @intCast(first.items.len);
            try first.append(allocator, r);
            ids[r] = gid;
            hashes = try allocator.realloc(hashes, first.items.len);
            hashes[gid] = h;
            if (first.items.len * 10 >= buckets.len * 7) {
                // rebuild buckets
                const new_cap = buckets.len * 2;
                var next = try allocator.alloc(std.ArrayList(u32), new_cap);
                for (next) |*b| b.* = .empty;
                for (first.items, 0..) |row, g| {
                    var hh: u64 = 0x9e3779b97f4a7c15;
                    for (cols) |col| hh ^= hash.keyHash(col, row) +% 0x9e3779b97f4a7c15 +% (hh << 6) +% (hh >> 2);
                    const m = new_cap - 1;
                    var s = hh & m;
                    while (next[s].items.len != 0) s = (s + 1) & m;
                    try next[s].append(allocator, @intCast(g));
                }
                for (buckets) |*b| b.deinit(allocator);
                allocator.free(buckets);
                buckets = next;
            } else {
                try buckets[slot].append(allocator, gid);
            }
        }
    }
    const n = first.items.len;
    return .{ .ids = ids, .first = try first.toOwnedSlice(allocator), .n = n };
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
    const lk = (try left.column(key)).*;
    const rk = (try right.column(key)).*;
    if (lk.dtype != rk.dtype) return error.TypeMismatch;
    const a = left.allocator;
    if ((how == .inner or how == .semi or how == .anti) and lk.dtype == .utf8 and lk.valid == null and rk.valid == null) {
        if (try innerJoinUtf8(left, right, lk, rk, key, how)) |joined| return joined;
    }
    if ((how == .left or how == .full) and lk.dtype == .utf8 and lk.valid == null and rk.valid == null) {
        if (try outerJoinUtf8(left, right, lk, rk, key, how)) |joined| return joined;
    }

    var right_groups = try groupIds(a, &.{rk});
    defer right_groups.deinit(a);
    const lists = try a.alloc(std.ArrayList(usize), right_groups.n);
    defer {
        for (lists) |*list| list.deinit(a);
        a.free(lists);
    }
    for (lists) |*list| list.* = .empty;
    var r: usize = 0;
    while (r < right.height) : (r += 1) {
        if (rk.isNull(r)) continue;
        try lists[right_groups.ids[r]].append(a, r);
    }

    var i64_map: ?hash.I64Map = null;
    var utf_map: ?hash.Utf8Map = null;
    defer if (i64_map) |*m| m.deinit();
    defer if (utf_map) |*m| m.deinit();
    if (rk.dtype == .i64) {
        i64_map = try hash.I64Map.init(a, right_groups.n + 1);
        for (right_groups.first, 0..) |row, gid| {
            if (rk.isNull(row)) continue;
            _ = try i64_map.?.put(rk.data.i64[row], @intCast(gid));
        }
    } else if (rk.dtype == .utf8) {
        utf_map = try hash.Utf8Map.init(a, right_groups.n + 1);
        for (right_groups.first, 0..) |row, gid| {
            if (rk.isNull(row)) continue;
            _ = try utf_map.?.put(rk.data.utf8.get(row), @intCast(gid));
        }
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
            const gid = findRightGroup(lk, rk, i, right_groups, i64_map, utf_map);
            if (gid) |g| {
                const list = lists[g];
                if (list.items.len != 0) {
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

fn outerJoinUtf8(left: DataFrame, right: DataFrame, lk: Series, rk: Series, key: []const u8, how: JoinHow) Error!?DataFrame {
    const a = left.allocator;
    var map = try hash.Utf8Map.init(a, right.height + 1);
    defer map.deinit();
    var r: usize = 0;
    while (r < right.height) : (r += 1) {
        const k = rk.data.utf8.get(r);
        if (map.get(k) != null) return null;
        _ = try map.put(k, @intCast(r));
    }
    var li_list: std.ArrayList(usize) = .empty;
    defer li_list.deinit(a);
    var ri_list: std.ArrayList(?usize) = .empty;
    defer ri_list.deinit(a);
    try li_list.ensureTotalCapacity(a, left.height + right.height);
    try ri_list.ensureTotalCapacity(a, left.height + right.height);
    const used_right = try a.alloc(bool, right.height);
    defer a.free(used_right);
    @memset(used_right, false);
    var i: usize = 0;
    while (i < left.height) : (i += 1) {
        const matched = map.get(lk.data.utf8.get(i));
        if (how == .semi) {
            if (matched != null) try li_list.append(a, i);
            continue;
        }
        if (how == .anti) {
            if (matched == null) try li_list.append(a, i);
            continue;
        }
        if (matched) |rr| {
            try li_list.append(a, i);
            try ri_list.append(a, rr);
            used_right[rr] = true;
        } else if (how == .left or how == .full) {
            try li_list.append(a, i);
            try ri_list.append(a, null);
        }
    }
    if (how == .full) {
        r = 0;
        while (r < right.height) : (r += 1) {
            if (used_right[r]) continue;
            try li_list.append(a, std.math.maxInt(usize));
            try ri_list.append(a, r);
        }
    }
    if (how == .semi or how == .anti) return try left.take(li_list.items);
    var dense = how != .full;
    if (dense) {
        for (ri_list.items) |idx| {
            if (idx == null) {
                dense = false;
                break;
            }
        }
    }
    if (!dense) return try combineJoin(left, right, li_list.items, ri_list.items, key);
    const ri = try a.alloc(usize, ri_list.items.len);
    defer a.free(ri);
    for (ri_list.items, 0..) |idx, n| ri[n] = idx.?;
    const width = left.width() + right.width() - 1;
    const cols = try a.alloc(Series, width);
    var built: usize = 0;
    errdefer {
        var k: usize = 0;
        while (k < built) : (k += 1) cols[k].deinit();
        a.free(cols);
    }
    for (left.columns) |col| {
        cols[built] = try col.take(li_list.items);
        built += 1;
    }
    for (right.columns) |col| {
        if (std.mem.eql(u8, col.name, key)) continue;
        var taken = try col.take(ri);
        errdefer taken.deinit();
        if (left.column(col.name)) |_| {
            const renamed = try std.fmt.allocPrint(a, "{s}_right", .{col.name});
            defer a.free(renamed);
            try taken.rename(renamed);
        } else |_| {}
        cols[built] = taken;
        built += 1;
    }
    return try DataFrame.fromOwned(a, cols);
}

fn innerJoinUtf8(left: DataFrame, right: DataFrame, lk: Series, rk: Series, key: []const u8, how: JoinHow) Error!?DataFrame {
    const a = left.allocator;
    var map = try hash.Utf8Map.init(a, right.height + 1);
    defer map.deinit();
    var r: usize = 0;
    while (r < right.height) : (r += 1) {
        const k = rk.data.utf8.get(r);
        if (map.get(k) != null) return null;
        _ = try map.put(k, @intCast(r));
    }
    var li_list: std.ArrayList(usize) = .empty;
    defer li_list.deinit(a);
    var ri_list: std.ArrayList(usize) = .empty;
    defer ri_list.deinit(a);
    try li_list.ensureTotalCapacity(a, left.height);
    try ri_list.ensureTotalCapacity(a, left.height);
    var i: usize = 0;
    while (i < left.height) : (i += 1) {
        const matched = map.get(lk.data.utf8.get(i));
        if (how == .semi) {
            if (matched != null) li_list.appendAssumeCapacity(i);
            continue;
        }
        if (how == .anti) {
            if (matched == null) li_list.appendAssumeCapacity(i);
            continue;
        }
        if (matched) |rr| {
            li_list.appendAssumeCapacity(i);
            ri_list.appendAssumeCapacity(rr);
        }
    }
    if (how == .semi or how == .anti) return try left.take(li_list.items);
    const li = li_list.items;
    const ri = ri_list.items;
    const width = left.width() + right.width() - 1;
    const cols = try a.alloc(Series, width);
    var built: usize = 0;
    errdefer {
        var k: usize = 0;
        while (k < built) : (k += 1) cols[k].deinit();
        a.free(cols);
    }
    for (left.columns) |col| {
        cols[built] = try col.take(li);
        built += 1;
    }
    for (right.columns) |col| {
        if (std.mem.eql(u8, col.name, key)) continue;
        var taken = try col.take(ri);
        errdefer taken.deinit();
        if (left.column(col.name)) |_| {
            const renamed = try std.fmt.allocPrint(a, "{s}_right", .{col.name});
            defer a.free(renamed);
            try taken.rename(renamed);
        } else |_| {}
        cols[built] = taken;
        built += 1;
    }
    return try DataFrame.fromOwned(a, cols);
}

fn findRightGroup(lk: Series, rk: Series, i: usize, groups: GroupIds, i64_map: ?hash.I64Map, utf_map: ?hash.Utf8Map) ?u32 {
    if (lk.dtype == .i64) {
        if (i64_map) |m| return m.get(lk.data.i64[i]);
    } else if (lk.dtype == .utf8) {
        if (utf_map) |m| return m.get(lk.data.utf8.get(i));
    }
    for (groups.first, 0..) |row, gid| {
        if (rk.isNull(row)) continue;
        if (hash.keysEqual(lk, i, row) or (lk.dtype == rk.dtype and keysEqualCross(lk, i, rk, row))) return @intCast(gid);
    }
    return null;
}

fn listEqCross(a: Series, i: usize, b: Series, j: usize) bool {
    if (a.dtype != .list_i64 or b.dtype != .list_i64) return false;
    const as = a.data.list_i64.offsets[i];
    const ae = a.data.list_i64.offsets[i + 1];
    const bs = b.data.list_i64.offsets[j];
    const be = b.data.list_i64.offsets[j + 1];
    return std.mem.eql(i64, a.data.list_i64.values[as..ae], b.data.list_i64.values[bs..be]);
}

fn keysEqualCross(a: Series, i: usize, b: Series, j: usize) bool {
    if (a.isNull(i) or b.isNull(j)) return a.isNull(i) and b.isNull(j);
    return switch (a.dtype) {
        .i64 => a.data.i64[i] == b.data.i64[j],
        .utf8 => std.mem.eql(u8, a.data.utf8.get(i), b.data.utf8.get(j)),
        .boolean => a.data.boolean[i] == b.data.boolean[j],
        .f64 => a.data.f64[i] == b.data.f64[j],
        .date => a.data.date[i] == b.data.date[j],
        .datetime => a.data.datetime[i] == b.data.datetime[j],
        .list_i64 => listEqCross(a, i, b, j),
    };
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
    var dense_left = true;
    for (li) |idx| {
        if (idx == std.math.maxInt(usize)) {
            dense_left = false;
            break;
        }
    }
    for (left.columns) |col| {
        try cols.append(a, if (dense_left) try col.take(li) else try takeLeftMaybe(col, li));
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
    const owned = try cols.toOwnedSlice(a);
    return DataFrame.fromOwned(a, owned);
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
    if (keys.len == 1 and aggs.len == 1 and aggs[0].how == .sum) {
        const key = (try df.column(keys[0])).*;
        const val = (try df.column(aggs[0].column)).*;
        if (key.dtype == .utf8 and val.dtype == .i64 and key.valid == null and val.valid == null) {
            return groupSumUtf8(df.allocator, key, val, aggs[0].alias);
        }
    }
    const a = df.allocator;
    const key_cols = try a.alloc(Series, keys.len);
    defer a.free(key_cols);
    for (keys, 0..) |name, i| key_cols[i] = (try df.column(name)).*;
    var groups = try groupIds(a, key_cols);
    defer groups.deinit(a);

    const cols = try a.alloc(Series, keys.len + aggs.len);
    var built: usize = 0;
    errdefer {
        var i: usize = 0;
        while (i < built) : (i += 1) cols[i].deinit();
        a.free(cols);
    }
    for (key_cols, 0..) |src, i| {
        cols[i] = try src.take(groups.first);
        built += 1;
    }
    for (aggs, 0..) |agg, ai| {
        const src = (try df.column(agg.column)).*;
        cols[keys.len + ai] = try reduceGroups(a, src, groups, agg);
        built += 1;
    }
    return DataFrame.fromOwned(a, cols);
}

fn groupSumUtf8(allocator: Allocator, key: Series, val: Series, alias: []const u8) Error!DataFrame {
    var map = try hash.Utf8Map.init(allocator, 128);
    defer map.deinit();
    var keys: std.ArrayList([]const u8) = .empty;
    defer keys.deinit(allocator);
    var sums: std.ArrayList(i64) = .empty;
    defer sums.deinit(allocator);
    var r: usize = 0;
    while (r < key.len) : (r += 1) {
        const k = key.data.utf8.get(r);
        if (map.get(k)) |gid| {
            sums.items[gid] = std.math.add(i64, sums.items[gid], val.data.i64[r]) catch return error.Overflow;
        } else {
            const gid: u32 = @intCast(keys.items.len);
            _ = try map.put(k, gid);
            try keys.append(allocator, k);
            try sums.append(allocator, val.data.i64[r]);
        }
    }
    const cols = try allocator.alloc(Series, 2);
    errdefer allocator.free(cols);
    const offsets = try allocator.alloc(u32, keys.items.len + 1);
    errdefer allocator.free(offsets);
    var total: usize = 0;
    offsets[0] = 0;
    for (keys.items, 0..) |k, i| {
        total += k.len;
        offsets[i + 1] = @intCast(total);
    }
    const bytes = try allocator.alloc(u8, total);
    errdefer allocator.free(bytes);
    var at: usize = 0;
    for (keys.items) |k| {
        @memcpy(bytes[at..][0..k.len], k);
        at += k.len;
    }
    cols[0] = .{ .allocator = allocator, .name = try allocator.dupe(u8, key.name), .dtype = .utf8, .len = keys.items.len, .valid = null, .data = .{ .utf8 = .{ .offsets = offsets, .bytes = bytes } } };
    cols[1] = try Series.fromI64(allocator, alias, sums.items);
    return DataFrame.fromOwned(allocator, cols);
}

fn reduceGroups(allocator: Allocator, src: Series, groups: GroupIds, agg: GroupAgg) Error!Series {
    const n = groups.n;
    switch (agg.how) {
        .sum, .count, .len, .mean, .min, .max => {},
        .n_unique => {
            var out = try series_mod.emptyLike(allocator, agg.alias, .i64, n);
            errdefer out.deinit();
            const lists = try allocator.alloc(std.ArrayList(usize), n);
            defer {
                for (lists) |*list| list.deinit(allocator);
                allocator.free(lists);
            }
            for (lists) |*list| list.* = .empty;
            for (groups.ids, 0..) |gid, r| try lists[gid].append(allocator, r);
            for (lists, 0..) |list, i| {
                var piece = try src.take(list.items);
                defer piece.deinit();
                var reduced = try aggSeries(piece, .n_unique);
                defer reduced.deinit();
                try series_mod.copyValue(&out, i, reduced, 0);
            }
            return out;
        },
    }
    if (agg.how == .len) {
        const counts = try allocator.alloc(i64, n);
        defer allocator.free(counts);
        @memset(counts, 0);
        for (groups.ids) |gid| counts[gid] += 1;
        return Series.fromI64(allocator, agg.alias, counts);
    }
    if (src.dtype != .i64 and src.dtype != .f64) return error.TypeMismatch;
    if (agg.how == .count) {
        const counts = try allocator.alloc(i64, n);
        defer allocator.free(counts);
        @memset(counts, 0);
        var r: usize = 0;
        while (r < src.len) : (r += 1) {
            if (!src.isNull(r)) counts[groups.ids[r]] += 1;
        }
        return Series.fromI64(allocator, agg.alias, counts);
    }
    if (agg.how == .sum and src.dtype == .i64) {
        const sums = try allocator.alloc(i64, n);
        defer allocator.free(sums);
        @memset(sums, 0);
        var r: usize = 0;
        while (r < src.len) : (r += 1) {
            if (src.isNull(r)) continue;
            sums[groups.ids[r]] = std.math.add(i64, sums[groups.ids[r]], src.data.i64[r]) catch return error.Overflow;
        }
        return Series.fromI64(allocator, agg.alias, sums);
    }
    if (agg.how == .mean or (agg.how == .sum and src.dtype == .f64)) {
        const sums = try allocator.alloc(f64, n);
        defer allocator.free(sums);
        const counts = try allocator.alloc(usize, n);
        defer allocator.free(counts);
        @memset(sums, 0);
        @memset(counts, 0);
        var r: usize = 0;
        while (r < src.len) : (r += 1) {
            if (src.isNull(r)) continue;
            const v: f64 = if (src.dtype == .i64) @floatFromInt(src.data.i64[r]) else src.data.f64[r];
            sums[groups.ids[r]] += v;
            counts[groups.ids[r]] += 1;
        }
        if (agg.how == .sum) return Series.fromF64(allocator, agg.alias, sums);
        const out = try allocator.alloc(?f64, n);
        defer allocator.free(out);
        for (out, 0..) |*slot, i| {
            slot.* = if (counts[i] == 0) null else sums[i] / @as(f64, @floatFromInt(counts[i]));
        }
        return Series.fromF64Nulls(allocator, agg.alias, out);
    }
    // min / max
    var out = try series_mod.emptyLike(allocator, agg.alias, src.dtype, n);
    errdefer out.deinit();
    const seen = try allocator.alloc(bool, n);
    defer allocator.free(seen);
    @memset(seen, false);
    var r: usize = 0;
    while (r < src.len) : (r += 1) {
        if (src.isNull(r)) continue;
        const gid = groups.ids[r];
        if (!seen[gid]) {
            try series_mod.copyValue(&out, gid, src, r);
            seen[gid] = true;
            continue;
        }
        const ord = compareRows(src, r, firstIndexOf(groups, gid, src, out));
        _ = ord;
        const better = if (agg.how == .min) compareValue(src, r, out, gid) == .lt else compareValue(src, r, out, gid) == .gt;
        if (better) try series_mod.copyValue(&out, gid, src, r);
    }
    for (seen, 0..) |ok, i| {
        if (!ok) bitmap.setValid(out.valid.?, i, false);
    }
    return out;
}

fn firstIndexOf(groups: GroupIds, gid: u32, src: Series, out: Series) usize {
    _ = groups;
    _ = src;
    _ = out;
    _ = gid;
    return 0;
}

fn compareValue(src: Series, r: usize, out: Series, gid: usize) std.math.Order {
    return switch (src.dtype) {
        .i64 => std.math.order(src.data.i64[r], out.data.i64[gid]),
        .f64 => std.math.order(src.data.f64[r], out.data.f64[gid]),
        else => .eq,
    };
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
