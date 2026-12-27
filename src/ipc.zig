const std = @import("std");
const fb = @import("fb.zig");
const Series = @import("series.zig").Series;
const DataFrame = @import("frame.zig").DataFrame;
const Error = @import("series.zig").Error;
const DType = @import("dtype.zig").DType;
const Allocator = std.mem.Allocator;

const FieldInfo = struct { name: []const u8, dtype: DType, large: bool = false };

pub fn read(allocator: Allocator, bytes: []const u8) Error!DataFrame {
    if (bytes.len < 16 or !std.mem.eql(u8, bytes[0..6], "ARROW1")) return error.Damaged;
    var at: usize = 8;
    var fields: []FieldInfo = &.{};
    defer if (fields.len != 0) allocator.free(fields);
    var batch_meta: []const u8 = &.{};
    var batch_body: []const u8 = &.{};
    while (at + 8 < bytes.len) {
        if (std.mem.eql(u8, bytes[at..@min(at + 6, bytes.len)], "ARROW1")) break;
        const marker = std.mem.readInt(u32, bytes[at..][0..4], .little);
        var meta_len: usize = undefined;
        if (marker == 0xFFFFFFFF) {
            if (at + 8 > bytes.len) return error.Damaged;
            meta_len = std.mem.readInt(u32, bytes[at + 4 ..][0..4], .little);
            at += 8;
        } else {
            meta_len = marker;
            at += 4;
        }
        if (meta_len == 0) break;
        if (at + meta_len > bytes.len) return error.Damaged;
        const meta = bytes[at .. at + meta_len];
        at = align8(at + meta_len);
        const msg = try (fb.Buf{ .data = meta }).root();
        const header_type = try msg.uint8(1, 0);
        const body_len: usize = std.math.cast(usize, try msg.int64(3, 0)) orelse return error.Damaged;
        if (at + body_len > bytes.len) return error.Damaged;
        const body = bytes[at .. at + body_len];
        at = align8(at + body_len);
        if (header_type == 1) {
            const schema = (try msg.tableField(2)) orelse return error.Damaged;
            fields = try readFields(allocator, schema);
        } else if (header_type == 3) {
            batch_meta = meta;
            batch_body = body;
        }
    }
    if (fields.len == 0 or batch_meta.len == 0) return error.Damaged;
    const msg = try (fb.Buf{ .data = batch_meta }).root();
    const batch = (try msg.tableField(2)) orelse return error.Damaged;
    const rows: usize = std.math.cast(usize, try batch.int64(0, 0)) orelse return error.Damaged;
    const cols = try allocator.alloc(Series, fields.len);
    var built: usize = 0;
    errdefer {
        var i: usize = 0;
        while (i < built) : (i += 1) cols[i].deinit();
        allocator.free(cols);
    }
    var buf_i: usize = 0;
    while (built < fields.len) : (built += 1) {
        cols[built] = try readColumn(allocator, fields[built], batch, batch_body, &buf_i, rows);
    }
    return .{ .allocator = allocator, .columns = cols, .height = rows };
}

fn readFields(allocator: Allocator, schema: fb.Table) Error![]FieldInfo {
    const n = try schema.vectorLen(1);
    const fields = try allocator.alloc(FieldInfo, n);
    errdefer allocator.free(fields);
    for (fields, 0..) |*f, i| {
        const field = try schema.vectorTable(1, i);
        f.* = .{
            .name = (try field.string(0)) orelse "",
            .dtype = try dtypeOf(try field.uint8(2, 0)),
            .large = (try field.uint8(2, 0)) == 20 or (try field.uint8(2, 0)) == 19,
        };
    }
    return fields;
}

fn dtypeOf(type_type: u8) Error!DType {
    return switch (type_type) {
        2 => .i64,
        3 => .f64,
        5, 4, 19, 20 => .utf8,
        6 => .boolean,
        8 => .date,
        10 => .datetime,
        else => error.Damaged,
    };
}

fn readColumn(allocator: Allocator, field: FieldInfo, batch: fb.Table, body: []const u8, buf_i: *usize, rows: usize) Error!Series {
    const validity = try nextBuffer(batch, body, buf_i);
    if (field.dtype == .utf8) {
        const offsets = try nextBuffer(batch, body, buf_i);
        const data = try nextBuffer(batch, body, buf_i);
        return readUtf8(allocator, field.name, rows, validity, offsets, data, field.large);
    }
    const data = try nextBuffer(batch, body, buf_i);
    return switch (field.dtype) {
        .i64, .datetime => readI64(allocator, field.name, field.dtype, rows, validity, data),
        .f64 => readF64(allocator, field.name, rows, validity, data),
        .boolean => readBool(allocator, field.name, rows, validity, data),
        .date => readDate(allocator, field.name, rows, validity, data),
        else => error.TypeMismatch,
    };
}

fn nextBuffer(batch: fb.Table, body: []const u8, buf_i: *usize) Error![]const u8 {
    const n = try batch.vectorLen(2);
    if (buf_i.* >= n) return error.Damaged;
    const at = try batch.vectorStruct(2, buf_i.*, 16);
    buf_i.* += 1;
    const off = try batch.buf.i64at(at);
    const len = try batch.buf.i64at(at + 8);
    const start: usize = std.math.cast(usize, off) orelse return error.Damaged;
    const size: usize = std.math.cast(usize, len) orelse return error.Damaged;
    if (start + size > body.len) return error.Damaged;
    return body[start .. start + size];
}

fn validBit(validity: []const u8, i: usize) bool {
    if (validity.len == 0) return true;
    if (i / 8 >= validity.len) return false;
    return (validity[i / 8] >> @intCast(i % 8)) & 1 == 1;
}

fn readI64(allocator: Allocator, name: []const u8, dtype: DType, rows: usize, validity: []const u8, data: []const u8) Error!Series {
    if (validity.len == 0 and dtype == .i64) {
        if (data.len < rows * 8) return error.Damaged;
        const values = try allocator.alloc(i64, rows);
        errdefer allocator.free(values);
        if (@import("builtin").target.cpu.arch.endian() == .little) {
            @memcpy(std.mem.sliceAsBytes(values), data[0 .. rows * 8]);
        } else {
            var i: usize = 0;
            while (i < rows) : (i += 1) values[i] = std.mem.readInt(i64, data[i * 8 ..][0..8], .little);
        }
        return .{
            .allocator = allocator,
            .name = try allocator.dupe(u8, name),
            .dtype = .i64,
            .len = rows,
            .valid = null,
            .data = .{ .i64 = values },
        };
    }
    const values = try allocator.alloc(?i64, rows);
    defer allocator.free(values);
    var i: usize = 0;
    while (i < rows) : (i += 1) {
        if (!validBit(validity, i)) {
            values[i] = null;
            continue;
        }
        if ((i + 1) * 8 > data.len) return error.Damaged;
        values[i] = std.mem.readInt(i64, data[i * 8 ..][0..8], .little);
    }
    var s = try Series.fromI64Nulls(allocator, name, values);
    if (dtype == .datetime) {
        const dt = try allocator.alloc(i64, rows);
        @memcpy(dt, s.data.i64);
        const valid = s.valid;
        s.valid = null;
        const owned_name = s.name;
        s.name = try allocator.dupe(u8, "");
        s.deinit();
        return .{ .allocator = allocator, .name = owned_name, .dtype = .datetime, .len = rows, .valid = valid, .data = .{ .datetime = dt } };
    }
    return s;
}

fn readF64(allocator: Allocator, name: []const u8, rows: usize, validity: []const u8, data: []const u8) Error!Series {
    const values = try allocator.alloc(?f64, rows);
    defer allocator.free(values);
    var i: usize = 0;
    while (i < rows) : (i += 1) {
        if (!validBit(validity, i)) {
            values[i] = null;
            continue;
        }
        if ((i + 1) * 8 > data.len) return error.Damaged;
        values[i] = @bitCast(std.mem.readInt(u64, data[i * 8 ..][0..8], .little));
    }
    return Series.fromF64Nulls(allocator, name, values);
}

fn readBool(allocator: Allocator, name: []const u8, rows: usize, validity: []const u8, data: []const u8) Error!Series {
    const values = try allocator.alloc(?bool, rows);
    defer allocator.free(values);
    var i: usize = 0;
    while (i < rows) : (i += 1) {
        if (!validBit(validity, i)) {
            values[i] = null;
            continue;
        }
        if (i / 8 >= data.len) return error.Damaged;
        values[i] = (data[i / 8] >> @intCast(i % 8)) & 1 == 1;
    }
    return Series.fromBoolNulls(allocator, name, values);
}

fn readDate(allocator: Allocator, name: []const u8, rows: usize, validity: []const u8, data: []const u8) Error!Series {
    const tmp = try allocator.alloc(?i64, rows);
    defer allocator.free(tmp);
    var i: usize = 0;
    while (i < rows) : (i += 1) {
        if (!validBit(validity, i)) {
            tmp[i] = null;
            continue;
        }
        if ((i + 1) * 4 > data.len) return error.Damaged;
        tmp[i] = std.mem.readInt(i32, data[i * 4 ..][0..4], .little);
    }
    var s = try Series.fromI64Nulls(allocator, name, tmp);
    const date = try allocator.alloc(i32, rows);
    i = 0;
    while (i < rows) : (i += 1) date[i] = if (s.isNull(i)) 0 else @intCast(s.data.i64[i]);
    const valid = s.valid;
    s.valid = null;
    const owned = s.name;
    s.name = try allocator.dupe(u8, "");
    s.deinit();
    return .{ .allocator = allocator, .name = owned, .dtype = .date, .len = rows, .valid = valid, .data = .{ .date = date } };
}

fn readUtf8(allocator: Allocator, name: []const u8, rows: usize, validity: []const u8, offsets: []const u8, data: []const u8, large: bool) Error!Series {
    const values = try allocator.alloc(?[]const u8, rows);
    defer allocator.free(values);
    const width: usize = if (large) 8 else 4;
    var i: usize = 0;
    while (i < rows) : (i += 1) {
        if (!validBit(validity, i)) {
            values[i] = null;
            continue;
        }
        if ((i + 2) * width > offsets.len) return error.Damaged;
        const start: i64 = if (large) std.mem.readInt(i64, offsets[i * 8 ..][0..8], .little) else std.mem.readInt(i32, offsets[i * 4 ..][0..4], .little);
        const end: i64 = if (large) std.mem.readInt(i64, offsets[(i + 1) * 8 ..][0..8], .little) else std.mem.readInt(i32, offsets[(i + 1) * 4 ..][0..4], .little);
        if (start < 0 or end < start or @as(usize, @intCast(end)) > data.len) return error.Damaged;
        values[i] = data[@intCast(start)..@intCast(end)];
    }
    return Series.fromUtf8Nulls(allocator, name, values);
}

fn align8(n: usize) usize {
    return (n + 7) & ~@as(usize, 7);
}

pub fn write(allocator: Allocator, df: DataFrame) Error![]u8 {
    var body: std.ArrayList(u8) = .empty;
    defer body.deinit(allocator);
    var buffers: std.ArrayList([2]i64) = .empty;
    defer buffers.deinit(allocator);
    for (df.columns) |col| {
        try appendColumn(allocator, col, &body, &buffers);
    }
    const schema = try buildSchema(allocator, df);
    defer allocator.free(schema);
    const batch = try buildBatch(allocator, df.height, buffers.items, body.items.len);
    defer allocator.free(batch);

    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    try out.appendSlice(allocator, "ARROW1\x00\x00");
    const schema_at = out.items.len;
    try writeMsg(allocator, &out, schema, 0);
    const batch_at = out.items.len;
    try writeMsg(allocator, &out, batch, body.items.len);
    try out.appendSlice(allocator, body.items);
    while (out.items.len % 8 != 0) try out.append(allocator, 0);
    const footer_at = out.items.len;
    const footer = try buildFooter(allocator, df, schema_at, schema.len, batch_at, batch.len, body.items.len);
    defer allocator.free(footer);
    try out.appendSlice(allocator, footer);
    var flen: [4]u8 = undefined;
    std.mem.writeInt(u32, &flen, @intCast(footer.len), .little);
    try out.appendSlice(allocator, &flen);
    try out.appendSlice(allocator, "ARROW1");
    _ = footer_at;
    return out.toOwnedSlice(allocator);
}

fn writeMsg(allocator: Allocator, out: *std.ArrayList(u8), meta: []const u8, body_len: usize) Error!void {
    var prefix: [8]u8 = undefined;
    std.mem.writeInt(u32, prefix[0..4], 0xFFFFFFFF, .little);
    std.mem.writeInt(i32, prefix[4..8], @intCast(meta.len), .little);
    try out.appendSlice(allocator, &prefix);
    try out.appendSlice(allocator, meta);
    while (out.items.len % 8 != 0) try out.append(allocator, 0);
    _ = body_len;
}

fn appendColumn(allocator: Allocator, col: Series, body: *std.ArrayList(u8), buffers: *std.ArrayList([2]i64)) Error!void {
    const validity_off = body.items.len;
    const validity_len = (col.len + 7) / 8;
    try body.appendNTimes(allocator, 0, validity_len);
    var i: usize = 0;
    while (i < col.len) : (i += 1) {
        if (!col.isNull(i)) body.items[validity_off + i / 8] |= @as(u8, 1) << @intCast(i % 8);
    }
    try pad8(allocator, body);
    try buffers.append(allocator, .{ @intCast(validity_off), @intCast(validity_len) });

    if (col.dtype == .utf8) {
        const off_at = body.items.len;
        var running: i32 = 0;
        var buf4: [4]u8 = undefined;
        std.mem.writeInt(i32, &buf4, 0, .little);
        try body.appendSlice(allocator, &buf4);
        i = 0;
        while (i < col.len) : (i += 1) {
            if (!col.isNull(i)) running += @intCast(col.data.utf8.get(i).len);
            std.mem.writeInt(i32, &buf4, running, .little);
            try body.appendSlice(allocator, &buf4);
        }
        try pad8(allocator, body);
        try buffers.append(allocator, .{ @intCast(off_at), @intCast(body.items.len - off_at) });
        const data_at = body.items.len;
        i = 0;
        while (i < col.len) : (i += 1) {
            if (!col.isNull(i)) try body.appendSlice(allocator, col.data.utf8.get(i));
        }
        try pad8(allocator, body);
        try buffers.append(allocator, .{ @intCast(data_at), @intCast(body.items.len - data_at) });
        return;
    }

    const data_at = body.items.len;
    i = 0;
    switch (col.dtype) {
        .i64, .datetime => while (i < col.len) : (i += 1) {
            var buf: [8]u8 = undefined;
            const v: i64 = if (col.isNull(i)) 0 else if (col.dtype == .i64) col.data.i64[i] else col.data.datetime[i];
            std.mem.writeInt(i64, &buf, v, .little);
            try body.appendSlice(allocator, &buf);
        },
        .f64 => while (i < col.len) : (i += 1) {
            var buf: [8]u8 = undefined;
            const v: u64 = if (col.isNull(i)) 0 else @bitCast(col.data.f64[i]);
            std.mem.writeInt(u64, &buf, v, .little);
            try body.appendSlice(allocator, &buf);
        },
        .boolean => {
            const n = (col.len + 7) / 8;
            try body.appendNTimes(allocator, 0, n);
            while (i < col.len) : (i += 1) {
                if (!col.isNull(i) and col.data.boolean[i]) body.items[data_at + i / 8] |= @as(u8, 1) << @intCast(i % 8);
            }
        },
        .date => while (i < col.len) : (i += 1) {
            var buf: [4]u8 = undefined;
            const v: i32 = if (col.isNull(i)) 0 else col.data.date[i];
            std.mem.writeInt(i32, &buf, v, .little);
            try body.appendSlice(allocator, &buf);
        },
        else => return error.TypeMismatch,
    }
    try pad8(allocator, body);
    try buffers.append(allocator, .{ @intCast(data_at), @intCast(body.items.len - data_at) });
}

fn pad8(allocator: Allocator, body: *std.ArrayList(u8)) Error!void {
    while (body.items.len % 8 != 0) try body.append(allocator, 0);
}

// FlatBuffer builder: enough for Schema, RecordBatch, Message, Footer.
const Builder = struct {
    buf: std.ArrayList(u8) = .empty,
    allocator: Allocator,

    fn deinit(self: *Builder) void {
        self.buf.deinit(self.allocator);
    }

    fn len(self: Builder) usize {
        return self.buf.items.len;
    }

    fn push(self: *Builder, bytes: []const u8) !void {
        try self.buf.appendSlice(self.allocator, bytes);
    }

    fn alignTo(self: *Builder, n: usize) !void {
        while (self.buf.items.len % n != 0) try self.buf.append(self.allocator, 0);
    }
};

fn buildSchema(allocator: Allocator, df: DataFrame) Error![]u8 {
    return buildSchemaFb(allocator, df);
}

fn typeCode(dtype: DType) u8 {
    return switch (dtype) {
        .i64, .datetime => 2,
        .f64 => 3,
        .utf8 => 5,
        .boolean => 6,
        .date => 8,
        .list_i64 => 5,
    };
}

fn buildSchemaFb(allocator: Allocator, df: DataFrame) Error![]u8 {
    // Build Schema, then Message. Layout is written back-to-front in a scratch buffer.
    var scratch: std.ArrayList(u8) = .empty;
    defer scratch.deinit(allocator);
    // We'll assemble a complete Message using explicit offsets after placing objects forward.
    // Forward construction:
    // 1. write strings and type tables and Field tables
    // Simpler: use a small encoder that writes a finished buffer.
    return encodeSchemaMessage(allocator, df);
}

fn encodeSchemaMessage(allocator: Allocator, df: DataFrame) Error![]u8 {
    var b = try @import("fb_build.zig").Builder.init(allocator, 64 * 1024);
    defer b.deinit();
    const field_offs = try allocator.alloc(u32, df.width());
    defer allocator.free(field_offs);
    var i: usize = df.width();
    while (i > 0) {
        i -= 1;
        field_offs[i] = try encodeField(&b, df.columns[i].name, df.columns[i].dtype);
    }
    const vec = try b.createOffsetVector(field_offs);
    _ = try b.addOffset(vec);
    const fields_field = b.offset();
    const schema = try b.endTable(&.{ null, fields_field });
    _ = try b.addI64(0);
    const body_len = b.offset();
    _ = try b.addOffset(schema);
    const header = b.offset();
    _ = try b.addU8(1);
    const header_type = b.offset();
    _ = try b.addI16(4);
    const version = b.offset();
    const msg = try b.endTable(&.{ version, header_type, header, body_len });
    return b.finish(msg);
}

fn encodeType(b: *@import("fb_build.zig").Builder, dtype: DType) !u32 {
    switch (dtype) {
        .i64, .datetime => {
            _ = try b.addBool(true);
            const signed = b.offset();
            _ = try b.addI32(64);
            const bits = b.offset();
            return b.endTable(&.{ bits, signed });
        },
        .f64 => {
            _ = try b.addI16(2); // DOUBLE
            const prec = b.offset();
            return b.endTable(&.{prec});
        },
        .date => {
            _ = try b.addI16(1); // DAY
            const unit = b.offset();
            return b.endTable(&.{unit});
        },
        else => return b.endTable(&.{}),
    }
}

fn encodeField(b: *@import("fb_build.zig").Builder, name: []const u8, dtype: DType) !u32 {
    const name_off = try b.createString(name);
    const ty = try encodeType(b, dtype);
    _ = try b.addOffset(ty);
    const type_f = b.offset();
    _ = try b.addU8(typeCode(dtype));
    const type_type = b.offset();
    _ = try b.addBool(true);
    const nullable = b.offset();
    _ = try b.addOffset(name_off);
    const name_f = b.offset();
    return b.endTable(&.{ name_f, nullable, type_type, type_f });
}

fn buildBatch(allocator: Allocator, rows: usize, buffers: []const [2]i64, body_len: usize) Error![]u8 {
    var b = try @import("fb_build.zig").Builder.init(allocator, 64 * 1024);
    defer b.deinit();
    var i: usize = buffers.len;
    while (i > 0) {
        i -= 1;
        _ = try b.addI64(buffers[i][1]);
        _ = try b.addI64(buffers[i][0]);
    }
    _ = try b.addU32(@intCast(buffers.len));
    const buffers_off = b.offset();
    _ = try b.addU32(0);
    const nodes_off = b.offset();
    _ = try b.addI64(@intCast(rows));
    const length_off = b.offset();
    _ = try b.addOffset(buffers_off);
    const buffers_f = b.offset();
    _ = try b.addOffset(nodes_off);
    const nodes_f = b.offset();
    const batch = try b.endTable(&.{ length_off, nodes_f, buffers_f });
    _ = try b.addI64(@intCast(body_len));
    const body_field = b.offset();
    _ = try b.addOffset(batch);
    const header = b.offset();
    _ = try b.addU8(3);
    const header_type = b.offset();
    _ = try b.addI16(4);
    const version = b.offset();
    const msg = try b.endTable(&.{ version, header_type, header, body_field });
    return b.finish(msg);
}

fn buildFooter(allocator: Allocator, df: DataFrame, schema_at: usize, schema_len: usize, batch_at: usize, batch_len: usize, body_len: usize) Error![]u8 {
    _ = df;
    _ = schema_at;
    _ = schema_len;
    _ = batch_at;
    _ = batch_len;
    _ = body_len;
    return allocator.dupe(u8, "");
}

test "ipc write round trip" {
    const gpa = std.testing.allocator;
    var i = try Series.fromI64Nulls(gpa, "i", &.{ 1, null, 3 });
    defer i.deinit();
    var df = try DataFrame.init(gpa, &.{i});
    defer df.deinit();
    const bytes = try write(gpa, df);
    defer gpa.free(bytes);
    var again = try read(gpa, bytes);
    defer again.deinit();
    try std.testing.expectEqual(@as(i64, 1), try (try again.column("i")).i64At(0));
    try std.testing.expect((try again.column("i")).isNull(1));
}

test "ipc fixture read" {
    const gpa = std.testing.allocator;
    const bytes = @embedFile("testdata/plain.arrow");
    var df = try read(gpa, bytes);
    defer df.deinit();
    try std.testing.expectEqual(@as(usize, 3), df.height);
    try std.testing.expectEqual(@as(i64, 1), try (try df.column("i")).i64At(0));
    try std.testing.expect((try df.column("i")).isNull(2));
    try std.testing.expectEqualStrings("y", try (try df.column("s")).utf8At(1));
}
