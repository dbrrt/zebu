const std = @import("std");
const thrift = @import("thrift.zig");
const codec = @import("codec.zig");
const Series = @import("series.zig").Series;
const DataFrame = @import("frame.zig").DataFrame;
const Error = @import("series.zig").Error;
const DType = @import("dtype.zig").DType;
const bitmap = @import("bitmap.zig");
const Allocator = std.mem.Allocator;

const Physical = enum(i32) { boolean = 0, int32 = 1, int64 = 2, int96 = 3, float = 4, double = 5, byte_array = 6, fixed = 7 };
const Encoding = enum(i32) { plain = 0, plain_dictionary = 2, rle = 3, bit_packed = 4, rle_dictionary = 8, _ };
const PageType = enum(i32) { data = 0, index = 1, dictionary = 2, data_v2 = 3, _ };
const CodecId = enum(i32) { uncompressed = 0, snappy = 1, gzip = 2, zstd = 6, _ };

pub const ColumnSchema = struct {
    name: []const u8,
    physical: []const u8,
    optional: bool,
};

pub const Schema = struct {
    allocator: Allocator,
    columns: []ColumnSchema,
    rows: i64,

    pub fn deinit(self: *Schema) void {
        for (self.columns) |c| self.allocator.free(c.name);
        self.allocator.free(self.columns);
        self.* = undefined;
    }
};

const SchemaElement = struct {
    name: []const u8 = "",
    physical: ?Physical = null,
    repetition: i32 = 0,
    children: i32 = 0,
};

const Chunk = struct {
    codec: CodecId = .uncompressed,
    values: i64 = 0,
    uncompressed: i64 = 0,
    compressed: i64 = 0,
    data_page: i64 = 0,
    dictionary_page: i64 = 0,
};

const Group = struct {
    rows: i64 = 0,
    chunks: []Chunk = &.{},
};

const FileMeta = struct {
    schema: []SchemaElement,
    groups: []Group,
    rows: i64,
};

pub fn readSchema(allocator: Allocator, bytes: []const u8) Error!Schema {
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const meta = try parseMeta(arena.allocator(), bytes);
    const cols = try allocator.alloc(ColumnSchema, countLeaves(meta.schema));
    errdefer allocator.free(cols);
    var n: usize = 0;
    errdefer {
        var i: usize = 0;
        while (i < n) : (i += 1) allocator.free(cols[i].name);
    }
    for (meta.schema[1..]) |el| {
        if (el.physical == null) continue;
        cols[n] = .{
            .name = try allocator.dupe(u8, el.name),
            .physical = physicalName(el.physical.?),
            .optional = el.repetition == 1,
        };
        n += 1;
    }
    return .{ .allocator = allocator, .columns = cols[0..n], .rows = meta.rows };
}

pub fn read(allocator: Allocator, bytes: []const u8, columns: ?[]const []const u8) Error!DataFrame {
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const meta = try parseMeta(arena.allocator(), bytes);
    const leaves = try leafList(arena.allocator(), meta.schema);
    var selected: std.ArrayList(usize) = .empty;
    defer selected.deinit(allocator);
    if (columns) |names| {
        for (names) |name| {
            var found = false;
            for (leaves, 0..) |leaf, i| {
                if (std.mem.eql(u8, leaf.name, name)) {
                    try selected.append(allocator, i);
                    found = true;
                    break;
                }
            }
            if (!found) return error.MissingColumn;
        }
    } else {
        for (leaves, 0..) |_, i| try selected.append(allocator, i);
    }

    const height: usize = std.math.cast(usize, meta.rows) orelse return error.Damaged;
    const cols = try allocator.alloc(Series, selected.items.len);
    var built: usize = 0;
    errdefer {
        var i: usize = 0;
        while (i < built) : (i += 1) cols[i].deinit();
        allocator.free(cols);
    }
    while (built < selected.items.len) : (built += 1) {
        cols[built] = try readColumn(allocator, bytes, meta, leaves[selected.items[built]], selected.items[built], height);
    }
    return .{ .allocator = allocator, .columns = cols, .height = height };
}

pub fn write(allocator: Allocator, df: DataFrame, kind: codec.Kind) Error![]u8 {
    var file: std.ArrayList(u8) = .empty;
    errdefer file.deinit(allocator);
    try file.appendSlice(allocator, "PAR1");

    const chunks = try allocator.alloc(Chunk, df.width());
    defer allocator.free(chunks);
    for (df.columns, 0..) |col, i| {
        chunks[i] = try writeColumn(allocator, &file, col, kind);
    }

    var footer: std.ArrayList(u8) = .empty;
    defer footer.deinit(allocator);
    try writeFooter(allocator, &footer, df, chunks, kind);
    try file.appendSlice(allocator, footer.items);
    var len_bytes: [4]u8 = undefined;
    std.mem.writeInt(u32, &len_bytes, @intCast(footer.items.len), .little);
    try file.appendSlice(allocator, &len_bytes);
    try file.appendSlice(allocator, "PAR1");
    return file.toOwnedSlice(allocator);
}

fn writeFooter(allocator: Allocator, footer: *std.ArrayList(u8), df: DataFrame, chunks: []const Chunk, kind: codec.Kind) Error!void {
    var w = thrift.Writer{ .buf = footer, .allocator = allocator };
    try w.i32Field(1, 1);
    try w.listField(2, df.width() + 1, .structure);
    var root = thrift.Writer{ .buf = footer, .allocator = allocator };
    try root.strField(4, "schema");
    try root.i32Field(5, @intCast(df.width()));
    try root.stop();
    for (df.columns) |col| {
        var el = thrift.Writer{ .buf = footer, .allocator = allocator };
        try el.i32Field(1, physicalOf(col.dtype));
        try el.i32Field(3, 1);
        try el.strField(4, col.name);
        if (col.dtype == .utf8) try el.i32Field(6, 0); // UTF8 converted type
        try el.stop();
    }
    try w.i64Field(3, @intCast(df.height));
    try w.listField(4, 1, .structure);
    var group = thrift.Writer{ .buf = footer, .allocator = allocator };
    try group.listField(1, df.width(), .structure);
    var total: i64 = 0;
    for (df.columns, chunks) |col, chunk| {
        var c = thrift.Writer{ .buf = footer, .allocator = allocator };
        try c.i64Field(2, chunk.data_page + chunk.compressed);
        try c.field(3, .structure);
        var md = thrift.Writer{ .buf = footer, .allocator = allocator };
        try md.i32Field(1, physicalOf(col.dtype));
        try md.listField(2, 2, .int);
        try md.zigzag(@intFromEnum(Encoding.plain));
        try md.zigzag(@intFromEnum(Encoding.rle));
        try md.listField(3, 1, .binary);
        try md.varint(col.name.len);
        try footer.appendSlice(allocator, col.name);
        try md.i32Field(4, codecId(kind));
        try md.i64Field(5, chunk.values);
        try md.i64Field(6, chunk.uncompressed);
        try md.i64Field(7, chunk.compressed);
        try md.i64Field(9, chunk.data_page);
        try md.stop();
        try c.stop();
        total += chunk.uncompressed;
    }
    try group.i64Field(2, total);
    try group.i64Field(3, @intCast(df.height));
    try group.stop();
    try w.strField(6, "zebu");
    try w.stop();
}

fn writeColumn(allocator: Allocator, file: *std.ArrayList(u8), col: Series, kind: codec.Kind) Error!Chunk {
    var page: std.ArrayList(u8) = .empty;
    defer page.deinit(allocator);
    try writeDefLevels(allocator, &page, col);
    try writePlain(allocator, &page, col);
    const compressed = try codec.compress(allocator, kind, page.items);
    defer allocator.free(compressed);

    const start = file.items.len;
    var header: std.ArrayList(u8) = .empty;
    defer header.deinit(allocator);
    var w = thrift.Writer{ .buf = &header, .allocator = allocator };
    try w.i32Field(1, @intFromEnum(PageType.data));
    try w.i32Field(2, @intCast(page.items.len));
    try w.i32Field(3, @intCast(compressed.len));
    try w.field(5, .structure);
    var data = thrift.Writer{ .buf = &header, .allocator = allocator };
    try data.i32Field(1, @intCast(col.len));
    try data.i32Field(2, @intFromEnum(Encoding.plain));
    try data.i32Field(3, @intFromEnum(Encoding.rle));
    try data.i32Field(4, @intFromEnum(Encoding.rle));
    try data.stop();
    try w.stop();
    try file.appendSlice(allocator, header.items);
    try file.appendSlice(allocator, compressed);
    return .{
        .codec = switch (kind) {
            .none => .uncompressed,
            .snappy => .snappy,
            .gzip => .gzip,
            .zstd => .zstd,
        },
        .values = @intCast(col.len),
        .uncompressed = @intCast(header.items.len + page.items.len),
        .compressed = @intCast(header.items.len + compressed.len),
        .data_page = @intCast(start),
        .dictionary_page = 0,
    };
}

fn writeDefLevels(allocator: Allocator, page: *std.ArrayList(u8), col: Series) Error!void {
    var encoded: std.ArrayList(u8) = .empty;
    defer encoded.deinit(allocator);
    // RLE bit width 1, runs of present/absent.
    try encoded.append(allocator, 1); // bit width
    var i: usize = 0;
    while (i < col.len) {
        const present = !col.isNull(i);
        var run: usize = 1;
        while (i + run < col.len and (!col.isNull(i + run)) == present) run += 1;
        var header = (run << 1); // RLE
        while (header >= 128) {
            try encoded.append(allocator, @intCast((header & 127) | 128));
            header >>= 7;
        }
        try encoded.append(allocator, @intCast(header));
        try encoded.append(allocator, if (present) 1 else 0);
        i += run;
    }
    var len_bytes: [4]u8 = undefined;
    std.mem.writeInt(u32, &len_bytes, @intCast(encoded.items.len), .little);
    try page.appendSlice(allocator, &len_bytes);
    try page.appendSlice(allocator, encoded.items);
}

fn writePlain(allocator: Allocator, page: *std.ArrayList(u8), col: Series) Error!void {
    var i: usize = 0;
    switch (col.dtype) {
        .boolean => {
            var bit: u8 = 0;
            var nbits: u3 = 0;
            while (i < col.len) : (i += 1) {
                if (col.isNull(i)) continue;
                if (col.data.boolean[i]) bit |= @as(u8, 1) << nbits;
                nbits +%= 1;
                if (nbits == 0) {
                    try page.append(allocator, bit);
                    bit = 0;
                }
            }
            if (nbits != 0) try page.append(allocator, bit);
        },
        .i64 => while (i < col.len) : (i += 1) {
            if (col.isNull(i)) continue;
            var buf: [8]u8 = undefined;
            std.mem.writeInt(i64, &buf, col.data.i64[i], .little);
            try page.appendSlice(allocator, &buf);
        },
        .f64 => while (i < col.len) : (i += 1) {
            if (col.isNull(i)) continue;
            var buf: [8]u8 = undefined;
            std.mem.writeInt(u64, &buf, @bitCast(col.data.f64[i]), .little);
            try page.appendSlice(allocator, &buf);
        },
        .utf8 => while (i < col.len) : (i += 1) {
            if (col.isNull(i)) continue;
            const s = col.data.utf8.get(i);
            var buf: [4]u8 = undefined;
            std.mem.writeInt(u32, &buf, @intCast(s.len), .little);
            try page.appendSlice(allocator, &buf);
            try page.appendSlice(allocator, s);
        },
        .date => while (i < col.len) : (i += 1) {
            if (col.isNull(i)) continue;
            var buf: [4]u8 = undefined;
            std.mem.writeInt(i32, &buf, col.data.date[i], .little);
            try page.appendSlice(allocator, &buf);
        },
        else => return error.TypeMismatch,
    }
}

fn parseMeta(arena: Allocator, bytes: []const u8) Error!FileMeta {
    if (bytes.len < 12) return error.Damaged;
    if (!std.mem.eql(u8, bytes[0..4], "PAR1")) return error.Damaged;
    if (!std.mem.eql(u8, bytes[bytes.len - 4 ..], "PAR1")) return error.Damaged;
    const footer_len = std.mem.readInt(u32, bytes[bytes.len - 8 ..][0..4], .little);
    if (footer_len > bytes.len - 12) return error.Damaged;
    const footer = bytes[bytes.len - 8 - footer_len .. bytes.len - 8];
    var t = thrift.Reader{ .data = footer };
    var schema: std.ArrayList(SchemaElement) = .empty;
    var groups: std.ArrayList(Group) = .empty;
    var rows: i64 = -1;
    var last: i16 = 0;
    while (try t.field(&last)) |f| switch (f.id) {
        2 => {
            if (f.kind != .list) return error.Damaged;
            const n, _ = try t.listHead();
            for (0..n) |_| try schema.append(arena, try readSchemaElement(&t));
        },
        3 => rows = try t.integer(f),
        4 => {
            if (f.kind != .list) return error.Damaged;
            const n, _ = try t.listHead();
            for (0..n) |_| try groups.append(arena, try readGroup(arena, &t));
        },
        else => try t.skip(f.kind, 0),
    };
    if (schema.items.len == 0 or rows < 0) return error.Damaged;
    return .{ .schema = schema.items, .groups = groups.items, .rows = rows };
}

fn readSchemaElement(t: *thrift.Reader) Error!SchemaElement {
    var el = SchemaElement{};
    var last: i16 = 0;
    while (try t.field(&last)) |f| switch (f.id) {
        1 => el.physical = std.enums.fromInt(Physical, try t.integer(f)) orelse return error.Damaged,
        3 => el.repetition = std.math.cast(i32, try t.integer(f)) orelse return error.Damaged,
        4 => el.name = try t.text(f),
        5 => el.children = std.math.cast(i32, try t.integer(f)) orelse return error.Damaged,
        else => try t.skip(f.kind, 0),
    };
    return el;
}

fn readGroup(arena: Allocator, t: *thrift.Reader) Error!Group {
    var group = Group{};
    var last: i16 = 0;
    while (try t.field(&last)) |f| switch (f.id) {
        1 => {
            if (f.kind != .list) return error.Damaged;
            const n, _ = try t.listHead();
            const chunks = try arena.alloc(Chunk, n);
            for (chunks) |*chunk| chunk.* = try readChunk(t);
            group.chunks = chunks;
        },
        3 => group.rows = try t.integer(f),
        else => try t.skip(f.kind, 0),
    };
    return group;
}

fn readChunk(t: *thrift.Reader) Error!Chunk {
    var chunk = Chunk{};
    var last: i16 = 0;
    while (try t.field(&last)) |f| switch (f.id) {
        2 => chunk.data_page = try t.integer(f),
        3 => {
            if (f.kind != .structure) return error.Damaged;
            var inner: i16 = 0;
            while (try t.field(&inner)) |m| switch (m.id) {
                4 => chunk.codec = std.enums.fromInt(CodecId, try t.integer(m)) orelse return error.Damaged,
                5 => chunk.values = try t.integer(m),
                6 => chunk.uncompressed = try t.integer(m),
                7 => chunk.compressed = try t.integer(m),
                9 => chunk.data_page = try t.integer(m),
                11 => chunk.dictionary_page = try t.integer(m),
                else => try t.skip(m.kind, 0),
            };
        },
        else => try t.skip(f.kind, 0),
    };
    return chunk;
}

fn countLeaves(schema: []const SchemaElement) usize {
    var n: usize = 0;
    for (schema[1..]) |el| {
        if (el.physical != null) n += 1;
    }
    return n;
}

fn leafList(arena: Allocator, schema: []const SchemaElement) Error![]SchemaElement {
    const leaves = try arena.alloc(SchemaElement, countLeaves(schema));
    var n: usize = 0;
    for (schema[1..]) |el| {
        if (el.physical == null) continue;
        leaves[n] = el;
        n += 1;
    }
    return leaves;
}

fn physicalName(p: Physical) []const u8 {
    return switch (p) {
        .boolean => "boolean",
        .int32 => "int32",
        .int64 => "int64",
        .int96 => "int96",
        .float => "float",
        .double => "double",
        .byte_array => "byte_array",
        .fixed => "fixed",
    };
}

fn physicalOf(dtype: DType) i32 {
    return switch (dtype) {
        .boolean => 0,
        .date => 1,
        .i64, .datetime => 2,
        .f64 => 5,
        .utf8 => 6,
        .list_i64 => 6,
    };
}

fn codecId(kind: codec.Kind) i32 {
    return switch (kind) {
        .none => 0,
        .snappy => 1,
        .gzip => 2,
        .zstd => 6,
    };
}

fn codecKind(id: CodecId) Error!codec.Kind {
    return switch (id) {
        .uncompressed => .none,
        .snappy => .snappy,
        .gzip => .gzip,
        .zstd => .zstd,
        else => error.Damaged,
    };
}

fn readColumn(allocator: Allocator, file: []const u8, meta: FileMeta, leaf: SchemaElement, index: usize, height: usize) Error!Series {
    const dtype = dtypeOf(leaf.physical orelse return error.Damaged);
    const values_i64 = try allocator.alloc(?i64, height);
    defer allocator.free(values_i64);
    const values_f64 = try allocator.alloc(?f64, height);
    defer allocator.free(values_f64);
    const values_bool = try allocator.alloc(?bool, height);
    defer allocator.free(values_bool);
    const values_utf8 = try allocator.alloc(?[]const u8, height);
    defer allocator.free(values_utf8);
    var owned_utf8 = Utf8Buf{
        .start = try allocator.alloc(u32, height),
        .len = try allocator.alloc(u32, height),
    };
    defer {
        allocator.free(owned_utf8.start);
        allocator.free(owned_utf8.len);
        owned_utf8.bytes.deinit(allocator);
    }
    @memset(owned_utf8.start, std.math.maxInt(u32));
    var row: usize = 0;
    for (meta.groups) |group| {
        if (index >= group.chunks.len) return error.Damaged;
        try readChunkPages(allocator, file, group.chunks[index], leaf, dtype, values_i64, values_f64, values_bool, values_utf8, &owned_utf8, &row);
    }
    if (row != height) return error.Damaged;
    if (dtype == .utf8) {
        for (values_utf8, 0..) |*slot, i| {
            if (owned_utf8.start[i] == std.math.maxInt(u32)) {
                slot.* = null;
            } else {
                slot.* = owned_utf8.bytes.items[owned_utf8.start[i]..][0..owned_utf8.len[i]];
            }
        }
    }
    return switch (dtype) {
        .i64 => Series.fromI64Nulls(allocator, leaf.name, values_i64),
        .f64 => Series.fromF64Nulls(allocator, leaf.name, values_f64),
        .boolean => Series.fromBoolNulls(allocator, leaf.name, values_bool),
        .utf8 => Series.fromUtf8Nulls(allocator, leaf.name, values_utf8),
        .date => blk: {
            const tmp = try allocator.alloc(?i64, height);
            defer allocator.free(tmp);
            for (values_i64, 0..) |v, i| tmp[i] = v;
            var s = try Series.fromI64Nulls(allocator, leaf.name, tmp);
            // convert i64 series to date
            const data = try allocator.alloc(i32, height);
            errdefer allocator.free(data);
            var i: usize = 0;
            while (i < height) : (i += 1) data[i] = if (s.isNull(i)) 0 else @intCast(s.data.i64[i]);
            const valid = s.valid;
            s.valid = null;
            const name = s.name;
            s.name = try allocator.dupe(u8, "");
            s.deinit();
            break :blk Series{
                .allocator = allocator,
                .name = name,
                .dtype = .date,
                .len = height,
                .valid = valid,
                .data = .{ .date = data },
            };
        },
        else => error.TypeMismatch,
    };
}

const Utf8Buf = struct {
    bytes: std.ArrayList(u8) = .empty,
    start: []u32,
    len: []u32,

    fn add(self: *Utf8Buf, allocator: Allocator, row: usize, text: []const u8) Error!void {
        const at = self.bytes.items.len;
        try self.bytes.appendSlice(allocator, text);
        self.start[row] = @intCast(at);
        self.len[row] = @intCast(text.len);
    }
};

fn dtypeOf(p: Physical) DType {
    return switch (p) {
        .boolean => .boolean,
        .int32 => .date,
        .int64 => .i64,
        .double, .float => .f64,
        .byte_array => .utf8,
        else => .utf8,
    };
}

fn readChunkPages(
    allocator: Allocator,
    file: []const u8,
    chunk: Chunk,
    leaf: SchemaElement,
    dtype: DType,
    values_i64: []?i64,
    values_f64: []?f64,
    values_bool: []?bool,
    values_utf8: []?[]const u8,
    owned_utf8: *Utf8Buf,
    row: *usize,
) Error!void {
    var dict_i64: []i64 = &.{};
    var dict_f64: []f64 = &.{};
    var dict_utf8: [][]const u8 = &.{};
    defer {
        if (dict_i64.len != 0) allocator.free(dict_i64);
        if (dict_f64.len != 0) allocator.free(dict_f64);
        if (dict_utf8.len != 0) {
            for (dict_utf8) |s| allocator.free(s);
            allocator.free(dict_utf8);
        }
    }
    var offset: usize = if (chunk.dictionary_page > 0) std.math.cast(usize, chunk.dictionary_page) orelse return error.Damaged else std.math.cast(usize, chunk.data_page) orelse return error.Damaged;
    const kind = try codecKind(chunk.codec);
    var pages_left = chunk.values;
    while (pages_left > 0) {
        if (offset >= file.len) return error.Damaged;
        var t = thrift.Reader{ .data = file[offset..] };
        var last: i16 = 0;
        var page_type: PageType = .data;
        var uncompressed: usize = 0;
        var compressed: usize = 0;
        var num_values: usize = 0;
        var encoding: Encoding = .plain;
        var def_len: ?usize = null;
        var is_v2 = false;
        while (try t.field(&last)) |f| switch (f.id) {
            1 => page_type = std.enums.fromInt(PageType, try t.integer(f)) orelse return error.Damaged,
            2 => uncompressed = std.math.cast(usize, try t.integer(f)) orelse return error.Damaged,
            3 => compressed = std.math.cast(usize, try t.integer(f)) orelse return error.Damaged,
            5 => {
                var inner: i16 = 0;
                while (try t.field(&inner)) |m| switch (m.id) {
                    1 => num_values = std.math.cast(usize, try t.integer(m)) orelse return error.Damaged,
                    2 => encoding = std.enums.fromInt(Encoding, try t.integer(m)) orelse .plain,
                    else => try t.skip(m.kind, 0),
                };
            },
            7 => {
                var inner: i16 = 0;
                while (try t.field(&inner)) |m| switch (m.id) {
                    1 => num_values = std.math.cast(usize, try t.integer(m)) orelse return error.Damaged,
                    else => try t.skip(m.kind, 0),
                };
            },
            8 => {
                is_v2 = true;
                var inner: i16 = 0;
                while (try t.field(&inner)) |m| switch (m.id) {
                    1 => num_values = std.math.cast(usize, try t.integer(m)) orelse return error.Damaged,
                    4 => encoding = std.enums.fromInt(Encoding, try t.integer(m)) orelse .plain,
                    5 => def_len = std.math.cast(usize, try t.integer(m)) orelse return error.Damaged,
                    else => try t.skip(m.kind, 0),
                };
            },
            else => try t.skip(f.kind, 0),
        };
        const header_len = t.at;
        if (offset + header_len + compressed > file.len) return error.Damaged;
        const packed_page = file[offset + header_len ..][0..compressed];
        const page_codec: codec.Kind = if (compressed == uncompressed) .none else kind;
        const page = try codec.decompress(allocator, page_codec, packed_page, uncompressed);
        defer allocator.free(page);
        offset += header_len + compressed;
        if (page_type == .dictionary) {
            switch (dtype) {
                .i64, .date => dict_i64 = try decodePlainI64(allocator, page, num_values, dtype == .date),
                .f64 => dict_f64 = try decodePlainF64(allocator, page, num_values),
                .utf8 => dict_utf8 = try decodePlainUtf8(allocator, page, num_values),
                else => return error.Damaged,
            }
            continue;
        }
        if (page_type != .data and page_type != .data_v2) return error.Damaged;
        try decodeDataPage(allocator, page, num_values, encoding, leaf.repetition == 1, is_v2, def_len, dtype, dict_i64, dict_f64, dict_utf8, values_i64, values_f64, values_bool, values_utf8, owned_utf8, row);
        pages_left -= @intCast(num_values);
    }
}

fn decodeDataPage(
    allocator: Allocator,
    page: []const u8,
    num_values: usize,
    encoding: Encoding,
    optional: bool,
    is_v2: bool,
    def_len: ?usize,
    dtype: DType,
    dict_i64: []const i64,
    dict_f64: []const f64,
    dict_utf8: []const []const u8,
    values_i64: []?i64,
    values_f64: []?f64,
    values_bool: []?bool,
    values_utf8: []?[]const u8,
    owned_utf8: *Utf8Buf,
    row: *usize,
) Error!void {
    var at: usize = 0;
    const defs = try allocator.alloc(u8, num_values);
    defer allocator.free(defs);
    if (optional) {
        if (is_v2) {
            const n = def_len orelse return error.Damaged;
            if (n > page.len) return error.Damaged;
            try decodeRle(page[0..n], 1, defs);
            at = n;
        } else {
            if (page.len < 4) return error.Damaged;
            const n = std.mem.readInt(u32, page[0..4], .little);
            if (4 + n > page.len) return error.Damaged;
            try decodeRle(page[4..][0..n], 1, defs);
            at = 4 + n;
        }
    } else {
        @memset(defs, 1);
    }
    var present: usize = 0;
    for (defs) |d| {
        if (d != 0) present += 1;
    }
    const payload = page[at..];
    switch (encoding) {
        .plain => try fillPlain(allocator, payload, defs, dtype, values_i64, values_f64, values_bool, values_utf8, owned_utf8, row),
        .rle => {
            if (dtype != .boolean) return error.Damaged;
            const bits = try allocator.alloc(u8, present);
            defer allocator.free(bits);
            try decodeRle(payload, 1, bits);
            var bi: usize = 0;
            for (defs) |d| {
                if (row.* >= values_bool.len) return error.Damaged;
                if (d == 0) {
                    values_bool[row.*] = null;
                } else {
                    values_bool[row.*] = bits[bi] != 0;
                    bi += 1;
                }
                row.* += 1;
            }
        },
        .rle_dictionary, .plain_dictionary => {
            if (payload.len < 1) return error.Damaged;
            const width = payload[0];
            const indices = try allocator.alloc(u32, present);
            defer allocator.free(indices);
            try decodeRleU32(payload[1..], width, indices);
            var ii: usize = 0;
            for (defs) |d| {
                if (d == 0) {
                    try setNull(dtype, values_i64, values_f64, values_bool, values_utf8, row.*);
                } else {
                    const idx = indices[ii];
                    ii += 1;
                    try setDict(allocator, owned_utf8, dtype, idx, dict_i64, dict_f64, dict_utf8, values_i64, values_f64, values_utf8, row.*);
                }
                row.* += 1;
            }
        },
        else => return error.Damaged,
    }
}

fn setNull(dtype: DType, i64s: []?i64, f64s: []?f64, bools: []?bool, utf8s: []?[]const u8, row: usize) Error!void {
    switch (dtype) {
        .i64, .date => i64s[row] = null,
        .f64 => f64s[row] = null,
        .boolean => bools[row] = null,
        .utf8 => utf8s[row] = null,
        else => return error.Damaged,
    }
}

fn setDict(allocator: Allocator, owned_utf8: *Utf8Buf, dtype: DType, idx: u32, dict_i64: []const i64, dict_f64: []const f64, dict_utf8: []const []const u8, i64s: []?i64, f64s: []?f64, utf8s: []?[]const u8, row: usize) Error!void {
    switch (dtype) {
        .i64, .date => {
            if (idx >= dict_i64.len) return error.Damaged;
            i64s[row] = dict_i64[idx];
        },
        .f64 => {
            if (idx >= dict_f64.len) return error.Damaged;
            f64s[row] = dict_f64[idx];
        },
        .utf8 => {
            if (idx >= dict_utf8.len) return error.Damaged;
            try owned_utf8.add(allocator, row, dict_utf8[idx]);
            utf8s[row] = "";
        },
        else => return error.Damaged,
    }
}

fn fillPlain(
    allocator: Allocator,
    payload: []const u8,
    defs: []const u8,
    dtype: DType,
    values_i64: []?i64,
    values_f64: []?f64,
    values_bool: []?bool,
    values_utf8: []?[]const u8,
    owned_utf8: *Utf8Buf,
    row: *usize,
) Error!void {
    var at: usize = 0;
    var bit_i: usize = 0;
    for (defs) |d| {
        if (d == 0) {
            try setNull(dtype, values_i64, values_f64, values_bool, values_utf8, row.*);
            row.* += 1;
            continue;
        }
        switch (dtype) {
            .boolean => {
                if (at >= payload.len) return error.Damaged;
                values_bool[row.*] = (payload[at] >> @intCast(bit_i % 8)) & 1 == 1;
                bit_i += 1;
                if (bit_i % 8 == 0) at += 1;
            },
            .i64 => {
                if (at + 8 > payload.len) return error.Damaged;
                values_i64[row.*] = std.mem.readInt(i64, payload[at..][0..8], .little);
                at += 8;
            },
            .date => {
                if (at + 4 > payload.len) return error.Damaged;
                values_i64[row.*] = std.mem.readInt(i32, payload[at..][0..4], .little);
                at += 4;
            },
            .f64 => {
                if (at + 8 > payload.len) return error.Damaged;
                values_f64[row.*] = @bitCast(std.mem.readInt(u64, payload[at..][0..8], .little));
                at += 8;
            },
            .utf8 => {
                if (at + 4 > payload.len) return error.Damaged;
                const n = std.mem.readInt(u32, payload[at..][0..4], .little);
                at += 4;
                if (at + n > payload.len) return error.Damaged;
                try owned_utf8.add(allocator, row.*, payload[at..][0..n]);
                values_utf8[row.*] = "";
                at += n;
            },
            else => return error.Damaged,
        }
        row.* += 1;
    }
}

fn decodePlainI64(allocator: Allocator, page: []const u8, n: usize, as_i32: bool) Error![]i64 {
    const out = try allocator.alloc(i64, n);
    errdefer allocator.free(out);
    const width: usize = if (as_i32) 4 else 8;
    if (page.len < n * width) return error.Damaged;
    var i: usize = 0;
    while (i < n) : (i += 1) {
        out[i] = if (as_i32) std.mem.readInt(i32, page[i * 4 ..][0..4], .little) else std.mem.readInt(i64, page[i * 8 ..][0..8], .little);
    }
    return out;
}

fn decodePlainF64(allocator: Allocator, page: []const u8, n: usize) Error![]f64 {
    const out = try allocator.alloc(f64, n);
    errdefer allocator.free(out);
    if (page.len < n * 8) return error.Damaged;
    var i: usize = 0;
    while (i < n) : (i += 1) out[i] = @bitCast(std.mem.readInt(u64, page[i * 8 ..][0..8], .little));
    return out;
}

fn decodePlainUtf8(allocator: Allocator, page: []const u8, n: usize) Error![][]const u8 {
    const out = try allocator.alloc([]const u8, n);
    var built: usize = 0;
    errdefer {
        var i: usize = 0;
        while (i < built) : (i += 1) allocator.free(out[i]);
        allocator.free(out);
    }
    var at: usize = 0;
    while (built < n) : (built += 1) {
        if (at + 4 > page.len) return error.Damaged;
        const len = std.mem.readInt(u32, page[at..][0..4], .little);
        at += 4;
        if (at + len > page.len) return error.Damaged;
        out[built] = try allocator.dupe(u8, page[at..][0..len]);
        at += len;
    }
    return out;
}

fn decodeRle(data: []const u8, bit_width: u8, out: []u8) Error!void {
    const tmp = try std.heap.page_allocator.alloc(u32, out.len);
    defer std.heap.page_allocator.free(tmp);
    try decodeRleU32(data, bit_width, tmp);
    for (tmp, 0..) |v, i| out[i] = @intCast(v);
}

fn decodeRleU32(data: []const u8, bit_width: u8, out: []u32) Error!void {
    var at: usize = 0;
    var produced: usize = 0;
    while (produced < out.len) {
        if (at >= data.len) return error.Damaged;
        var header: u64 = 0;
        var shift: u6 = 0;
        while (true) {
            if (at >= data.len) return error.Damaged;
            const b = data[at];
            at += 1;
            header |= @as(u64, b & 127) << shift;
            if (b < 128) break;
            shift += 7;
            if (shift > 63) return error.Damaged;
        }
        if (header & 1 == 0) {
            const run: usize = @intCast(header >> 1);
            const nbytes = (bit_width + 7) / 8;
            if (at + nbytes > data.len) return error.Damaged;
            var value: u32 = 0;
            for (0..nbytes) |k| value |= @as(u32, data[at + k]) << @intCast(8 * k);
            at += nbytes;
            var i: usize = 0;
            while (i < run and produced < out.len) : (i += 1) {
                out[produced] = value;
                produced += 1;
            }
        } else {
            const groups: usize = @intCast(header >> 1);
            const n = groups * 8;
            const bits_needed = n * bit_width;
            const nbytes = (bits_needed + 7) / 8;
            if (at + nbytes > data.len) return error.Damaged;
            var bit: usize = 0;
            var i: usize = 0;
            while (i < n and produced < out.len) : (i += 1) {
                var value: u32 = 0;
                var b: u8 = 0;
                while (b < bit_width) : (b += 1) {
                    const byte = data[at + (bit / 8)];
                    const set = (byte >> @intCast(bit % 8)) & 1;
                    value |= @as(u32, set) << @intCast(b);
                    bit += 1;
                }
                out[produced] = value;
                produced += 1;
            }
            at += nbytes;
        }
    }
}

test "parquet schema and damaged footer" {
    const gpa = std.testing.allocator;
    const bytes = @embedFile("testdata/plain.parquet");
    var schema = try readSchema(gpa, bytes);
    defer schema.deinit();
    try std.testing.expectEqual(@as(usize, 4), schema.columns.len);
    try std.testing.expectEqualStrings("i", schema.columns[0].name);
    try std.testing.expectError(error.Damaged, readSchema(gpa, "not parquet"));
    try std.testing.expectError(error.Damaged, readSchema(gpa, bytes[0 .. bytes.len - 3]));
}

test "parquet plain read" {
    const gpa = std.testing.allocator;
    const bytes = @embedFile("testdata/plain.parquet");
    var df = try read(gpa, bytes, null);
    defer df.deinit();
    try std.testing.expectEqual(@as(usize, 3), df.height);
    try std.testing.expectEqual(@as(i64, 1), try (try df.column("i")).i64At(0));
    try std.testing.expect((try df.column("i")).isNull(2));
    try std.testing.expectEqualStrings("x", try (try df.column("s")).utf8At(0));
}

test "parquet write round trip" {
    const gpa = std.testing.allocator;
    var i = try Series.fromI64Nulls(gpa, "i", &.{ 1, 2, null });
    defer i.deinit();
    var s = try Series.fromUtf8Nulls(gpa, "s", &.{ "x", "y", null });
    defer s.deinit();
    var df = try DataFrame.init(gpa, &.{ i, s });
    defer df.deinit();
    const bytes = try write(gpa, df, .none);
    defer gpa.free(bytes);
    var again = try read(gpa, bytes, null);
    defer again.deinit();
    try std.testing.expectEqual(@as(i64, 2), try (try again.column("i")).i64At(1));
    try std.testing.expect((try again.column("s")).isNull(2));
}

test "parquet dictionary and codecs" {
    const gpa = std.testing.allocator;
    inline for (.{ "testdata/dict.parquet", "testdata/snappy.parquet", "testdata/gzip.parquet", "testdata/zstd.parquet" }) |path| {
        const bytes = @embedFile(path);
        var df = try read(gpa, bytes, null);
        defer df.deinit();
        try std.testing.expectEqual(@as(usize, 3), df.height);
        try std.testing.expectEqual(@as(i64, 2), try (try df.column("i")).i64At(1));
        try std.testing.expectEqualStrings("y", try (try df.column("s")).utf8At(1));
    }
}
