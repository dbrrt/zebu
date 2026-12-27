const std = @import("std");
const Series = @import("series.zig").Series;
const DataFrame = @import("frame.zig").DataFrame;
const Error = @import("series.zig").Error;
const ops = @import("ops.zig");
const bitmap = @import("bitmap.zig");
const Allocator = std.mem.Allocator;

pub fn windowSum(df: DataFrame, value: []const u8, partition: []const u8) Error!Series {
    const values = (try df.column(value)).*;
    const keys = (try df.column(partition)).*;
    if (values.dtype != .i64) return error.TypeMismatch;
    var sums: std.StringHashMap(i64) = .init(df.allocator);
    defer {
        var it = sums.keyIterator();
        while (it.next()) |k| df.allocator.free(k.*);
        sums.deinit();
    }
    var r: usize = 0;
    while (r < df.height) : (r += 1) {
        const key = try ops.cellKey(keys, r);
        const gop = try sums.getOrPut(key);
        if (gop.found_existing) df.allocator.free(key);
        const add: i64 = if (values.isNull(r)) 0 else values.data.i64[r];
        if (gop.found_existing) gop.value_ptr.* = std.math.add(i64, gop.value_ptr.*, add) catch return error.Overflow else gop.value_ptr.* = add;
    }
    const out = try df.allocator.alloc(i64, df.height);
    defer df.allocator.free(out);
    r = 0;
    while (r < df.height) : (r += 1) {
        const key = try ops.cellKey(keys, r);
        defer df.allocator.free(key);
        out[r] = sums.get(key) orelse 0;
    }
    return Series.fromI64(df.allocator, value, out);
}

pub fn rollingMean(series: Series, window: usize) Error!Series {
    if (series.dtype != .i64 and series.dtype != .f64) return error.TypeMismatch;
    const values = try series.allocator.alloc(?f64, series.len);
    defer series.allocator.free(values);
    var i: usize = 0;
    while (i < series.len) : (i += 1) {
        if (i + 1 < window) {
            values[i] = null;
            continue;
        }
        var sum: f64 = 0;
        var n: usize = 0;
        var j: usize = i + 1 - window;
        while (j <= i) : (j += 1) {
            if (series.isNull(j)) continue;
            sum += if (series.dtype == .i64) @floatFromInt(series.data.i64[j]) else series.data.f64[j];
            n += 1;
        }
        values[i] = if (n < window) null else sum / @as(f64, @floatFromInt(n));
    }
    return Series.fromF64Nulls(series.allocator, series.name, values);
}

pub fn fromLists(allocator: Allocator, name: []const u8, lists: []const ?[]const i64) Error!Series {
    var total: usize = 0;
    for (lists) |lst| if (lst) |v| {
        total += v.len;
    };
    const offsets = try allocator.alloc(u32, lists.len + 1);
    errdefer allocator.free(offsets);
    const values = try allocator.alloc(i64, total);
    errdefer allocator.free(values);
    const bits = try bitmap.allocAllValid(allocator, lists.len);
    errdefer allocator.free(bits);
    var any_null = false;
    var at: u32 = 0;
    offsets[0] = 0;
    for (lists, 0..) |lst, i| {
        if (lst) |v| {
            @memcpy(values[at..][0..v.len], v);
            at += @intCast(v.len);
        } else {
            bitmap.setValid(bits, i, false);
            any_null = true;
        }
        offsets[i + 1] = at;
    }
    if (!any_null) allocator.free(bits);
    return .{
        .allocator = allocator,
        .name = try allocator.dupe(u8, name),
        .dtype = .list_i64,
        .len = lists.len,
        .valid = if (any_null) bits else null,
        .data = .{ .list_i64 = .{ .offsets = offsets, .values = values, .child_valid = null } },
    };
}

pub fn explode(df: DataFrame, name: []const u8) Error!DataFrame {
    const col = (try df.column(name)).*;
    if (col.dtype != .list_i64) return error.TypeMismatch;
    var idx: std.ArrayList(usize) = .empty;
    defer idx.deinit(df.allocator);
    var elems: std.ArrayList(?i64) = .empty;
    defer elems.deinit(df.allocator);
    var r: usize = 0;
    while (r < df.height) : (r += 1) {
        if (col.isNull(r)) {
            try idx.append(df.allocator, r);
            try elems.append(df.allocator, null);
            continue;
        }
        const start = col.data.list_i64.offsets[r];
        const end = col.data.list_i64.offsets[r + 1];
        if (start == end) continue;
        var k = start;
        while (k < end) : (k += 1) {
            try idx.append(df.allocator, r);
            try elems.append(df.allocator, col.data.list_i64.values[k]);
        }
    }
    var exploded = try df.take(idx.items);
    errdefer exploded.deinit();
    var replacement = try Series.fromI64Nulls(df.allocator, name, elems.items);
    defer replacement.deinit();
    const at = try exploded.columnIndex(name);
    exploded.columns[at].deinit();
    exploded.columns[at] = try replacement.clone();
    return exploded;
}

pub fn asofJoin(left: DataFrame, right: DataFrame, key: []const u8) Error!DataFrame {
    const lk = (try left.column(key)).*;
    const rk = (try right.column(key)).*;
    if (lk.dtype != .i64 or rk.dtype != .i64) return error.TypeMismatch;
    var li = try left.allocator.alloc(usize, left.height);
    defer left.allocator.free(li);
    var ri = try left.allocator.alloc(?usize, left.height);
    defer left.allocator.free(ri);
    var r: usize = 0;
    var i: usize = 0;
    while (i < left.height) : (i += 1) {
        li[i] = i;
        ri[i] = null;
        if (lk.isNull(i)) continue;
        while (r < right.height and !rk.isNull(r) and rk.data.i64[r] <= lk.data.i64[i]) : (r += 1) {}
        if (r > 0) ri[i] = r - 1;
    }
    // reuse join combine by building frames through ops.join? do manual hstack of taken columns
    var left_taken = try left.take(li);
    errdefer left_taken.deinit();
    var cols: std.ArrayList(Series) = .empty;
    defer {
        for (cols.items) |*c| c.deinit();
        cols.deinit(left.allocator);
    }
    for (left_taken.columns) |c| try cols.append(left.allocator, try c.clone());
    left_taken.deinit();
    for (right.columns) |c| {
        if (std.mem.eql(u8, c.name, key)) continue;
        var taken = try takeOptional(c, ri);
        errdefer taken.deinit();
        if (left.column(c.name)) |_| {
            const renamed = try std.fmt.allocPrint(left.allocator, "{s}_right", .{c.name});
            defer left.allocator.free(renamed);
            try taken.rename(renamed);
        } else |_| {}
        try cols.append(left.allocator, taken);
    }
    return DataFrame.init(left.allocator, cols.items);
}

fn takeOptional(col: Series, indices: []const ?usize) Error!Series {
    const values = try col.allocator.alloc(?i64, indices.len);
    defer col.allocator.free(values);
    if (col.dtype != .i64) return error.TypeMismatch;
    for (indices, 0..) |idx, i| {
        values[i] = if (idx) |r| (if (col.isNull(r)) null else col.data.i64[r]) else null;
    }
    return Series.fromI64Nulls(col.allocator, col.name, values);
}

pub fn simdAdd(a: Series, b: Series) Error!Series {
    if (a.dtype != .i64 or b.dtype != .i64 or a.len != b.len) return error.TypeMismatch;
    const out = try a.allocator.alloc(i64, a.len);
    defer a.allocator.free(out);
    var i: usize = 0;
    const V = @Vector(2, i64);
    while (i + 2 <= a.len) : (i += 2) {
        const va: V = a.data.i64[i..][0..2].*;
        const vb: V = b.data.i64[i..][0..2].*;
        const sum = va + vb;
        out[i] = sum[0];
        out[i + 1] = sum[1];
        // overflow check scalar
        _ = std.math.add(i64, a.data.i64[i], b.data.i64[i]) catch return error.Overflow;
        _ = std.math.add(i64, a.data.i64[i + 1], b.data.i64[i + 1]) catch return error.Overflow;
    }
    while (i < a.len) : (i += 1) out[i] = std.math.add(i64, a.data.i64[i], b.data.i64[i]) catch return error.Overflow;
    return Series.fromI64(a.allocator, a.name, out);
}

pub fn threadFilter(df: DataFrame, mask: Series, threads: usize) Error!DataFrame {
    if (threads <= 1 or df.height < 2) return ops.filter(df, mask);
    return @import("lazy.zig").morselFilter(df, mask, (df.height + threads - 1) / threads);
}
