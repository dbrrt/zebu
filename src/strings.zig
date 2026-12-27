const std = @import("std");
const Series = @import("series.zig").Series;
const Error = @import("series.zig").Error;
const bitmap = @import("bitmap.zig");

pub fn toLowercase(series: Series) Error!Series {
    if (series.dtype != .utf8) return error.TypeMismatch;
    const values = try series.allocator.alloc(?[]const u8, series.len);
    defer series.allocator.free(values);
    var owned: std.ArrayList([]u8) = .empty;
    defer {
        for (owned.items) |s| series.allocator.free(s);
        owned.deinit(series.allocator);
    }
    var i: usize = 0;
    while (i < series.len) : (i += 1) {
        if (series.isNull(i)) {
            values[i] = null;
            continue;
        }
        const src = series.data.utf8.get(i);
        const lower = try series.allocator.alloc(u8, src.len);
        for (src, 0..) |c, j| lower[j] = std.ascii.toLower(c);
        try owned.append(series.allocator, lower);
        values[i] = lower;
    }
    return Series.fromUtf8Nulls(series.allocator, series.name, values);
}

pub fn contains(series: Series, needle: []const u8) Error!Series {
    if (series.dtype != .utf8) return error.TypeMismatch;
    const values = try series.allocator.alloc(?bool, series.len);
    defer series.allocator.free(values);
    var i: usize = 0;
    while (i < series.len) : (i += 1) {
        values[i] = if (series.isNull(i)) null else std.mem.indexOf(u8, series.data.utf8.get(i), needle) != null;
    }
    return Series.fromBoolNulls(series.allocator, series.name, values);
}

pub fn lenBytes(series: Series) Error!Series {
    if (series.dtype != .utf8) return error.TypeMismatch;
    var out = try @import("series.zig").emptyLike(series.allocator, series.name, .i64, series.len);
    errdefer out.deinit();
    var i: usize = 0;
    while (i < series.len) : (i += 1) {
        if (series.isNull(i)) {
            bitmap.setValid(out.valid.?, i, false);
        } else {
            out.data.i64[i] = @intCast(series.data.utf8.get(i).len);
        }
    }
    return out;
}

pub fn strip(series: Series) Error!Series {
    if (series.dtype != .utf8) return error.TypeMismatch;
    const values = try series.allocator.alloc(?[]const u8, series.len);
    defer series.allocator.free(values);
    var i: usize = 0;
    while (i < series.len) : (i += 1) {
        values[i] = if (series.isNull(i)) null else std.mem.trim(u8, series.data.utf8.get(i), " \t\r\n");
    }
    return Series.fromUtf8Nulls(series.allocator, series.name, values);
}
