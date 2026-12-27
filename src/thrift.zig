const std = @import("std");

pub const Error = error{Damaged};

pub const Kind = enum(u4) { stop, yes, no, byte, short, int, long, double, binary, list, set, map, structure, _ };

pub const Field = struct { id: i16, kind: Kind };

pub const Reader = struct {
    data: []const u8,
    at: usize = 0,

    pub fn byte(self: *Reader) Error!u8 {
        if (self.at >= self.data.len) return error.Damaged;
        const b = self.data[self.at];
        self.at += 1;
        return b;
    }

    pub fn varint(self: *Reader) Error!u64 {
        var v: u64 = 0;
        for (0..10) |i| {
            const b = try self.byte();
            if (i == 9 and b > 1) return error.Damaged;
            v |= @as(u64, b & 127) << @intCast(7 * i);
            if (b < 128) return v;
        }
        return error.Damaged;
    }

    pub fn zigzag(self: *Reader) Error!i64 {
        const v = try self.varint();
        return @bitCast((v >> 1) ^ (~(v & 1) +% 1));
    }

    pub fn bytes(self: *Reader, n: u64) Error![]const u8 {
        if (n > self.data.len - self.at) return error.Damaged;
        const slice = self.data[self.at..][0..@intCast(n)];
        self.at += slice.len;
        return slice;
    }

    pub fn field(self: *Reader, last: *i16) Error!?Field {
        const b = try self.byte();
        const kind: Kind = @enumFromInt(b & 15);
        if (kind == .stop) return null;
        last.* = if (b >> 4 == 0)
            std.math.cast(i16, try self.zigzag()) orelse return error.Damaged
        else
            std.math.add(i16, last.*, b >> 4) catch return error.Damaged;
        return .{ .id = last.*, .kind = kind };
    }

    pub fn integer(self: *Reader, field_info: Field) Error!i64 {
        return switch (field_info.kind) {
            .byte => @as(i8, @bitCast(try self.byte())),
            .short, .int, .long => self.zigzag(),
            else => error.Damaged,
        };
    }

    pub fn text(self: *Reader, field_info: Field) Error![]const u8 {
        if (field_info.kind != .binary) return error.Damaged;
        return self.bytes(try self.varint());
    }

    pub fn listHead(self: *Reader) Error!struct { usize, Kind } {
        const b = try self.byte();
        const n = if (b >> 4 == 15) try self.varint() else b >> 4;
        if (n > self.data.len - self.at) return error.Damaged;
        return .{ @intCast(n), @enumFromInt(b & 15) };
    }

    pub fn skip(self: *Reader, kind: Kind, depth: usize) Error!void {
        if (depth > 32) return error.Damaged;
        switch (kind) {
            .yes, .no => {},
            .byte => _ = try self.byte(),
            .short, .int, .long => _ = try self.varint(),
            .double => _ = try self.bytes(8),
            .binary => _ = try self.bytes(try self.varint()),
            .list, .set => {
                const n, const inner = try self.listHead();
                for (0..n) |_| try self.skipElem(inner, depth);
            },
            .map => {
                const n = try self.varint();
                if (n == 0) return;
                const kinds = try self.byte();
                for (0..@intCast(n)) |_| {
                    try self.skipElem(@enumFromInt(kinds >> 4), depth);
                    try self.skipElem(@enumFromInt(kinds & 15), depth);
                }
            },
            .structure => {
                var last: i16 = 0;
                while (try self.field(&last)) |f| try self.skip(f.kind, depth + 1);
            },
            else => return error.Damaged,
        }
    }

    fn skipElem(self: *Reader, kind: Kind, depth: usize) Error!void {
        if (kind == .yes or kind == .no) return;
        try self.skip(kind, depth + 1);
    }
};

pub const Writer = struct {
    buf: *std.ArrayList(u8),
    allocator: std.mem.Allocator,
    last: i16 = 0,

    pub fn byte(self: *Writer, b: u8) !void {
        try self.buf.append(self.allocator, b);
    }

    pub fn varint(self: *Writer, value: u64) !void {
        var v = value;
        while (v >= 128) {
            try self.byte(@intCast((v & 127) | 128));
            v >>= 7;
        }
        try self.byte(@intCast(v));
    }

    pub fn zigzag(self: *Writer, value: i64) !void {
        const bits: u64 = @bitCast(value);
        try self.varint((bits << 1) ^ @as(u64, @bitCast(value >> 63)));
    }

    pub fn field(self: *Writer, id: i16, kind: Kind) !void {
        const delta = id - self.last;
        if (delta > 0 and delta <= 15) {
            try self.byte(@intCast((@as(u8, @intCast(delta)) << 4) | @intFromEnum(kind)));
        } else {
            try self.byte(@intFromEnum(kind));
            try self.zigzag(id);
        }
        self.last = id;
    }

    pub fn stop(self: *Writer) !void {
        try self.byte(0);
        self.last = 0;
    }

    pub fn i32Field(self: *Writer, id: i16, value: i32) !void {
        try self.field(id, .int);
        try self.zigzag(value);
    }

    pub fn i64Field(self: *Writer, id: i16, value: i64) !void {
        try self.field(id, .long);
        try self.zigzag(value);
    }

    pub fn strField(self: *Writer, id: i16, value: []const u8) !void {
        try self.field(id, .binary);
        try self.varint(value.len);
        try self.buf.appendSlice(self.allocator, value);
    }

    pub fn listField(self: *Writer, id: i16, n: usize, kind: Kind) !void {
        try self.field(id, .list);
        if (n < 15) {
            try self.byte(@intCast((n << 4) | @intFromEnum(kind)));
        } else {
            try self.byte(@as(u8, 0xF0) | @as(u8, @intFromEnum(kind)));
            try self.varint(n);
        }
    }
};
