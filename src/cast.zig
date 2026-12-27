const std = @import("std");
const Series = @import("series.zig").Series;
const Error = @import("series.zig").Error;
const DType = @import("dtype.zig").DType;
const csv = @import("csv.zig");

pub fn cast(series: Series, dtype: DType) Error!Series {
    if (series.dtype == dtype) return series.clone();
    switch (dtype) {
        .i64 => return toI64(series),
        .f64 => return toF64(series),
        .boolean => return toBool(series),
        .utf8 => return toUtf8(series),
        else => return error.CastFailed,
    }
}

fn toI64(series: Series) Error!Series {
    const values = try series.allocator.alloc(?i64, series.len);
    defer series.allocator.free(values);
    var i: usize = 0;
    while (i < series.len) : (i += 1) {
        if (series.isNull(i)) {
            values[i] = null;
            continue;
        }
        values[i] = switch (series.dtype) {
            .i64 => series.data.i64[i],
            .f64 => blk: {
                const v = series.data.f64[i];
                if (v != @trunc(v) or v > @as(f64, @floatFromInt(std.math.maxInt(i64))) or v < @as(f64, @floatFromInt(std.math.minInt(i64)))) return error.CastFailed;
                break :blk @intFromFloat(v);
            },
            .boolean => @intFromBool(series.data.boolean[i]),
            .utf8 => std.fmt.parseInt(i64, series.data.utf8.get(i), 10) catch return error.CastFailed,
            else => return error.CastFailed,
        };
    }
    return Series.fromI64Nulls(series.allocator, series.name, values);
}

fn toF64(series: Series) Error!Series {
    const values = try series.allocator.alloc(?f64, series.len);
    defer series.allocator.free(values);
    var i: usize = 0;
    while (i < series.len) : (i += 1) {
        if (series.isNull(i)) {
            values[i] = null;
            continue;
        }
        values[i] = switch (series.dtype) {
            .i64 => @floatFromInt(series.data.i64[i]),
            .f64 => series.data.f64[i],
            .boolean => if (series.data.boolean[i]) 1 else 0,
            .utf8 => std.fmt.parseFloat(f64, series.data.utf8.get(i)) catch return error.CastFailed,
            else => return error.CastFailed,
        };
    }
    return Series.fromF64Nulls(series.allocator, series.name, values);
}

fn toBool(series: Series) Error!Series {
    const values = try series.allocator.alloc(?bool, series.len);
    defer series.allocator.free(values);
    var i: usize = 0;
    while (i < series.len) : (i += 1) {
        if (series.isNull(i)) {
            values[i] = null;
            continue;
        }
        values[i] = switch (series.dtype) {
            .boolean => series.data.boolean[i],
            .utf8 => if (std.ascii.eqlIgnoreCase(series.data.utf8.get(i), "true")) true else if (std.ascii.eqlIgnoreCase(series.data.utf8.get(i), "false")) false else return error.CastFailed,
            .i64 => series.data.i64[i] != 0,
            else => return error.CastFailed,
        };
    }
    return Series.fromBoolNulls(series.allocator, series.name, values);
}

fn toUtf8(series: Series) Error!Series {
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
        const text = switch (series.dtype) {
            .utf8 => series.data.utf8.get(i),
            .i64 => try std.fmt.allocPrint(series.allocator, "{d}", .{series.data.i64[i]}),
            .f64 => try std.fmt.allocPrint(series.allocator, "{d}", .{series.data.f64[i]}),
            .boolean => if (series.data.boolean[i]) "true" else "false",
            .date => try formatDate(series.allocator, series.data.date[i]),
            else => return error.CastFailed,
        };
        if (series.dtype != .utf8 and series.dtype != .boolean) {
            try owned.append(series.allocator, @constCast(text));
        }
        values[i] = text;
    }
    return Series.fromUtf8Nulls(series.allocator, series.name, values);
}

fn formatDate(allocator: std.mem.Allocator, days: i32) ![]u8 {
    // Inverse of csv daysFromCivil is not exported; print via epoch if possible.
    const epoch_days: u47 = @intCast(days + 719468); // may be wrong for negative
    _ = epoch_days;
    // Fallback: binary search not needed; use a simple civil conversion.
    return civilFromDays(allocator, days);
}

fn civilFromDays(allocator: std.mem.Allocator, days: i32) ![]u8 {
    const z = days + 719468;
    const era = @divFloor(z, 146097);
    const doe = z - era * 146097;
    const yoe = @divFloor(doe - @divFloor(doe, 1460) + @divFloor(doe, 36524) - @divFloor(doe, 146096), 365);
    var y = yoe + era * 400;
    const doy = doe - (365 * yoe + @divFloor(yoe, 4) - @divFloor(yoe, 100));
    const mp = @divFloor(5 * doy + 2, 153);
    const d = doy - @divFloor(153 * mp + 2, 5) + 1;
    const m = mp + @as(i32, if (mp < 10) 3 else -9);
    y += @intFromBool(m <= 2);
    return std.fmt.allocPrint(allocator, "{d:0>4}-{d:0>2}-{d:0>2}", .{ y, m, d });
}
