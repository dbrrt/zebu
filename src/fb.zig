const std = @import("std");

pub const Error = error{Damaged};

pub const Buf = struct {
    data: []const u8,

    pub fn u16at(self: Buf, at: usize) Error!u16 {
        if (at + 2 > self.data.len) return error.Damaged;
        return std.mem.readInt(u16, self.data[at..][0..2], .little);
    }

    pub fn i32at(self: Buf, at: usize) Error!i32 {
        if (at + 4 > self.data.len) return error.Damaged;
        return std.mem.readInt(i32, self.data[at..][0..4], .little);
    }

    pub fn u32at(self: Buf, at: usize) Error!u32 {
        if (at + 4 > self.data.len) return error.Damaged;
        return std.mem.readInt(u32, self.data[at..][0..4], .little);
    }

    pub fn i64at(self: Buf, at: usize) Error!i64 {
        if (at + 8 > self.data.len) return error.Damaged;
        return std.mem.readInt(i64, self.data[at..][0..8], .little);
    }

    pub fn root(self: Buf) Error!Table {
        const off = try self.u32at(0);
        return self.table(off);
    }

    pub fn table(self: Buf, at: usize) Error!Table {
        if (at + 4 > self.data.len) return error.Damaged;
        const soff = try self.i32at(at);
        const vtable_at = if (soff >= 0)
            at - @as(usize, @intCast(soff))
        else
            at + @as(usize, @intCast(-soff));
        if (vtable_at + 4 > self.data.len) return error.Damaged;
        return .{ .buf = self, .at = at, .vtable = vtable_at };
    }
};

pub const Table = struct {
    buf: Buf,
    at: usize,
    vtable: usize,

    pub fn field(self: Table, id: usize) Error!?usize {
        const vt_size = try self.buf.u16at(self.vtable);
        const slot = 4 + id * 2;
        if (slot + 2 > vt_size) return null;
        const off = try self.buf.u16at(self.vtable + slot);
        if (off == 0) return null;
        return self.at + off;
    }

    pub fn uint8(self: Table, id: usize, default: u8) Error!u8 {
        const at = try self.field(id) orelse return default;
        if (at >= self.buf.data.len) return error.Damaged;
        return self.buf.data[at];
    }

    pub fn int16(self: Table, id: usize, default: i16) Error!i16 {
        const at = try self.field(id) orelse return default;
        return @bitCast(try self.buf.u16at(at));
    }

    pub fn int32(self: Table, id: usize, default: i32) Error!i32 {
        const at = try self.field(id) orelse return default;
        return self.buf.i32at(at);
    }

    pub fn int64(self: Table, id: usize, default: i64) Error!i64 {
        const at = try self.field(id) orelse return default;
        return self.buf.i64at(at);
    }

    pub fn tableField(self: Table, id: usize) Error!?Table {
        const at = try self.field(id) orelse return null;
        const rel = try self.buf.u32at(at);
        return try self.buf.table(at + rel);
    }

    pub fn string(self: Table, id: usize) Error!?[]const u8 {
        const at = try self.field(id) orelse return null;
        const rel = try self.buf.u32at(at);
        const start = at + rel;
        const n = try self.buf.u32at(start);
        if (start + 4 + n > self.buf.data.len) return error.Damaged;
        return self.buf.data[start + 4 .. start + 4 + n];
    }

    pub fn vectorLen(self: Table, id: usize) Error!usize {
        const at = try self.field(id) orelse return 0;
        const rel = try self.buf.u32at(at);
        return try self.buf.u32at(at + rel);
    }

    pub fn vectorTable(self: Table, id: usize, index: usize) Error!Table {
        const at = (try self.field(id)) orelse return error.Damaged;
        const rel = try self.buf.u32at(at);
        const start = at + rel;
        const n = try self.buf.u32at(start);
        if (index >= n) return error.Damaged;
        const elem = start + 4 + index * 4;
        const erel = try self.buf.u32at(elem);
        return self.buf.table(elem + erel);
    }

    pub fn vectorStruct(self: Table, id: usize, index: usize, size: usize) Error!usize {
        const at = (try self.field(id)) orelse return error.Damaged;
        const rel = try self.buf.u32at(at);
        const start = at + rel;
        const n = try self.buf.u32at(start);
        if (index >= n) return error.Damaged;
        return start + 4 + index * size;
    }
};
