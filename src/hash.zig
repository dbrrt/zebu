const std = @import("std");
const Series = @import("series.zig").Series;
const Error = @import("series.zig").Error;
const Allocator = std.mem.Allocator;

fn mix(x: u64) u64 {
    var z = x +% 0x9e3779b97f4a7c15;
    z = (z ^ (z >> 30)) *% 0xbf58476d1ce4e5b9;
    z = (z ^ (z >> 27)) *% 0x94d049bb133111eb;
    return z ^ (z >> 31);
}

pub fn hashBytes(bytes: []const u8) u64 {
    return std.hash.Wyhash.hash(0, bytes);
}

pub fn hashI64(v: i64) u64 {
    return mix(@bitCast(v));
}

pub const I64Map = struct {
    allocator: Allocator,
    keys: []i64,
    vals: []u32,
    used: []bool,
    null_slot: ?u32 = null,
    len: usize = 0,

    pub fn init(allocator: Allocator, cap_hint: usize) Error!I64Map {
        var cap: usize = 8;
        while (cap < cap_hint * 2) cap *= 2;
        const used = try allocator.alloc(bool, cap);
        @memset(used, false);
        return .{
            .allocator = allocator,
            .keys = try allocator.alloc(i64, cap),
            .vals = try allocator.alloc(u32, cap),
            .used = used,
        };
    }

    pub fn deinit(self: *I64Map) void {
        self.allocator.free(self.keys);
        self.allocator.free(self.vals);
        self.allocator.free(self.used);
        self.* = undefined;
    }

    fn grow(self: *I64Map) Error!void {
        const old_keys = self.keys;
        const old_vals = self.vals;
        const old_used = self.used;
        const cap = old_keys.len * 2;
        self.keys = try self.allocator.alloc(i64, cap);
        self.vals = try self.allocator.alloc(u32, cap);
        self.used = try self.allocator.alloc(bool, cap);
        @memset(self.used, false);
        self.len = 0;
        const saved_null = self.null_slot;
        self.null_slot = saved_null;
        for (old_keys, old_vals, old_used) |k, v, u| {
            if (!u) continue;
            _ = try self.put(k, v);
        }
        self.allocator.free(old_keys);
        self.allocator.free(old_vals);
        self.allocator.free(old_used);
    }

    pub fn get(self: I64Map, key: i64) ?u32 {
        const mask = self.keys.len - 1;
        var i = hashI64(key) & mask;
        while (self.used[i]) : (i = (i + 1) & mask) {
            if (self.keys[i] == key) return self.vals[i];
        }
        return null;
    }

    pub fn put(self: *I64Map, key: i64, val: u32) Error!u32 {
        if (self.len * 10 >= self.keys.len * 7) try self.grow();
        const mask = self.keys.len - 1;
        var i = hashI64(key) & mask;
        while (self.used[i]) : (i = (i + 1) & mask) {
            if (self.keys[i] == key) return self.vals[i];
        }
        self.used[i] = true;
        self.keys[i] = key;
        self.vals[i] = val;
        self.len += 1;
        return val;
    }
};

pub const Utf8Map = struct {
    allocator: Allocator,
    keys: [][]const u8,
    vals: []u32,
    used: []bool,
    hashes: []u64,
    null_slot: ?u32 = null,
    len: usize = 0,

    pub fn init(allocator: Allocator, cap_hint: usize) Error!Utf8Map {
        var cap: usize = 8;
        while (cap < cap_hint * 2) cap *= 2;
        const used = try allocator.alloc(bool, cap);
        @memset(used, false);
        return .{
            .allocator = allocator,
            .keys = try allocator.alloc([]const u8, cap),
            .vals = try allocator.alloc(u32, cap),
            .used = used,
            .hashes = try allocator.alloc(u64, cap),
        };
    }

    pub fn deinit(self: *Utf8Map) void {
        self.allocator.free(self.keys);
        self.allocator.free(self.vals);
        self.allocator.free(self.used);
        self.allocator.free(self.hashes);
        self.* = undefined;
    }

    fn grow(self: *Utf8Map) Error!void {
        const old_keys = self.keys;
        const old_vals = self.vals;
        const old_used = self.used;
        const old_hashes = self.hashes;
        const cap = old_keys.len * 2;
        self.keys = try self.allocator.alloc([]const u8, cap);
        self.vals = try self.allocator.alloc(u32, cap);
        self.used = try self.allocator.alloc(bool, cap);
        self.hashes = try self.allocator.alloc(u64, cap);
        @memset(self.used, false);
        self.len = 0;
        for (old_keys, old_vals, old_used) |k, v, u| {
            if (!u) continue;
            _ = try self.put(k, v);
        }
        self.allocator.free(old_keys);
        self.allocator.free(old_vals);
        self.allocator.free(old_used);
        self.allocator.free(old_hashes);
    }

    pub fn get(self: Utf8Map, key: []const u8) ?u32 {
        const h = hashBytes(key);
        const mask = self.keys.len - 1;
        var i = h & mask;
        while (self.used[i]) : (i = (i + 1) & mask) {
            if (self.hashes[i] == h and std.mem.eql(u8, self.keys[i], key)) return self.vals[i];
        }
        return null;
    }

    pub fn put(self: *Utf8Map, key: []const u8, val: u32) Error!u32 {
        if (self.len * 10 >= self.keys.len * 7) try self.grow();
        const h = hashBytes(key);
        const mask = self.keys.len - 1;
        var i = h & mask;
        while (self.used[i]) : (i = (i + 1) & mask) {
            if (self.hashes[i] == h and std.mem.eql(u8, self.keys[i], key)) return self.vals[i];
        }
        self.used[i] = true;
        self.keys[i] = key;
        self.hashes[i] = h;
        self.vals[i] = val;
        self.len += 1;
        return val;
    }
};

pub fn keyHash(series: Series, i: usize) u64 {
    if (series.isNull(i)) return 0x9e3779b97f4a7c15;
    return switch (series.dtype) {
        .i64 => hashI64(series.data.i64[i]),
        .utf8 => hashBytes(series.data.utf8.get(i)),
        .boolean => mix(@intFromBool(series.data.boolean[i])),
        .f64 => mix(@bitCast(series.data.f64[i])),
        .date => mix(@as(u64, @bitCast(@as(i64, series.data.date[i])))),
        .datetime => hashI64(series.data.datetime[i]),
        .list_i64 => hashList(series, i),
    };
}

fn hashList(series: Series, i: usize) u64 {
    const start = series.data.list_i64.offsets[i];
    const end = series.data.list_i64.offsets[i + 1];
    var h: u64 = 0x9e3779b97f4a7c15;
    var k = start;
    while (k < end) : (k += 1) h = mix(h ^ hashI64(series.data.list_i64.values[k]));
    return h;
}

pub fn keysEqual(series: Series, a: usize, b: usize) bool {
    const an = series.isNull(a);
    const bn = series.isNull(b);
    if (an or bn) return an and bn;
    return switch (series.dtype) {
        .i64 => series.data.i64[a] == series.data.i64[b],
        .utf8 => std.mem.eql(u8, series.data.utf8.get(a), series.data.utf8.get(b)),
        .boolean => series.data.boolean[a] == series.data.boolean[b],
        .f64 => series.data.f64[a] == series.data.f64[b],
        .date => series.data.date[a] == series.data.date[b],
        .datetime => series.data.datetime[a] == series.data.datetime[b],
        .list_i64 => listEqual(series, a, b),
    };
}

fn listEqual(series: Series, a: usize, b: usize) bool {
    const as = series.data.list_i64.offsets[a];
    const ae = series.data.list_i64.offsets[a + 1];
    const bs = series.data.list_i64.offsets[b];
    const be = series.data.list_i64.offsets[b + 1];
    return std.mem.eql(i64, series.data.list_i64.values[as..ae], series.data.list_i64.values[bs..be]);
}
