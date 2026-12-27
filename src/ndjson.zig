const std = @import("std");
const Series = @import("series.zig").Series;
const DataFrame = @import("frame.zig").DataFrame;
const Error = @import("series.zig").Error;
const Allocator = std.mem.Allocator;

pub fn read(allocator: Allocator, text: []const u8) Error!DataFrame {
    var lines = std.mem.splitScalar(u8, text, '\n');
    var names: std.ArrayList([]const u8) = .empty;
    defer names.deinit(allocator);
    var rows: std.ArrayList(std.json.Parsed(std.json.Value)) = .empty;
    defer {
        for (rows.items) |*p| p.deinit();
        rows.deinit(allocator);
    }
    while (lines.next()) |line| {
        const trimmed = std.mem.trim(u8, line, " \t\r");
        if (trimmed.len == 0) continue;
        const parsed = std.json.parseFromSlice(std.json.Value, allocator, trimmed, .{}) catch return error.Damaged;
        if (parsed.value != .object) {
            parsed.deinit();
            return error.Damaged;
        }
        if (names.items.len == 0) {
            var it = parsed.value.object.iterator();
            while (it.next()) |e| try names.append(allocator, e.key_ptr.*);
        }
        try rows.append(allocator, parsed);
    }
    const cols = try allocator.alloc(Series, names.items.len);
    var built: usize = 0;
    errdefer {
        var i: usize = 0;
        while (i < built) : (i += 1) cols[i].deinit();
        allocator.free(cols);
    }
    while (built < names.items.len) : (built += 1) {
        cols[built] = try columnFrom(allocator, names.items[built], rows.items);
    }
    defer {
        for (cols) |*c| c.deinit();
        allocator.free(cols);
    }
    return DataFrame.init(allocator, cols);
}

fn columnFrom(allocator: Allocator, name: []const u8, rows: []std.json.Parsed(std.json.Value)) Error!Series {
    var kind: enum { empty, i64, f64, boolean, utf8 } = .empty;
    for (rows) |row| {
        const v = row.value.object.get(name) orelse continue;
        const next: @TypeOf(kind) = switch (v) {
            .null => continue,
            .integer => .i64,
            .float => .f64,
            .bool => .boolean,
            else => .utf8,
        };
        if (kind == .empty) kind = next else if (kind != next) kind = .utf8;
    }
    switch (kind) {
        .i64, .empty => {
            const values = try allocator.alloc(?i64, rows.len);
            defer allocator.free(values);
            for (rows, 0..) |row, i| {
                const v = row.value.object.get(name);
                values[i] = if (v) |x| switch (x) {
                    .null => null,
                    .integer => |n| n,
                    else => return error.CastFailed,
                } else null;
            }
            return Series.fromI64Nulls(allocator, name, values);
        },
        .f64 => {
            const values = try allocator.alloc(?f64, rows.len);
            defer allocator.free(values);
            for (rows, 0..) |row, i| {
                const v = row.value.object.get(name);
                values[i] = if (v) |x| switch (x) {
                    .null => null,
                    .float => |n| n,
                    .integer => |n| @floatFromInt(n),
                    else => return error.CastFailed,
                } else null;
            }
            return Series.fromF64Nulls(allocator, name, values);
        },
        .boolean => {
            const values = try allocator.alloc(?bool, rows.len);
            defer allocator.free(values);
            for (rows, 0..) |row, i| {
                const v = row.value.object.get(name);
                values[i] = if (v) |x| switch (x) {
                    .null => null,
                    .bool => |n| n,
                    else => return error.CastFailed,
                } else null;
            }
            return Series.fromBoolNulls(allocator, name, values);
        },
        .utf8 => {
            const values = try allocator.alloc(?[]const u8, rows.len);
            defer allocator.free(values);
            for (rows, 0..) |row, i| {
                const v = row.value.object.get(name);
                values[i] = if (v) |x| switch (x) {
                    .null => null,
                    .string => |s| s,
                    else => return error.CastFailed,
                } else null;
            }
            return Series.fromUtf8Nulls(allocator, name, values);
        },
    }
}

pub fn write(df: DataFrame, writer: *std.Io.Writer) !void {
    var r: usize = 0;
    while (r < df.height) : (r += 1) {
        try writer.writeByte('{');
        for (df.columns, 0..) |col, i| {
            if (i != 0) try writer.writeByte(',');
            try writer.print("\"{s}\":", .{col.name});
            if (col.isNull(r)) {
                try writer.writeAll("null");
                continue;
            }
            switch (col.dtype) {
                .i64 => try writer.print("{d}", .{col.data.i64[r]}),
                .f64 => try writer.print("{d}", .{col.data.f64[r]}),
                .boolean => try writer.writeAll(if (col.data.boolean[r]) "true" else "false"),
                .utf8 => try writer.print("\"{s}\"", .{col.data.utf8.get(r)}),
                else => return error.TypeMismatch,
            }
        }
        try writer.writeAll("}\n");
    }
}
