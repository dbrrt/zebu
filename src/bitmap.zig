const std = @import("std");
const Allocator = std.mem.Allocator;

pub fn wordsFor(len: usize) usize {
    return (len + 63) / 64;
}

pub fn allocAllValid(allocator: Allocator, len: usize) Allocator.Error![]u64 {
    const words = try allocator.alloc(u64, wordsFor(len));
    @memset(words, std.math.maxInt(u64));
    if (len % 64 != 0 and words.len > 0) {
        const keep: u6 = @intCast(len % 64);
        words[words.len - 1] = (@as(u64, 1) << keep) - 1;
    }
    return words;
}

pub fn isValid(bits: []const u64, i: usize) bool {
    return (bits[i / 64] >> @intCast(i % 64)) & 1 == 1;
}

pub fn setValid(bits: []u64, i: usize, valid: bool) void {
    const mask = @as(u64, 1) << @intCast(i % 64);
    if (valid) bits[i / 64] |= mask else bits[i / 64] &= ~mask;
}

pub fn countValid(bits: []const u64, len: usize) usize {
    var n: usize = 0;
    var i: usize = 0;
    while (i < len) : (i += 1) {
        if (isValid(bits, i)) n += 1;
    }
    return n;
}
