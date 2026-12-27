const std = @import("std");
const Series = @import("series.zig").Series;
const DataFrame = @import("frame.zig").DataFrame;
const Error = @import("series.zig").Error;
const Allocator = std.mem.Allocator;

pub const Options = struct {
    separator: u8 = ',',
    header: bool = true,
    null_token: ?[]const u8 = null,
    columns: ?[]const []const u8 = null,
};

pub fn read(allocator: Allocator, text: []const u8, options: Options) Error!DataFrame {
    var rows = try parseRows(allocator, text, options.separator);
    defer freeRows(allocator, &rows);
    if (rows.items.len == 0) {
        return DataFrame.init(allocator, &.{});
    }
    const width = rows.items[0].len;
    for (rows.items) |row| {
        if (row.len != width) return error.SchemaMismatch;
    }
    const start: usize = if (options.header) 1 else 0;
    if (options.header and rows.items.len == 0) return DataFrame.init(allocator, &.{});
    const height = rows.items.len - start;
    const names = try allocator.alloc([]u8, width);
    defer {
        for (names) |n| allocator.free(n);
        allocator.free(names);
    }
    if (options.header) {
        for (rows.items[0], 0..) |cell, i| {
            names[i] = try allocator.dupe(u8, cell orelse "");
        }
    } else {
        for (names, 0..) |*slot, i| {
            slot.* = try std.fmt.allocPrint(allocator, "column_{d}", .{i + 1});
        }
    }

    const cols = try allocator.alloc(Series, width);
    var built: usize = 0;
    errdefer {
        var i: usize = 0;
        while (i < built) : (i += 1) cols[i].deinit();
        allocator.free(cols);
    }
    while (built < width) : (built += 1) {
        cols[built] = try inferColumn(allocator, names[built], rows.items[start..], built, options);
    }
    defer {
        for (cols) |*c| c.deinit();
        allocator.free(cols);
    }
    _ = height;
    var df = try DataFrame.init(allocator, cols);
    if (options.columns) |wanted| {
        defer df.deinit();
        return df.select(wanted);
    }
    return df;
}

pub fn write(df: DataFrame, writer: *std.Io.Writer) !void {
    for (df.columns, 0..) |col, i| {
        if (i != 0) try writer.writeByte(',');
        try writeCell(writer, col.name);
    }
    try writer.writeByte('\n');
    var r: usize = 0;
    while (r < df.height) : (r += 1) {
        for (df.columns, 0..) |col, i| {
            if (i != 0) try writer.writeByte(',');
            if (col.isNull(r)) continue;
            switch (col.dtype) {
                .i64 => try writer.print("{d}", .{col.data.i64[r]}),
                .f64 => try writer.print("{d}", .{col.data.f64[r]}),
                .boolean => try writer.writeAll(if (col.data.boolean[r]) "true" else "false"),
                .utf8 => try writeCell(writer, col.data.utf8.get(r)),
                .date => try writeDate(writer, col.data.date[r]),
                .datetime => try writer.print("{d}", .{col.data.datetime[r]}),
                .list_i64 => return error.TypeMismatch,
            }
        }
        try writer.writeByte('\n');
    }
}

fn writeDate(writer: anytype, days: i32) !void {
    const epoch = std.time.epoch;
    const day: epoch.EpochDay = .{ .day = @intCast(days) };
    const yd = day.calculateYearDay();
    const md = yd.calculateMonthDay();
    try writer.print("{d:0>4}-{d:0>2}-{d:0>2}", .{ yd.year, md.month.numeric(), md.day_index + 1 });
}

fn writeCell(writer: anytype, text: []const u8) !void {
    const quote = for (text) |c| {
        if (c == ',' or c == '"' or c == '\n' or c == '\r') break true;
    } else false;
    if (!quote) {
        try writer.writeAll(text);
        return;
    }
    try writer.writeByte('"');
    for (text) |c| {
        if (c == '"') try writer.writeByte('"');
        try writer.writeByte(c);
    }
    try writer.writeByte('"');
}

const Row = []?[]u8;

fn parseRows(allocator: Allocator, text: []const u8, separator: u8) Error!std.ArrayList(Row) {
    var rows: std.ArrayList(Row) = .empty;
    errdefer freeRows(allocator, &rows);
    var i: usize = 0;
    if (text.len >= 3 and text[0] == 0xEF and text[1] == 0xBB and text[2] == 0xBF) i = 3;
    while (i <= text.len) {
        if (i == text.len) {
            if (rows.items.len == 0) break;
            if (text.len > 0 and (text[text.len - 1] == '\n' or text[text.len - 1] == '\r')) break;
        }
        var cells: std.ArrayList(?[]u8) = .empty;
        errdefer {
            for (cells.items) |c| if (c) |s| allocator.free(s);
            cells.deinit(allocator);
        }
        while (true) {
            const cell = try parseCell(allocator, text, &i, separator);
            try cells.append(allocator, cell);
            if (i >= text.len) break;
            if (text[i] == separator) {
                i += 1;
                continue;
            }
            if (text[i] == '\n') {
                i += 1;
                break;
            }
            if (text[i] == '\r') {
                i += 1;
                if (i < text.len and text[i] == '\n') i += 1;
                break;
            }
            return error.SchemaMismatch;
        }
        try rows.append(allocator, try cells.toOwnedSlice(allocator));
        if (i >= text.len) break;
    }
    return rows;
}

fn parseCell(allocator: Allocator, text: []const u8, i: *usize, separator: u8) Error!?[]u8 {
    if (i.* >= text.len) return try allocator.dupe(u8, "");
    if (text[i.*] == '"') {
        i.* += 1;
        var buf: std.ArrayList(u8) = .empty;
        errdefer buf.deinit(allocator);
        while (i.* < text.len) {
            if (text[i.*] == '"') {
                if (i.* + 1 < text.len and text[i.* + 1] == '"') {
                    try buf.append(allocator, '"');
                    i.* += 2;
                    continue;
                }
                i.* += 1;
                return try buf.toOwnedSlice(allocator);
            }
            try buf.append(allocator, text[i.*]);
            i.* += 1;
        }
        return error.SchemaMismatch;
    }
    const start = i.*;
    while (i.* < text.len and text[i.*] != separator and text[i.*] != '\n' and text[i.*] != '\r') i.* += 1;
    const raw = text[start..i.*];
    if (raw.len == 0) return null;
    return try allocator.dupe(u8, raw);
}

fn freeRows(allocator: Allocator, rows: *std.ArrayList(Row)) void {
    for (rows.items) |row| {
        for (row) |c| if (c) |s| allocator.free(s);
        allocator.free(row);
    }
    rows.deinit(allocator);
}

fn inferColumn(allocator: Allocator, name: []const u8, rows: []const Row, col: usize, options: Options) Error!Series {
    var kind: Kind = .empty;
    for (rows) |row| {
        const cell = normalize(row[col], options);
        const value = cell orelse continue;
        const next = classify(value);
        kind = promote(kind, next);
    }
    if (kind == .empty) kind = .utf8;
    return switch (kind) {
        .i64 => buildI64(allocator, name, rows, col, options),
        .f64 => buildF64(allocator, name, rows, col, options),
        .boolean => buildBool(allocator, name, rows, col, options),
        .date => buildDate(allocator, name, rows, col, options),
        .datetime => buildDateTime(allocator, name, rows, col, options),
        else => buildUtf8(allocator, name, rows, col, options),
    };
}

fn normalize(cell: ?[]u8, options: Options) ?[]const u8 {
    const value = cell orelse return null;
    if (options.null_token) |tok| {
        if (std.mem.eql(u8, value, tok)) return null;
    }
    return value;
}

const Kind = enum { empty, i64, f64, boolean, utf8, date, datetime };

pub fn parseDateTime(value: []const u8) ?i64 {
    if (value.len < 19 or value[10] != 'T' or value[13] != ':' or value[16] != ':') return null;
    const days = parseDate(value[0..10]) orelse return null;
    const hour = std.fmt.parseInt(u8, value[11..13], 10) catch return null;
    const minute = std.fmt.parseInt(u8, value[14..16], 10) catch return null;
    const second = std.fmt.parseInt(u8, value[17..19], 10) catch return null;
    if (hour > 23 or minute > 59 or second > 59) return null;
    const secs = @as(i64, days) * 86400 + @as(i64, hour) * 3600 + @as(i64, minute) * 60 + second;
    return secs * 1_000_000;
}

fn classify(value: []const u8) Kind {
    if (std.ascii.eqlIgnoreCase(value, "true") or std.ascii.eqlIgnoreCase(value, "false")) return .boolean;
    if (parseDate(value) != null) return .date;
    if (parseDateTime(value) != null) return .datetime;
    if (parseI64(value) != null) return .i64;
    if (parseF64(value) != null) return .f64;
    return .utf8;
}

fn promote(a: Kind, b: Kind) Kind {
    if (a == .empty) return b;
    if (a == b) return a;
    if ((a == .i64 and b == .f64) or (a == .f64 and b == .i64)) return .f64;
    return .utf8;
}

fn parseI64(value: []const u8) ?i64 {
    return std.fmt.parseInt(i64, value, 10) catch null;
}

fn parseF64(value: []const u8) ?f64 {
    return std.fmt.parseFloat(f64, value) catch null;
}

pub fn parseDate(value: []const u8) ?i32 {
    if (value.len != 10 or value[4] != '-' or value[7] != '-') return null;
    const year = std.fmt.parseInt(u16, value[0..4], 10) catch return null;
    const month = std.fmt.parseInt(u8, value[5..7], 10) catch return null;
    const day = std.fmt.parseInt(u8, value[8..10], 10) catch return null;
    if (month < 1 or month > 12 or day < 1 or day > 31) return null;
    return daysFromCivil(year, month, day);
}

fn daysFromCivil(year: u16, month: u8, day: u8) i32 {
    var y: i32 = year;
    const m: i32 = month;
    const d: i32 = day;
    y -= @intFromBool(m <= 2);
    const era = @divFloor(y, 400);
    const yoe = y - era * 400;
    const mp = m + @as(i32, if (m > 2) -3 else 9);
    const doy = @divFloor(153 * mp + 2, 5) + d - 1;
    const doe = yoe * 365 + @divFloor(yoe, 4) - @divFloor(yoe, 100) + doy;
    return era * 146097 + doe - 719468;
}

fn buildI64(allocator: Allocator, name: []const u8, rows: []const Row, col: usize, options: Options) Error!Series {
    const values = try allocator.alloc(?i64, rows.len);
    defer allocator.free(values);
    for (rows, 0..) |row, i| {
        const cell = normalize(row[col], options);
        values[i] = if (cell) |v| parseI64(v) orelse return error.CastFailed else null;
    }
    return Series.fromI64Nulls(allocator, name, values);
}

fn buildF64(allocator: Allocator, name: []const u8, rows: []const Row, col: usize, options: Options) Error!Series {
    const values = try allocator.alloc(?f64, rows.len);
    defer allocator.free(values);
    for (rows, 0..) |row, i| {
        const cell = normalize(row[col], options);
        values[i] = if (cell) |v| parseF64(v) orelse return error.CastFailed else null;
    }
    return Series.fromF64Nulls(allocator, name, values);
}

fn buildBool(allocator: Allocator, name: []const u8, rows: []const Row, col: usize, options: Options) Error!Series {
    const values = try allocator.alloc(?bool, rows.len);
    defer allocator.free(values);
    for (rows, 0..) |row, i| {
        const cell = normalize(row[col], options);
        if (cell) |v| {
            if (std.ascii.eqlIgnoreCase(v, "true")) values[i] = true else if (std.ascii.eqlIgnoreCase(v, "false")) values[i] = false else return error.CastFailed;
        } else values[i] = null;
    }
    return Series.fromBoolNulls(allocator, name, values);
}

fn buildDate(allocator: Allocator, name: []const u8, rows: []const Row, col: usize, options: Options) Error!Series {
    const bits = try @import("bitmap.zig").allocAllValid(allocator, rows.len);
    errdefer allocator.free(bits);
    const data = try allocator.alloc(i32, rows.len);
    errdefer allocator.free(data);
    var any_null = false;
    for (rows, 0..) |row, i| {
        const cell = normalize(row[col], options);
        if (cell) |v| {
            data[i] = parseDate(v) orelse return error.CastFailed;
        } else {
            data[i] = 0;
            @import("bitmap.zig").setValid(bits, i, false);
            any_null = true;
        }
    }
    if (!any_null) allocator.free(bits);
    return .{
        .allocator = allocator,
        .name = try allocator.dupe(u8, name),
        .dtype = .date,
        .len = rows.len,
        .valid = if (any_null) bits else null,
        .data = .{ .date = data },
    };
}

fn buildDateTime(allocator: Allocator, name: []const u8, rows: []const Row, col: usize, options: Options) Error!Series {
    const values = try allocator.alloc(?i64, rows.len);
    defer allocator.free(values);
    for (rows, 0..) |row, i| {
        const cell = normalize(row[col], options);
        values[i] = if (cell) |v| parseDateTime(v) orelse return error.CastFailed else null;
    }
    var s = try Series.fromI64Nulls(allocator, name, values);
    const data = try allocator.alloc(i64, rows.len);
    @memcpy(data, s.data.i64);
    const valid = s.valid;
    s.valid = null;
    const owned = s.name;
    s.name = try allocator.dupe(u8, "");
    s.deinit();
    return .{ .allocator = allocator, .name = owned, .dtype = .datetime, .len = rows.len, .valid = valid, .data = .{ .datetime = data } };
}

fn buildUtf8(allocator: Allocator, name: []const u8, rows: []const Row, col: usize, options: Options) Error!Series {
    const values = try allocator.alloc(?[]const u8, rows.len);
    defer allocator.free(values);
    for (rows, 0..) |row, i| values[i] = normalize(row[col], options);
    return Series.fromUtf8Nulls(allocator, name, values);
}

test "csv reads mixed types and nulls" {
    const gpa = std.testing.allocator;
    const text =
        \\city,sold,price,ok
        \\Bern,3,1.50,true
        \\Basel,,2.25,false
        \\Bern,2,0.80,true
        \\
    ;
    var df = try read(gpa, text, .{});
    defer df.deinit();
    try std.testing.expectEqual(@as(usize, 3), df.height);
    try std.testing.expectEqual(@as(usize, 4), df.width());
    try std.testing.expect((try df.column("sold")).isNull(1));
    try std.testing.expectEqual(@as(i64, 3), try (try df.column("sold")).i64At(0));
}

test "csv rejects an unclosed quote" {
    const gpa = std.testing.allocator;
    try std.testing.expectError(error.SchemaMismatch, read(gpa, "a\n\"oops\n", .{}));
}
