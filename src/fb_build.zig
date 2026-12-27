const std = @import("std");
const Allocator = std.mem.Allocator;

pub const Builder = struct {
    allocator: Allocator,
    bytes: []u8,
    head: usize,

    pub fn init(allocator: Allocator, capacity: usize) !Builder {
        const bytes = try allocator.alloc(u8, capacity);
        @memset(bytes, 0);
        return .{ .allocator = allocator, .bytes = bytes, .head = capacity };
    }

    pub fn deinit(self: *Builder) void {
        self.allocator.free(self.bytes);
    }

    pub fn offset(self: Builder) u32 {
        return @intCast(self.bytes.len - self.head);
    }

    fn prep(self: *Builder, align_size: usize, additional: usize) !void {
        const off = self.offset();
        const pad = if (align_size == 0) 0 else (align_size - (off % align_size)) % align_size;
        if (self.head < pad + additional) return error.OutOfMemory;
        self.head -= pad + additional;
        @memset(self.bytes[self.head .. self.head + pad], 0);
    }

    pub fn createString(self: *Builder, text: []const u8) !u32 {
        try self.prep(4, 4 + text.len + 1);
        self.bytes[self.head + 4 + text.len] = 0;
        @memcpy(self.bytes[self.head + 4 ..][0..text.len], text);
        std.mem.writeInt(u32, self.bytes[self.head..][0..4], @intCast(text.len), .little);
        return self.offset();
    }

    pub fn createOffsetVector(self: *Builder, offsets: []const u32) !u32 {
        try self.prep(4, 4 + offsets.len * 4);
        var i: usize = offsets.len;
        while (i > 0) {
            i -= 1;
            const elem_pos = self.head + 4 + i * 4;
            const obj_pos = self.bytes.len - offsets[i];
            std.mem.writeInt(u32, self.bytes[elem_pos..][0..4], @intCast(obj_pos - elem_pos), .little);
        }
        std.mem.writeInt(u32, self.bytes[self.head..][0..4], @intCast(offsets.len), .little);
        return self.offset();
    }

    pub fn startTable(self: *Builder) u32 {
        return self.offset();
    }

    pub fn addU8(self: *Builder, v: u8) !u32 {
        if (self.head < 1) return error.OutOfMemory;
        self.head -= 1;
        self.bytes[self.head] = v;
        return self.offset();
    }

    pub fn addBool(self: *Builder, v: bool) !u32 {
        return self.addU8(@intFromBool(v));
    }

    pub fn addI16(self: *Builder, v: i16) !u32 {
        try self.prep(2, 2);
        std.mem.writeInt(i16, self.bytes[self.head..][0..2], v, .little);
        return self.offset();
    }

    pub fn addU32(self: *Builder, v: u32) !u32 {
        try self.prep(4, 4);
        std.mem.writeInt(u32, self.bytes[self.head..][0..4], v, .little);
        return self.offset();
    }

    pub fn addI32(self: *Builder, v: i32) !u32 {
        try self.prep(4, 4);
        std.mem.writeInt(i32, self.bytes[self.head..][0..4], v, .little);
        return self.offset();
    }

    pub fn addI64(self: *Builder, v: i64) !u32 {
        try self.prep(8, 8);
        std.mem.writeInt(i64, self.bytes[self.head..][0..8], v, .little);
        return self.offset();
    }

    pub fn addOffset(self: *Builder, target: u32) !u32 {
        try self.prep(4, 4);
        const pos = self.head;
        const obj_pos = self.bytes.len - target;
        std.mem.writeInt(u32, self.bytes[pos..][0..4], @intCast(obj_pos - pos), .little);
        return self.offset();
    }

    pub fn endTable(self: *Builder, field_offs: []const ?u32) !u32 {
        try self.prep(4, 4);
        const table_pos = self.head;
        const vt_len: u16 = @intCast(4 + field_offs.len * 2);
        const body_len: u16 = @intCast(self.bytes.len - table_pos);
        if (self.head < vt_len) return error.OutOfMemory;
        self.head -= vt_len;
        const vt = self.head;
        std.mem.writeInt(u16, self.bytes[vt..][0..2], vt_len, .little);
        std.mem.writeInt(u16, self.bytes[vt + 2 ..][0..2], body_len, .little);
        for (field_offs, 0..) |fo, i| {
            const slot: u16 = if (fo) |abs| blk: {
                const field_pos = self.bytes.len - abs;
                break :blk @intCast(field_pos - table_pos);
            } else 0;
            std.mem.writeInt(u16, self.bytes[vt + 4 + i * 2 ..][0..2], slot, .little);
        }
        const soff: i32 = @intCast(@as(isize, @intCast(table_pos)) - @as(isize, @intCast(vt)));
        std.mem.writeInt(i32, self.bytes[table_pos..][0..4], soff, .little);
        return @intCast(self.bytes.len - table_pos);
    }

    pub fn finish(self: *Builder, root: u32) ![]u8 {
        try self.prep(4, 4);
        const root_pos = self.bytes.len - root;
        std.mem.writeInt(u32, self.bytes[self.head..][0..4], @intCast(root_pos - self.head), .little);
        return self.allocator.dupe(u8, self.bytes[self.head..]);
    }
};
