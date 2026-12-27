const std = @import("std");
const Allocator = std.mem.Allocator;

pub const Error = error{Damaged} || Allocator.Error;

pub const Kind = enum { none, snappy, gzip, zstd };

pub fn decompress(allocator: Allocator, kind: Kind, input: []const u8, expected: usize) Error![]u8 {
    return switch (kind) {
        .none => blk: {
            if (input.len != expected) return error.Damaged;
            break :blk try allocator.dupe(u8, input);
        },
        .snappy => snappyDecompress(allocator, input, expected),
        .gzip => inflate(allocator, input, expected, .gzip),
        .zstd => inflateZstd(allocator, input, expected),
    };
}

pub fn compress(allocator: Allocator, kind: Kind, input: []const u8) Error![]u8 {
    return switch (kind) {
        .none => try allocator.dupe(u8, input),
        .snappy => snappyCompress(allocator, input),
        .gzip => deflateGzip(allocator, input),
        .zstd => zstdRaw(allocator, input),
    };
}

fn inflate(allocator: Allocator, input: []const u8, expected: usize, container: std.compress.flate.Container) Error![]u8 {
    var reader: std.Io.Reader = .fixed(input);
    const window = try allocator.alloc(u8, std.compress.flate.max_window_len);
    defer allocator.free(window);
    var inflate_state: std.compress.flate.Decompress = .init(&reader, container, window);
    const out = inflate_state.reader.allocRemaining(allocator, .limited(expected + 1)) catch return error.Damaged;
    errdefer allocator.free(out);
    if (out.len != expected) return error.Damaged;
    return out;
}

fn inflateZstd(allocator: Allocator, input: []const u8, expected: usize) Error![]u8 {
    var reader: std.Io.Reader = .fixed(input);
    const window_len = std.compress.zstd.default_window_len + std.compress.zstd.block_size_max;
    const window = try allocator.alloc(u8, window_len);
    defer allocator.free(window);
    var zstd_state: std.compress.zstd.Decompress = .init(&reader, window, .{});
    const out = zstd_state.reader.allocRemaining(allocator, .limited(expected + 1)) catch return error.Damaged;
    errdefer allocator.free(out);
    if (out.len != expected) return error.Damaged;
    return out;
}

fn deflateGzip(allocator: Allocator, input: []const u8) Error![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    try out.appendSlice(allocator, &.{ 0x1f, 0x8b, 0x08, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0xff });
    var i: usize = 0;
    while (true) {
        const n = @min(input.len - i, 65535);
        const last = i + n == input.len;
        try out.append(allocator, if (last) 0x01 else 0x00);
        var len_bytes: [4]u8 = undefined;
        std.mem.writeInt(u16, len_bytes[0..2], @intCast(n), .little);
        std.mem.writeInt(u16, len_bytes[2..4], ~@as(u16, @intCast(n)), .little);
        try out.appendSlice(allocator, &len_bytes);
        try out.appendSlice(allocator, input[i..][0..n]);
        i += n;
        if (last) break;
    }
    var crc_bytes: [8]u8 = undefined;
    std.mem.writeInt(u32, crc_bytes[0..4], std.hash.Crc32.hash(input), .little);
    std.mem.writeInt(u32, crc_bytes[4..8], @truncate(input.len), .little);
    try out.appendSlice(allocator, &crc_bytes);
    return out.toOwnedSlice(allocator);
}

fn snappyDecompress(allocator: Allocator, input: []const u8, expected: usize) Error![]u8 {
    var i: usize = 0;
    var size: u64 = 0;
    for (0..5) |k| {
        if (i >= input.len) return error.Damaged;
        const b = input[i];
        i += 1;
        size |= @as(u64, b & 127) << @intCast(7 * k);
        if (b < 128) break;
    } else return error.Damaged;
    if (size != expected) return error.Damaged;
    const out = try allocator.alloc(u8, expected);
    errdefer allocator.free(out);
    var at: usize = 0;
    while (i < input.len) {
        const tag = input[i];
        i += 1;
        if (tag & 3 == 0) {
            var n: usize = (tag >> 2) + 1;
            if (n > 60) {
                const extra = n - 60;
                if (input.len - i < extra) return error.Damaged;
                n = 1;
                for (input[i..][0..extra], 0..) |b, k| n += @as(usize, b) << @intCast(8 * k);
                i += extra;
            }
            if (n > input.len - i or n > out.len - at) return error.Damaged;
            @memcpy(out[at..][0..n], input[i..][0..n]);
            i += n;
            at += n;
            continue;
        }
        const extra: usize = switch (tag & 3) {
            1 => 1,
            2 => 2,
            else => 4,
        };
        if (input.len - i < extra) return error.Damaged;
        var n: usize = undefined;
        const distance: usize = switch (tag & 3) {
            1 => blk: {
                n = (tag >> 2 & 7) + 4;
                break :blk @as(usize, tag >> 5) << 8 | input[i];
            },
            2 => blk: {
                n = (tag >> 2) + 1;
                break :blk std.mem.readInt(u16, input[i..][0..2], .little);
            },
            else => blk: {
                n = (tag >> 2) + 1;
                break :blk std.mem.readInt(u32, input[i..][0..4], .little);
            },
        };
        i += extra;
        if (distance == 0 or distance > at or n > out.len - at) return error.Damaged;
        var k: usize = 0;
        while (k < n) : (k += 1) out[at + k] = out[at + k - distance];
        at += n;
    }
    if (at != out.len) return error.Damaged;
    return out;
}

fn snappyCompress(allocator: Allocator, input: []const u8) Error![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    var size = input.len;
    while (size >= 128) {
        try out.append(allocator, @intCast((size & 127) | 128));
        size >>= 7;
    }
    try out.append(allocator, @intCast(size));
    var i: usize = 0;
    while (i < input.len) {
        const n: usize = @min(@as(usize, 60), input.len - i);
        try out.append(allocator, @intCast((n - 1) << 2));
        try out.appendSlice(allocator, input[i..][0..n]);
        i += n;
    }
    return out.toOwnedSlice(allocator);
}

fn zstdRaw(allocator: Allocator, input: []const u8) Error![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    try out.appendSlice(allocator, &.{ 0x28, 0xB5, 0x2F, 0xFD });
    // Single segment, 1-byte frame content size when len < 256, else 2 or 4.
    if (input.len < 256) {
        try out.append(allocator, 0x20);
        try out.append(allocator, @intCast(input.len));
    } else if (input.len < 256 + 256) {
        try out.append(allocator, 0x60);
        const stored: u16 = @intCast(input.len - 256);
        try out.appendSlice(allocator, std.mem.asBytes(&stored));
    } else {
        try out.append(allocator, 0xA0);
        const stored: u32 = @intCast(input.len);
        try out.appendSlice(allocator, std.mem.asBytes(&stored));
    }
    var i: usize = 0;
    while (i < input.len or input.len == 0) {
        const n = @min(input.len - i, 1 << 17);
        const last = i + n == input.len;
        const header: u32 = (@as(u32, @intFromBool(last))) | (@as(u32, @intCast(n)) << 3);
        try out.append(allocator, @intCast(header & 0xff));
        try out.append(allocator, @intCast((header >> 8) & 0xff));
        try out.append(allocator, @intCast((header >> 16) & 0xff));
        try out.appendSlice(allocator, input[i..][0..n]);
        i += n;
        if (input.len == 0) break;
    }
    return out.toOwnedSlice(allocator);
}

test "snappy and gzip round trip" {
    const gpa = std.testing.allocator;
    const src = "hello parquet codec";
    const packed_s = try compress(gpa, .snappy, src);
    defer gpa.free(packed_s);
    const plain_s = try decompress(gpa, .snappy, packed_s, src.len);
    defer gpa.free(plain_s);
    try std.testing.expectEqualStrings(src, plain_s);
    const packed_g = try compress(gpa, .gzip, src);
    defer gpa.free(packed_g);
    const plain_g = try decompress(gpa, .gzip, packed_g, src.len);
    defer gpa.free(plain_g);
    try std.testing.expectEqualStrings(src, plain_g);
    const packed_z = try compress(gpa, .zstd, src);
    defer gpa.free(packed_z);
    const plain_z = try decompress(gpa, .zstd, packed_z, src.len);
    defer gpa.free(plain_z);
    try std.testing.expectEqualStrings(src, plain_z);
}
