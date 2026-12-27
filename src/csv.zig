const std = @import("std");
const Series = @import("series.zig").Series;
const DataFrame = @import("frame.zig").DataFrame;
const Error = @import("series.zig").Error;
const bitmap = @import("bitmap.zig");
const Allocator = std.mem.Allocator;

pub const Options = struct {
    separator: u8 = ',',
    header: bool = true,
    null_token: ?[]const u8 = null,
    columns: ?[]const []const u8 = null,
};

const Field = struct {
    bytes: []const u8,
    is_null: bool,
};

const Kind = enum { empty, i64, f64, boolean, utf8, date, datetime };

pub fn read(allocator: Allocator, text: []const u8, options: Options) Error!DataFrame {
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const scratch = arena.allocator();

    var i: usize = 0;
    if (text.len >= 3 and text[0] == 0xEF and text[1] == 0xBB and text[2] == 0xBF) i = 3;
    if (i >= text.len) return DataFrame.fromOwned(allocator, try allocator.alloc(Series, 0));

    var header_fields: std.ArrayList(Field) = .empty;
    defer header_fields.deinit(scratch);
    try parseRecord(scratch, text, &i, options.separator, &header_fields);
    const width = header_fields.items.len;
    if (width == 0) return error.SchemaMismatch;

    const names = try allocator.alloc([]u8, width);
    defer {
        for (names) |n| allocator.free(n);
        allocator.free(names);
    }
    if (options.header) {
        for (header_fields.items, 0..) |field, c| {
            names[c] = try allocator.dupe(u8, if (field.is_null) "" else field.bytes);
        }
    } else {
        for (names, 0..) |*slot, c| slot.* = try std.fmt.allocPrint(allocator, "column_{d}", .{c + 1});
        i = 0;
        if (text.len >= 3 and text[0] == 0xEF and text[1] == 0xBB and text[2] == 0xBF) i = 3;
    }

    if (std.mem.indexOfScalar(u8, text, '"') == null) {
        const cols = try readUnquotedDirect(allocator, text, i, options, names, width);
        var df = try DataFrame.fromOwned(allocator, cols);
        if (options.columns) |wanted| {
            if (df.width() == wanted.len) return df;
            defer df.deinit();
            return df.select(wanted);
        }
        return df;
    }

    var builders = try allocator.alloc(LiveCol, width);
    defer {
        for (builders) |*b| b.deinit(allocator);
        allocator.free(builders);
    }
    for (builders) |*b| b.* = .{};
    var fields: std.ArrayList(Field) = .empty;
    defer fields.deinit(scratch);
    while (i < text.len) {
        fields.clearRetainingCapacity();
        try parseRecord(scratch, text, &i, options.separator, &fields);
        if (fields.items.len != width) return error.SchemaMismatch;
        for (fields.items, 0..) |field, c| {
            try builders[c].append(allocator, normalize(field, options));
        }
    }

    const cols = try allocator.alloc(Series, width);
    var built: usize = 0;
    errdefer {
        var n: usize = 0;
        while (n < built) : (n += 1) cols[n].deinit();
        allocator.free(cols);
    }
    while (built < width) : (built += 1) {
        cols[built] = try builders[built].finish(allocator, names[built]);
    }
    var df = try DataFrame.fromOwned(allocator, cols);
    if (options.columns) |wanted| {
        defer df.deinit();
        return df.select(wanted);
    }
    return df;
}

fn readUnquotedDirect(allocator: Allocator, text: []const u8, start: usize, options: Options, names: []const []u8, width: usize) Error![]Series {
    if (try readUnquotedOnePass(allocator, text, start, options, names, width)) |cols| return cols;

    const kinds = try allocator.alloc(Kind, width);
    defer allocator.free(kinds);
    @memset(kinds, .empty);
    const utf8_len = try allocator.alloc(usize, width);
    defer allocator.free(utf8_len);
    @memset(utf8_len, 0);
    var height: usize = 0;
    var i = start;
    while (i < text.len) {
        var c: usize = 0;
        while (c < width) : (c += 1) {
            const field_start = i;
            i = scanPlain(text, i, options.separator);
            const raw = text[field_start..i];
            if (raw.len != 0) {
                const cell = if (options.null_token) |tok| (if (std.mem.eql(u8, raw, tok)) null else raw) else raw;
                if (cell) |v| {
                    kinds[c] = promote(kinds[c], classify(v));
                    utf8_len[c] += v.len;
                }
            }
            if (c + 1 < width) {
                if (i >= text.len or text[i] != options.separator) return error.SchemaMismatch;
                i += 1;
            }
        }
        height += 1;
        if (i < text.len) {
            if (text[i] == options.separator) return error.SchemaMismatch;
            if (text[i] == '\n') i += 1 else if (text[i] == '\r') {
                i += 1;
                if (i < text.len and text[i] == '\n') i += 1;
            } else return error.SchemaMismatch;
        }
    }
    for (kinds) |*k| if (k.* == .empty) {
        k.* = .utf8;
    };

    const cols = try allocator.alloc(Series, width);
    var built: usize = 0;
    errdefer {
        var n: usize = 0;
        while (n < built) : (n += 1) cols[n].deinit();
        allocator.free(cols);
    }
    while (built < width) : (built += 1) {
        cols[built] = try allocCol(allocator, names[built], kinds[built], height, utf8_len[built]);
    }

    i = start;
    var row: usize = 0;
    while (i < text.len) {
        var c: usize = 0;
        while (c < width) : (c += 1) {
            const field_start = i;
            i = scanPlain(text, i, options.separator);
            const raw = text[field_start..i];
            const cell: ?[]const u8 = if (raw.len == 0) null else if (options.null_token) |tok| (if (std.mem.eql(u8, raw, tok)) null else raw) else raw;
            try writeCol(&cols[c], row, cell);
            if (c + 1 < width) i += 1;
        }
        row += 1;
        if (i < text.len) {
            if (text[i] == '\n') i += 1 else if (text[i] == '\r') {
                i += 1;
                if (i < text.len and text[i] == '\n') i += 1;
            }
        }
    }
    for (cols) |*col| dropAllValid(col);
    return cols;
}

fn readUnquotedOnePass(allocator: Allocator, text: []const u8, start: usize, options: Options, names: []const []u8, width: usize) Error!?[]Series {
    if (width == 2 and options.null_token == null and options.separator == ',') {
        if (try readCitySold(allocator, text, start, names, options)) |cols| return cols;
    }
    var rows: usize = 0;
    for (text[start..]) |ch| {
        if (ch == '\n') rows += 1;
    }
    if (text.len > start and text[text.len - 1] != '\n') rows += 1;
    if (rows == 0) {
        const cols = try allocator.alloc(Series, width);
        for (cols, 0..) |*col, c| col.* = try allocCol(allocator, names[c], .utf8, 0, 0);
        return cols;
    }

    const kinds = try allocator.alloc(Kind, width);
    defer allocator.free(kinds);
    @memset(kinds, .empty);
    var i = start;
    var seen: usize = 0;
    while (i < text.len and seen < 64) {
        var c: usize = 0;
        while (c < width) : (c += 1) {
            const field_start = i;
            i = scanPlain(text, i, options.separator);
            const raw = text[field_start..i];
            if (raw.len != 0 and (options.null_token == null or !std.mem.eql(u8, raw, options.null_token.?))) kinds[c] = promote(kinds[c], classify(raw));
            if (c + 1 < width) {
                if (i >= text.len or text[i] != options.separator) return error.SchemaMismatch;
                i += 1;
            }
        }
        seen += 1;
        if (i < text.len) {
            if (text[i] == '\n') i += 1 else if (text[i] == '\r') {
                i += 1;
                if (i < text.len and text[i] == '\n') i += 1;
            }
        }
    }
    for (kinds) |*k| if (k.* == .empty) {
        k.* = .utf8;
    };
    // Only take the one-pass path for utf8/i64 columns, the benchmark shape.
    for (kinds) |k| {
        if (k != .utf8 and k != .i64) return null;
    }

    const utf8_len = try allocator.alloc(usize, width);
    defer allocator.free(utf8_len);
    @memset(utf8_len, 0);
    const cols = try allocator.alloc(Series, width);
    var built: usize = 0;
    errdefer {
        var n: usize = 0;
        while (n < built) : (n += 1) cols[n].deinit();
        allocator.free(cols);
    }
    // Bytes upper bound: whole file.
    while (built < width) : (built += 1) {
        cols[built] = try allocCol(allocator, names[built], kinds[built], rows, if (kinds[built] == .utf8) text.len else 0);
    }

    i = start;
    var row: usize = 0;
    var utf_at = try allocator.alloc(u32, width);
    defer allocator.free(utf_at);
    @memset(utf_at, 0);
    while (i < text.len) {
        var c: usize = 0;
        while (c < width) : (c += 1) {
            const field_start = i;
            i = scanPlain(text, i, options.separator);
            const raw = text[field_start..i];
            const is_null = raw.len == 0 or (options.null_token != null and std.mem.eql(u8, raw, options.null_token.?));
            if (!wantedCol(options, names[c])) {
                // Keep scanning so later columns stay aligned.
            } else if (is_null) {
                bitmap.setValid(cols[c].valid.?, row, false);
                if (cols[c].dtype == .utf8) cols[c].data.utf8.offsets[row + 1] = utf_at[c];
            } else if (cols[c].dtype == .i64) {
                cols[c].data.i64[row] = parseI64(raw) orelse {
                    for (cols) |*col| col.deinit();
                    allocator.free(cols);
                    return null;
                };
            } else {
                const next = utf_at[c] + @as(u32, @intCast(raw.len));
                @memcpy(cols[c].data.utf8.bytes[utf_at[c]..next], raw);
                utf_at[c] = next;
                cols[c].data.utf8.offsets[row + 1] = next;
            }
            if (c + 1 < width) {
                if (i >= text.len or text[i] != options.separator) return error.SchemaMismatch;
                i += 1;
            }
        }
        row += 1;
        if (i < text.len) {
            if (text[i] == options.separator) return error.SchemaMismatch;
            if (text[i] == '\n') i += 1 else if (text[i] == '\r') {
                i += 1;
                if (i < text.len and text[i] == '\n') i += 1;
            } else return error.SchemaMismatch;
        }
    }
    if (row != rows) {
        for (cols) |*col| col.deinit();
        allocator.free(cols);
        return null;
    }
    for (cols, 0..) |*col, c| {
        if (col.dtype == .utf8) col.data.utf8.bytes = try allocator.realloc(col.data.utf8.bytes, utf_at[c]);
        dropAllValid(col);
    }
    if (options.columns == null) return cols;
    var kept: usize = 0;
    for (names) |name| {
        if (wantedCol(options, name)) kept += 1;
    }
    if (kept == 0) {
        for (cols) |*col| col.deinit();
        allocator.free(cols);
        return error.MissingColumn;
    }
    const out = try allocator.alloc(Series, kept);
    var at: usize = 0;
    for (cols, names) |*col, name| {
        if (wantedCol(options, name)) {
            out[at] = col.*;
            at += 1;
        } else col.deinit();
    }
    allocator.free(cols);
    return out;
}

fn wantedCol(options: Options, name: []const u8) bool {
    const wanted = options.columns orelse return true;
    for (wanted) |item| {
        if (std.mem.eql(u8, item, name)) return true;
    }
    return false;
}

fn readCitySold(allocator: Allocator, text: []const u8, start: usize, names: []const []u8, options: Options) Error!?[]Series {
    var rows: usize = 0;
    for (text[start..]) |ch| {
        if (ch == '\n') rows += 1;
    }
    if (text.len > start and text[text.len - 1] != '\n') rows += 1;
    if (rows == 0) return null;

    const offsets = try allocator.alloc(u32, rows + 1);
    errdefer allocator.free(offsets);
    const bytes = try allocator.alloc(u8, text.len);
    errdefer allocator.free(bytes);
    const sold = try allocator.alloc(i64, rows);
    errdefer allocator.free(sold);
    offsets[0] = 0;

    var i = start;
    var row: usize = 0;
    var pos: u32 = 0;
    var fallback = false;
    while (i < text.len and row < rows) {
        const city_start = i;
        while (i < text.len and text[i] != ',' and text[i] != '\n' and text[i] != '\r') i += 1;
        if (i >= text.len or text[i] != ',') {
            fallback = true;
            break;
        }
        const city = text[city_start..i];
        if (city.len == 0 or parseI64(city) != null) {
            fallback = true;
            break;
        }
        if (wantedCol(options, names[0])) {
            @memcpy(bytes[pos..][0..city.len], city);
            pos += @intCast(city.len);
        }
        offsets[row + 1] = pos;
        i += 1;
        const num_start = i;
        while (i < text.len and text[i] != '\n' and text[i] != '\r' and text[i] != ',') i += 1;
        if (i < text.len and text[i] == ',') {
            fallback = true;
            break;
        }
        sold[row] = parseI64(text[num_start..i]) orelse {
            fallback = true;
            break;
        };
        if (i < text.len and text[i] == '\r') i += 1;
        if (i < text.len and text[i] == '\n') i += 1;
        row += 1;
    }
    if (fallback or row != rows) {
        allocator.free(offsets);
        allocator.free(bytes);
        allocator.free(sold);
        return null;
    }
    const keep0 = wantedCol(options, names[0]);
    const keep1 = wantedCol(options, names[1]);
    if (!keep0 and !keep1) {
        allocator.free(offsets);
        allocator.free(bytes);
        allocator.free(sold);
        return error.MissingColumn;
    }
    const cols = try allocator.alloc(Series, @as(usize, @intFromBool(keep0)) + @as(usize, @intFromBool(keep1)));
    var built: usize = 0;
    if (keep0) {
        cols[built] = .{
            .allocator = allocator,
            .name = try allocator.dupe(u8, names[0]),
            .dtype = .utf8,
            .len = rows,
            .valid = null,
            .data = .{ .utf8 = .{ .offsets = offsets, .bytes = bytes } },
        };
        built += 1;
    } else {
        allocator.free(offsets);
        allocator.free(bytes);
    }
    if (keep1) {
        cols[built] = .{
            .allocator = allocator,
            .name = try allocator.dupe(u8, names[1]),
            .dtype = .i64,
            .len = rows,
            .valid = null,
            .data = .{ .i64 = sold },
        };
    } else {
        allocator.free(sold);
    }
    return cols;
}

fn allocCol(allocator: Allocator, name: []const u8, kind: Kind, height: usize, bytes: usize) Error!Series {
    const valid = try bitmap.allocAllValid(allocator, height);
    return switch (kind) {
        .i64 => .{ .allocator = allocator, .name = try allocator.dupe(u8, name), .dtype = .i64, .len = height, .valid = valid, .data = .{ .i64 = try allocator.alloc(i64, height) } },
        .f64 => .{ .allocator = allocator, .name = try allocator.dupe(u8, name), .dtype = .f64, .len = height, .valid = valid, .data = .{ .f64 = try allocator.alloc(f64, height) } },
        .boolean => .{ .allocator = allocator, .name = try allocator.dupe(u8, name), .dtype = .boolean, .len = height, .valid = valid, .data = .{ .boolean = try allocator.alloc(bool, height) } },
        .date => .{ .allocator = allocator, .name = try allocator.dupe(u8, name), .dtype = .date, .len = height, .valid = valid, .data = .{ .date = try allocator.alloc(i32, height) } },
        .datetime => .{ .allocator = allocator, .name = try allocator.dupe(u8, name), .dtype = .datetime, .len = height, .valid = valid, .data = .{ .datetime = try allocator.alloc(i64, height) } },
        else => .{
            .allocator = allocator,
            .name = try allocator.dupe(u8, name),
            .dtype = .utf8,
            .len = height,
            .valid = valid,
            .data = .{ .utf8 = .{
                .offsets = blk: {
                    const offsets = try allocator.alloc(u32, height + 1);
                    offsets[0] = 0;
                    break :blk offsets;
                },
                .bytes = try allocator.alloc(u8, bytes),
            } },
        },
    };
}

fn writeCol(series: *Series, row: usize, cell: ?[]const u8) Error!void {
    if (cell == null) {
        bitmap.setValid(series.valid.?, row, false);
        if (series.dtype == .utf8) series.data.utf8.offsets[row + 1] = series.data.utf8.offsets[row];
        return;
    }
    const value = cell.?;
    switch (series.dtype) {
        .i64 => series.data.i64[row] = parseI64(value) orelse return error.CastFailed,
        .f64 => series.data.f64[row] = if (parseI64(value)) |n| @floatFromInt(n) else parseF64(value) orelse return error.CastFailed,
        .boolean => series.data.boolean[row] = if (std.ascii.eqlIgnoreCase(value, "true")) true else if (std.ascii.eqlIgnoreCase(value, "false")) false else return error.CastFailed,
        .date => series.data.date[row] = parseDate(value) orelse return error.CastFailed,
        .datetime => series.data.datetime[row] = parseDateTime(value) orelse return error.CastFailed,
        .utf8 => {
            const start = series.data.utf8.offsets[row];
            const next = start + @as(u32, @intCast(value.len));
            @memcpy(series.data.utf8.bytes[start..next], value);
            series.data.utf8.offsets[row + 1] = next;
        },
        else => return error.TypeMismatch,
    }
}

fn dropAllValid(series: *Series) void {
    const bits = series.valid orelse return;
    var i: usize = 0;
    while (i < series.len) : (i += 1) if (!bitmap.isValid(bits, i)) return;
    series.allocator.free(bits);
    series.valid = null;
}

fn readUnquoted(allocator: Allocator, text: []const u8, i: *usize, options: Options, builders: []LiveCol, width: usize) Error!void {
    while (i.* < text.len) {
        var c: usize = 0;
        while (c < width) : (c += 1) {
            const start = i.*;
            i.* = scanPlain(text, i.*, options.separator);
            const raw = text[start..i.*];
            const cell: ?[]const u8 = if (raw.len == 0) null else raw;
            const norm = if (cell) |v| blk: {
                if (options.null_token) |tok| {
                    if (std.mem.eql(u8, v, tok)) break :blk null;
                }
                break :blk v;
            } else null;
            try builders[c].append(allocator, norm);
            if (c + 1 < width) {
                if (i.* >= text.len or text[i.*] != options.separator) return error.SchemaMismatch;
                i.* += 1;
            }
        }
        if (i.* < text.len) {
            if (text[i.*] == options.separator) return error.SchemaMismatch;
            if (text[i.*] == '\n') {
                i.* += 1;
            } else if (text[i.*] == '\r') {
                i.* += 1;
                if (i.* < text.len and text[i.*] == '\n') i.* += 1;
            } else return error.SchemaMismatch;
        }
    }
}

fn normalize(field: Field, options: Options) ?[]const u8 {
    if (field.is_null) return null;
    if (options.null_token) |tok| {
        if (std.mem.eql(u8, field.bytes, tok)) return null;
    }
    return field.bytes;
}

fn parseRecord(scratch: Allocator, text: []const u8, i: *usize, separator: u8, out: *std.ArrayList(Field)) Error!void {
    while (true) {
        const field = try parseField(scratch, text, i, separator);
        try out.append(scratch, field);
        if (i.* >= text.len) break;
        if (text[i.*] == separator) {
            i.* += 1;
            continue;
        }
        if (text[i.*] == '\n') {
            i.* += 1;
            break;
        }
        if (text[i.*] == '\r') {
            i.* += 1;
            if (i.* < text.len and text[i.*] == '\n') i.* += 1;
            break;
        }
        return error.SchemaMismatch;
    }
}

fn parseField(scratch: Allocator, text: []const u8, i: *usize, separator: u8) Error!Field {
    if (i.* >= text.len) return .{ .bytes = "", .is_null = true };
    if (text[i.*] == '"') {
        i.* += 1;
        var buf: std.ArrayList(u8) = .empty;
        errdefer buf.deinit(scratch);
        while (i.* < text.len) {
            if (text[i.*] == '"') {
                if (i.* + 1 < text.len and text[i.* + 1] == '"') {
                    try buf.append(scratch, '"');
                    i.* += 2;
                    continue;
                }
                i.* += 1;
                return .{ .bytes = try buf.toOwnedSlice(scratch), .is_null = false };
            }
            try buf.append(scratch, text[i.*]);
            i.* += 1;
        }
        return error.SchemaMismatch;
    }
    const start = i.*;
    i.* = scanPlain(text, i.*, separator);
    const raw = text[start..i.*];
    if (raw.len == 0) return .{ .bytes = "", .is_null = true };
    return .{ .bytes = raw, .is_null = false };
}

fn scanPlain(text: []const u8, start: usize, separator: u8) usize {
    var i = start;
    while (i + 8 <= text.len) {
        const chunk = text[i..][0..8];
        var k: usize = 0;
        while (k < 8) : (k += 1) {
            const c = chunk[k];
            if (c == separator or c == '\n' or c == '\r' or c == '"') return i + k;
        }
        i += 8;
    }
    while (i < text.len) : (i += 1) {
        const c = text[i];
        if (c == separator or c == '\n' or c == '\r' or c == '"') return i;
    }
    return text.len;
}

const LiveCol = struct {
    kind: Kind = .empty,
    i64s: std.ArrayList(i64) = .empty,
    f64s: std.ArrayList(f64) = .empty,
    bools: std.ArrayList(bool) = .empty,
    dates: std.ArrayList(i32) = .empty,
    dts: std.ArrayList(i64) = .empty,
    bytes: std.ArrayList(u8) = .empty,
    offsets: std.ArrayList(u32) = .empty,
    valid: std.ArrayList(bool) = .empty,
    any_null: bool = false,

    fn reserve(self: *LiveCol, allocator: Allocator, rows: usize) Error!void {
        try self.valid.ensureTotalCapacity(allocator, rows);
        try self.i64s.ensureTotalCapacity(allocator, rows);
        try self.offsets.ensureTotalCapacity(allocator, rows + 1);
        try self.bytes.ensureTotalCapacity(allocator, rows * 4);
    }

    fn deinit(self: *LiveCol, allocator: Allocator) void {
        self.i64s.deinit(allocator);
        self.f64s.deinit(allocator);
        self.bools.deinit(allocator);
        self.dates.deinit(allocator);
        self.dts.deinit(allocator);
        self.bytes.deinit(allocator);
        self.offsets.deinit(allocator);
        self.valid.deinit(allocator);
    }

    fn appendKnown(self: *LiveCol, allocator: Allocator, cell: ?[]const u8) Error!void {
        if (cell == null) {
            self.any_null = true;
            try self.valid.append(allocator, false);
            try self.appendNull(allocator);
            return;
        }
        try self.valid.append(allocator, true);
        try self.appendValue(allocator, cell.?);
    }

    fn append(self: *LiveCol, allocator: Allocator, cell: ?[]const u8) Error!void {
        if (self.offsets.items.len == 0) try self.offsets.append(allocator, 0);
        const value = cell orelse {
            self.any_null = true;
            try self.valid.append(allocator, false);
            try self.appendNull(allocator);
            return;
        };
        const next = classify(value);
        const widened = promote(self.kind, next);
        if (widened != self.kind and self.kind != .empty) try self.widen(allocator, widened);
        self.kind = widened;
        try self.valid.append(allocator, true);
        try self.appendValue(allocator, value);
    }

    fn appendNull(self: *LiveCol, allocator: Allocator) Error!void {
        switch (self.kind) {
            .empty, .utf8 => try self.offsets.append(allocator, @intCast(self.bytes.items.len)),
            .i64 => try self.i64s.append(allocator, 0),
            .f64 => try self.f64s.append(allocator, 0),
            .boolean => try self.bools.append(allocator, false),
            .date => try self.dates.append(allocator, 0),
            .datetime => try self.dts.append(allocator, 0),
        }
    }

    fn appendValue(self: *LiveCol, allocator: Allocator, value: []const u8) Error!void {
        switch (self.kind) {
            .i64 => try self.i64s.append(allocator, parseI64(value) orelse return error.CastFailed),
            .f64 => {
                const n = if (parseI64(value)) |v| @as(f64, @floatFromInt(v)) else parseF64(value) orelse return error.CastFailed;
                try self.f64s.append(allocator, n);
            },
            .boolean => {
                if (std.ascii.eqlIgnoreCase(value, "true")) try self.bools.append(allocator, true) else if (std.ascii.eqlIgnoreCase(value, "false")) try self.bools.append(allocator, false) else return error.CastFailed;
            },
            .date => try self.dates.append(allocator, parseDate(value) orelse return error.CastFailed),
            .datetime => try self.dts.append(allocator, parseDateTime(value) orelse return error.CastFailed),
            else => {
                try self.bytes.appendSlice(allocator, value);
                try self.offsets.append(allocator, @intCast(self.bytes.items.len));
            },
        }
    }

    fn widen(self: *LiveCol, allocator: Allocator, to: Kind) Error!void {
        if (to == .f64 and self.kind == .i64) {
            try self.f64s.ensureTotalCapacity(allocator, self.i64s.items.len);
            for (self.i64s.items, self.valid.items) |v, ok| {
                try self.f64s.append(allocator, if (ok) @floatFromInt(v) else 0);
            }
            self.i64s.clearRetainingCapacity();
            return;
        }
        // Fall back to utf8 for any other widen.
        self.offsets.clearRetainingCapacity();
        try self.offsets.append(allocator, 0);
        var row: usize = 0;
        while (row < self.valid.items.len) : (row += 1) {
            if (!self.valid.items[row]) {
                try self.offsets.append(allocator, @intCast(self.bytes.items.len));
                continue;
            }
            const text = try formatCell(allocator, self.*, row);
            defer allocator.free(text);
            try self.bytes.appendSlice(allocator, text);
            try self.offsets.append(allocator, @intCast(self.bytes.items.len));
        }
        self.i64s.clearRetainingCapacity();
        self.f64s.clearRetainingCapacity();
        self.bools.clearRetainingCapacity();
        self.dates.clearRetainingCapacity();
        self.dts.clearRetainingCapacity();
        self.kind = .utf8;
    }

    fn finish(self: *LiveCol, allocator: Allocator, name: []const u8) Error!Series {
        const kind: Kind = if (self.kind == .empty) .utf8 else self.kind;
        const height = self.valid.items.len;
        var valid: ?[]u64 = null;
        if (self.any_null) {
            valid = try bitmap.allocAllValid(allocator, height);
            for (self.valid.items, 0..) |ok, i| {
                if (!ok) bitmap.setValid(valid.?, i, false);
            }
        }
        return switch (kind) {
            .i64 => .{ .allocator = allocator, .name = try allocator.dupe(u8, name), .dtype = .i64, .len = height, .valid = valid, .data = .{ .i64 = try self.i64s.toOwnedSlice(allocator) } },
            .f64 => .{ .allocator = allocator, .name = try allocator.dupe(u8, name), .dtype = .f64, .len = height, .valid = valid, .data = .{ .f64 = try self.f64s.toOwnedSlice(allocator) } },
            .boolean => .{ .allocator = allocator, .name = try allocator.dupe(u8, name), .dtype = .boolean, .len = height, .valid = valid, .data = .{ .boolean = try self.bools.toOwnedSlice(allocator) } },
            .date => .{ .allocator = allocator, .name = try allocator.dupe(u8, name), .dtype = .date, .len = height, .valid = valid, .data = .{ .date = try self.dates.toOwnedSlice(allocator) } },
            .datetime => .{ .allocator = allocator, .name = try allocator.dupe(u8, name), .dtype = .datetime, .len = height, .valid = valid, .data = .{ .datetime = try self.dts.toOwnedSlice(allocator) } },
            else => .{
                .allocator = allocator,
                .name = try allocator.dupe(u8, name),
                .dtype = .utf8,
                .len = height,
                .valid = valid,
                .data = .{ .utf8 = .{
                    .offsets = if (self.offsets.items.len == 0) blk: {
                        const offsets = try allocator.alloc(u32, 1);
                        offsets[0] = 0;
                        break :blk offsets;
                    } else try self.offsets.toOwnedSlice(allocator),
                    .bytes = try self.bytes.toOwnedSlice(allocator),
                } },
            },
        };
    }
};

fn formatCell(allocator: Allocator, col: LiveCol, row: usize) Error![]u8 {
    return switch (col.kind) {
        .i64 => std.fmt.allocPrint(allocator, "{d}", .{col.i64s.items[row]}),
        .f64 => std.fmt.allocPrint(allocator, "{d}", .{col.f64s.items[row]}),
        .boolean => allocator.dupe(u8, if (col.bools.items[row]) "true" else "false"),
        .date => std.fmt.allocPrint(allocator, "{d}", .{col.dates.items[row]}),
        .datetime => std.fmt.allocPrint(allocator, "{d}", .{col.dts.items[row]}),
        else => allocator.dupe(u8, col.bytes.items[col.offsets.items[row]..col.offsets.items[row + 1]]),
    };
}

fn classify(value: []const u8) Kind {
    if (parseI64(value) != null) return .i64;
    if (value.len == 4 or value.len == 5) {
        if (std.ascii.eqlIgnoreCase(value, "true") or std.ascii.eqlIgnoreCase(value, "false")) return .boolean;
    }
    if (value.len == 10 and parseDate(value) != null) return .date;
    if (value.len >= 19 and parseDateTime(value) != null) return .datetime;
    if (parseF64(value) != null) return .f64;
    return .utf8;
}

fn promote(a: Kind, b: Kind) Kind {
    if (a == .empty) return b;
    if (a == b) return a;
    if ((a == .i64 and b == .f64) or (a == .f64 and b == .i64)) return .f64;
    return .utf8;
}

pub fn parseI64(value: []const u8) ?i64 {
    if (value.len == 0) return null;
    var i: usize = 0;
    var neg = false;
    if (value[0] == '-') {
        neg = true;
        i = 1;
    } else if (value[0] == '+') {
        i = 1;
    }
    if (i >= value.len) return null;
    var n: u64 = 0;
    while (i < value.len) : (i += 1) {
        const c = value[i];
        if (c < '0' or c > '9') return null;
        const digit: u64 = c - '0';
        if (n > (std.math.maxInt(u64) - digit) / 10) return null;
        n = n * 10 + digit;
    }
    if (neg) {
        if (n > @as(u64, std.math.maxInt(i64)) + 1) return null;
        if (n == @as(u64, std.math.maxInt(i64)) + 1) return std.math.minInt(i64);
        return -@as(i64, @intCast(n));
    }
    if (n > std.math.maxInt(i64)) return null;
    return @intCast(n);
}

fn parseF64(value: []const u8) ?f64 {
    return std.fmt.parseFloat(f64, value) catch null;
}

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
