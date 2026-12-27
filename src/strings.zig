const std = @import("std");
const Series = @import("series.zig").Series;
const Error = @import("series.zig").Error;
const bitmap = @import("bitmap.zig");

pub fn toLowercase(series: Series) Error!Series {
    if (series.dtype != .utf8) return error.TypeMismatch;
    const offsets = try series.allocator.dupe(u32, series.data.utf8.offsets);
    errdefer series.allocator.free(offsets);
    const bytes = try series.allocator.dupe(u8, series.data.utf8.bytes);
    errdefer series.allocator.free(bytes);
    for (bytes) |*c| c.* = std.ascii.toLower(c.*);
    const valid = if (series.valid) |v| try series.allocator.dupe(u64, v) else null;
    return .{
        .allocator = series.allocator,
        .name = try series.allocator.dupe(u8, series.name),
        .dtype = .utf8,
        .len = series.len,
        .valid = valid,
        .data = .{ .utf8 = .{ .offsets = offsets, .bytes = bytes } },
    };
}

pub fn contains(series: Series, needle: []const u8) Error!Series {
    if (series.dtype != .utf8) return error.TypeMismatch;
    const values = try series.allocator.alloc(bool, series.len);
    errdefer series.allocator.free(values);
    var valid: ?[]u64 = null;
    if (series.valid) |v| valid = try series.allocator.dupe(u64, v);
    var i: usize = 0;
    while (i < series.len) : (i += 1) {
        values[i] = if (series.isNull(i)) false else std.mem.indexOf(u8, series.data.utf8.get(i), needle) != null;
    }
    return .{
        .allocator = series.allocator,
        .name = try series.allocator.dupe(u8, series.name),
        .dtype = .boolean,
        .len = series.len,
        .valid = valid,
        .data = .{ .boolean = values },
    };
}

pub fn lenBytes(series: Series) Error!Series {
    if (series.dtype != .utf8) return error.TypeMismatch;
    const out = try series.allocator.alloc(i64, series.len);
    errdefer series.allocator.free(out);
    var i: usize = 0;
    while (i < series.len) : (i += 1) {
        out[i] = if (series.isNull(i)) 0 else @intCast(series.data.utf8.offsets[i + 1] - series.data.utf8.offsets[i]);
    }
    const valid = if (series.valid) |v| try series.allocator.dupe(u64, v) else null;
    return .{
        .allocator = series.allocator,
        .name = try series.allocator.dupe(u8, series.name),
        .dtype = .i64,
        .len = series.len,
        .valid = valid,
        .data = .{ .i64 = out },
    };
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
