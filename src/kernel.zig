const std = @import("std");
const Series = @import("series.zig").Series;
const Error = @import("series.zig").Error;
const bitmap = @import("bitmap.zig");

pub const Mask = struct {
    bits: []u64,
    nulls: ?[]u64,
    len: usize,
    allocator: std.mem.Allocator,

    pub fn deinit(self: *Mask) void {
        self.allocator.free(self.bits);
        if (self.nulls) |n| self.allocator.free(n);
        self.* = undefined;
    }

    pub fn isTrue(self: Mask, i: usize) bool {
        if (self.nulls) |n| {
            if (!bitmap.isValid(n, i)) return false;
        }
        return bitmap.isValid(self.bits, i);
    }
};

pub fn allocMask(allocator: std.mem.Allocator, len: usize) Error!Mask {
    const bits = try allocator.alloc(u64, bitmap.wordsFor(len));
    @memset(bits, 0);
    return .{ .bits = bits, .nulls = null, .len = len, .allocator = allocator };
}

pub fn setBit(bits: []u64, i: usize, on: bool) void {
    bitmap.setValid(bits, i, on);
}

pub const Cmp = enum { eq, ne, lt, le, gt, ge };

pub fn cmpI64Lit(series: Series, lit: i64, op: Cmp) Error!Mask {
    if (series.dtype != .i64) return error.TypeMismatch;
    var mask = try allocMask(series.allocator, series.len);
    errdefer mask.deinit();
    if (series.valid) |v| {
        mask.nulls = try series.allocator.dupe(u64, v);
    }
    const lanes = std.simd.suggestVectorLength(i64) orelse 2;
    _ = lanes;
    const V = @Vector(2, i64);
    const splat: V = @splat(lit);
    var i: usize = 0;
    while (i + 2 <= series.len) : (i += 2) {
        if (series.isNull(i) or series.isNull(i + 1)) {
            scalarCmp(series, lit, op, mask, i);
            scalarCmp(series, lit, op, mask, i + 1);
            continue;
        }
        const vals: V = series.data.i64[i..][0..2].*;
        const hit: @Vector(2, bool) = switch (op) {
            .eq => vals == splat,
            .ne => vals != splat,
            .lt => vals < splat,
            .le => vals <= splat,
            .gt => vals > splat,
            .ge => vals >= splat,
        };
        if (hit[0]) setBit(mask.bits, i, true);
        if (hit[1]) setBit(mask.bits, i + 1, true);
    }
    while (i < series.len) : (i += 1) scalarCmp(series, lit, op, mask, i);
    return mask;
}

fn scalarCmp(series: Series, lit: i64, op: Cmp, mask: Mask, i: usize) void {
    if (series.isNull(i)) return;
    const v = series.data.i64[i];
    const hit = switch (op) {
        .eq => v == lit,
        .ne => v != lit,
        .lt => v < lit,
        .le => v <= lit,
        .gt => v > lit,
        .ge => v >= lit,
    };
    if (hit) setBit(mask.bits, i, true);
}

pub fn maskFromBool(series: Series) Error!Mask {
    if (series.dtype != .boolean) return error.TypeMismatch;
    var mask = try allocMask(series.allocator, series.len);
    errdefer mask.deinit();
    if (series.valid) |v| mask.nulls = try series.allocator.dupe(u64, v);
    var i: usize = 0;
    while (i < series.len) : (i += 1) {
        if (!series.isNull(i) and series.data.boolean[i]) setBit(mask.bits, i, true);
    }
    return mask;
}

pub fn compact(mask: Mask, allocator: std.mem.Allocator) Error![]usize {
    var n: usize = 0;
    var i: usize = 0;
    while (i < mask.len) : (i += 1) {
        if (mask.isTrue(i)) n += 1;
    }
    const idx = try allocator.alloc(usize, n);
    var at: usize = 0;
    i = 0;
    while (i < mask.len) : (i += 1) {
        if (mask.isTrue(i)) {
            idx[at] = i;
            at += 1;
        }
    }
    return idx;
}

pub fn scalarMaskEqual(a: Mask, series: Series, lit: i64) bool {
    var i: usize = 0;
    while (i < series.len) : (i += 1) {
        const expect = !series.isNull(i) and series.data.i64[i] > lit;
        if (a.isTrue(i) != expect) return false;
    }
    return true;
}
