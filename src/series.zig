const std = @import("std");
const bitmap = @import("bitmap.zig");
const DType = @import("dtype.zig").DType;
const Allocator = std.mem.Allocator;

pub const Error = error{
    TypeMismatch,
    LengthMismatch,
    Overflow,
    CastFailed,
    MissingColumn,
    DuplicateName,
    SchemaMismatch,
    Compute,
    Damaged,
} || Allocator.Error;

pub const Utf8 = struct {
    offsets: []u32,
    bytes: []u8,

    pub fn deinit(self: *Utf8, allocator: Allocator) void {
        allocator.free(self.offsets);
        allocator.free(self.bytes);
        self.* = undefined;
    }

    pub fn get(self: Utf8, i: usize) []const u8 {
        return self.bytes[self.offsets[i]..self.offsets[i + 1]];
    }
};

pub const ListI64 = struct {
    offsets: []u32,
    values: []i64,
    child_valid: ?[]u64,

    pub fn deinit(self: *ListI64, allocator: Allocator) void {
        allocator.free(self.offsets);
        allocator.free(self.values);
        if (self.child_valid) |v| allocator.free(v);
        self.* = undefined;
    }
};

pub const Data = union(DType) {
    i64: []i64,
    f64: []f64,
    boolean: []bool,
    utf8: Utf8,
    date: []i32,
    datetime: []i64,
    list_i64: ListI64,
};

pub const Series = struct {
    allocator: Allocator,
    name: []u8,
    dtype: DType,
    len: usize,
    valid: ?[]u64,
    data: Data,

    pub fn deinit(self: *Series) void {
        const a = self.allocator;
        a.free(self.name);
        if (self.valid) |v| a.free(v);
        switch (self.data) {
            .i64 => |s| a.free(s),
            .f64 => |s| a.free(s),
            .boolean => |s| a.free(s),
            .utf8 => |*u| u.deinit(a),
            .date => |s| a.free(s),
            .datetime => |s| a.free(s),
            .list_i64 => |*l| l.deinit(a),
        }
        self.* = undefined;
    }

    pub fn clone(self: Series) Error!Series {
        return cloneSeries(self);
    }

    pub fn isNull(self: Series, i: usize) bool {
        if (self.valid) |bits| return !bitmap.isValid(bits, i);
        return false;
    }

    pub fn nullCount(self: Series) usize {
        if (self.valid) |bits| return self.len - bitmap.countValid(bits, self.len);
        return 0;
    }

    pub fn rename(self: *Series, name: []const u8) Allocator.Error!void {
        const copy = try self.allocator.dupe(u8, name);
        self.allocator.free(self.name);
        self.name = copy;
    }

    pub fn fromI64(allocator: Allocator, name: []const u8, values: []const i64) Error!Series {
        const data = try allocator.dupe(i64, values);
        errdefer allocator.free(data);
        return .{
            .allocator = allocator,
            .name = try allocator.dupe(u8, name),
            .dtype = .i64,
            .len = values.len,
            .valid = null,
            .data = .{ .i64 = data },
        };
    }

    pub fn fromI64Nulls(allocator: Allocator, name: []const u8, values: []const ?i64) Error!Series {
        const data = try allocator.alloc(i64, values.len);
        errdefer allocator.free(data);
        const bits = try bitmap.allocAllValid(allocator, values.len);
        errdefer allocator.free(bits);
        var any_null = false;
        for (values, 0..) |v, i| {
            if (v) |n| {
                data[i] = n;
            } else {
                data[i] = 0;
                bitmap.setValid(bits, i, false);
                any_null = true;
            }
        }
        if (!any_null) allocator.free(bits);
        return .{
            .allocator = allocator,
            .name = try allocator.dupe(u8, name),
            .dtype = .i64,
            .len = values.len,
            .valid = if (any_null) bits else null,
            .data = .{ .i64 = data },
        };
    }

    pub fn fromF64(allocator: Allocator, name: []const u8, values: []const f64) Error!Series {
        const data = try allocator.dupe(f64, values);
        errdefer allocator.free(data);
        return .{
            .allocator = allocator,
            .name = try allocator.dupe(u8, name),
            .dtype = .f64,
            .len = values.len,
            .valid = null,
            .data = .{ .f64 = data },
        };
    }

    pub fn fromF64Nulls(allocator: Allocator, name: []const u8, values: []const ?f64) Error!Series {
        const data = try allocator.alloc(f64, values.len);
        errdefer allocator.free(data);
        const bits = try bitmap.allocAllValid(allocator, values.len);
        errdefer allocator.free(bits);
        var any_null = false;
        for (values, 0..) |v, i| {
            if (v) |n| {
                data[i] = n;
            } else {
                data[i] = 0;
                bitmap.setValid(bits, i, false);
                any_null = true;
            }
        }
        if (!any_null) allocator.free(bits);
        return .{
            .allocator = allocator,
            .name = try allocator.dupe(u8, name),
            .dtype = .f64,
            .len = values.len,
            .valid = if (any_null) bits else null,
            .data = .{ .f64 = data },
        };
    }

    pub fn fromBool(allocator: Allocator, name: []const u8, values: []const bool) Error!Series {
        const data = try allocator.dupe(bool, values);
        errdefer allocator.free(data);
        return .{
            .allocator = allocator,
            .name = try allocator.dupe(u8, name),
            .dtype = .boolean,
            .len = values.len,
            .valid = null,
            .data = .{ .boolean = data },
        };
    }

    pub fn fromBoolNulls(allocator: Allocator, name: []const u8, values: []const ?bool) Error!Series {
        const data = try allocator.alloc(bool, values.len);
        errdefer allocator.free(data);
        const bits = try bitmap.allocAllValid(allocator, values.len);
        errdefer allocator.free(bits);
        var any_null = false;
        for (values, 0..) |v, i| {
            if (v) |n| {
                data[i] = n;
            } else {
                data[i] = false;
                bitmap.setValid(bits, i, false);
                any_null = true;
            }
        }
        if (!any_null) allocator.free(bits);
        return .{
            .allocator = allocator,
            .name = try allocator.dupe(u8, name),
            .dtype = .boolean,
            .len = values.len,
            .valid = if (any_null) bits else null,
            .data = .{ .boolean = data },
        };
    }

    pub fn fromUtf8(allocator: Allocator, name: []const u8, values: []const []const u8) Error!Series {
        var optional = try allocator.alloc(?[]const u8, values.len);
        defer allocator.free(optional);
        for (values, 0..) |v, i| optional[i] = v;
        return fromUtf8Nulls(allocator, name, optional);
    }

    pub fn fromUtf8Nulls(allocator: Allocator, name: []const u8, values: []const ?[]const u8) Error!Series {
        const offsets = try allocator.alloc(u32, values.len + 1);
        errdefer allocator.free(offsets);
        var total: usize = 0;
        offsets[0] = 0;
        for (values, 0..) |v, i| {
            if (v) |s| total += s.len;
            if (total > std.math.maxInt(u32)) return error.Overflow;
            offsets[i + 1] = @intCast(total);
        }
        const bytes = try allocator.alloc(u8, total);
        errdefer allocator.free(bytes);
        const bits = try bitmap.allocAllValid(allocator, values.len);
        errdefer allocator.free(bits);
        var any_null = false;
        var at: usize = 0;
        for (values, 0..) |v, i| {
            if (v) |s| {
                @memcpy(bytes[at..][0..s.len], s);
                at += s.len;
            } else {
                bitmap.setValid(bits, i, false);
                any_null = true;
            }
        }
        if (!any_null) allocator.free(bits);
        return .{
            .allocator = allocator,
            .name = try allocator.dupe(u8, name),
            .dtype = .utf8,
            .len = values.len,
            .valid = if (any_null) bits else null,
            .data = .{ .utf8 = .{ .offsets = offsets, .bytes = bytes } },
        };
    }

    pub fn i64At(self: Series, i: usize) Error!i64 {
        if (self.dtype != .i64) return error.TypeMismatch;
        return self.data.i64[i];
    }

    pub fn f64At(self: Series, i: usize) Error!f64 {
        if (self.dtype != .f64) return error.TypeMismatch;
        return self.data.f64[i];
    }

    pub fn boolAt(self: Series, i: usize) Error!bool {
        if (self.dtype != .boolean) return error.TypeMismatch;
        return self.data.boolean[i];
    }

    pub fn utf8At(self: Series, i: usize) Error![]const u8 {
        if (self.dtype != .utf8) return error.TypeMismatch;
        return self.data.utf8.get(i);
    }

    pub fn take(self: Series, indices: []const usize) Error!Series {
        return takeSeries(self, indices);
    }

    pub fn slice(self: Series, offset: usize, length: usize) Error!Series {
        const start = @min(offset, self.len);
        const end = @min(start + length, self.len);
        const idx = try self.allocator.alloc(usize, end - start);
        defer self.allocator.free(idx);
        for (idx, 0..) |*slot, i| slot.* = start + i;
        return takeSeries(self, idx);
    }
};

pub fn emptyLike(allocator: Allocator, name: []const u8, dtype: DType, len: usize) Error!Series {
    const bits = try bitmap.allocAllValid(allocator, len);
    errdefer allocator.free(bits);
    const data: Data = switch (dtype) {
        .i64 => .{ .i64 = try allocator.alloc(i64, len) },
        .f64 => .{ .f64 = try allocator.alloc(f64, len) },
        .boolean => .{ .boolean = try allocator.alloc(bool, len) },
        .utf8 => .{ .utf8 = .{
            .offsets = try allocator.alloc(u32, len + 1),
            .bytes = try allocator.alloc(u8, 0),
        } },
        .date => .{ .date = try allocator.alloc(i32, len) },
        .datetime => .{ .datetime = try allocator.alloc(i64, len) },
        .list_i64 => .{ .list_i64 = .{
            .offsets = try allocator.alloc(u32, len + 1),
            .values = try allocator.alloc(i64, 0),
            .child_valid = null,
        } },
    };
    switch (data) {
        .i64 => |s| @memset(s, 0),
        .f64 => |s| @memset(s, 0),
        .boolean => |s| @memset(s, false),
        .date => |s| @memset(s, 0),
        .datetime => |s| @memset(s, 0),
        .utf8 => |u| @memset(u.offsets, 0),
        .list_i64 => |l| @memset(l.offsets, 0),
    }
    return .{
        .allocator = allocator,
        .name = try allocator.dupe(u8, name),
        .dtype = dtype,
        .len = len,
        .valid = bits,
        .data = data,
    };
}

pub fn copyValue(dst: *Series, di: usize, src: Series, si: usize) Error!void {
    if (dst.dtype != src.dtype) return error.TypeMismatch;
    if (src.isNull(si)) {
        if (dst.valid) |bits| bitmap.setValid(bits, di, false);
        return;
    }
    if (dst.valid) |bits| bitmap.setValid(bits, di, true);
    switch (src.data) {
        .i64 => |s| dst.data.i64[di] = s[si],
        .f64 => |s| dst.data.f64[di] = s[si],
        .boolean => |s| dst.data.boolean[di] = s[si],
        .date => |s| dst.data.date[di] = s[si],
        .datetime => |s| dst.data.datetime[di] = s[si],
        .utf8 => return error.TypeMismatch, // rebuilt by takeUtf8
        .list_i64 => return error.TypeMismatch,
    }
}

fn cloneSeries(src: Series) Error!Series {
    const a = src.allocator;
    const name = try a.dupe(u8, src.name);
    errdefer a.free(name);
    const valid = if (src.valid) |bits| try a.dupe(u64, bits) else null;
    errdefer if (valid) |bits| a.free(bits);
    const data: Data = switch (src.data) {
        .i64 => |s| .{ .i64 = try a.dupe(i64, s) },
        .f64 => |s| .{ .f64 = try a.dupe(f64, s) },
        .boolean => |s| .{ .boolean = try a.dupe(bool, s) },
        .date => |s| .{ .date = try a.dupe(i32, s) },
        .datetime => |s| .{ .datetime = try a.dupe(i64, s) },
        .utf8 => |u| .{ .utf8 = .{
            .offsets = try a.dupe(u32, u.offsets),
            .bytes = try a.dupe(u8, u.bytes),
        } },
        .list_i64 => |l| .{ .list_i64 = .{
            .offsets = try a.dupe(u32, l.offsets),
            .values = try a.dupe(i64, l.values),
            .child_valid = if (l.child_valid) |v| try a.dupe(u64, v) else null,
        } },
    };
    return .{
        .allocator = a,
        .name = name,
        .dtype = src.dtype,
        .len = src.len,
        .valid = valid,
        .data = data,
    };
}

fn copyValid(src: Series, indices: []const usize, allocator: Allocator) Error!?[]u64 {
    if (src.valid == null) return null;
    var any_null = false;
    const bits = try bitmap.allocAllValid(allocator, indices.len);
    errdefer allocator.free(bits);
    for (indices, 0..) |si, i| {
        if (src.isNull(si)) {
            bitmap.setValid(bits, i, false);
            any_null = true;
        }
    }
    if (!any_null) {
        allocator.free(bits);
        return null;
    }
    return bits;
}

/// Rebuild a utf8 or list series by taking rows. Numeric take uses tight loops.
pub fn takeSeries(src: Series, indices: []const usize) Error!Series {
    switch (src.dtype) {
        .utf8 => return takeUtf8(src, indices),
        .list_i64 => return takeList(src, indices),
        else => return takeNumeric(src, indices),
    }
}

fn takeNumeric(src: Series, indices: []const usize) Error!Series {
    const a = src.allocator;
    const name = try a.dupe(u8, src.name);
    errdefer a.free(name);
    const valid = try copyValid(src, indices, a);
    errdefer if (valid) |bits| a.free(bits);
    const data: Data = switch (src.dtype) {
        .i64 => blk: {
            const out = try a.alloc(i64, indices.len);
            if (src.valid == null) {
                for (indices, 0..) |si, i| out[i] = src.data.i64[si];
            } else {
                for (indices, 0..) |si, i| out[i] = if (src.isNull(si)) 0 else src.data.i64[si];
            }
            break :blk .{ .i64 = out };
        },
        .f64 => blk: {
            const out = try a.alloc(f64, indices.len);
            for (indices, 0..) |si, i| out[i] = if (src.isNull(si)) 0 else src.data.f64[si];
            break :blk .{ .f64 = out };
        },
        .boolean => blk: {
            const out = try a.alloc(bool, indices.len);
            for (indices, 0..) |si, i| out[i] = if (src.isNull(si)) false else src.data.boolean[si];
            break :blk .{ .boolean = out };
        },
        .date => blk: {
            const out = try a.alloc(i32, indices.len);
            for (indices, 0..) |si, i| out[i] = if (src.isNull(si)) 0 else src.data.date[si];
            break :blk .{ .date = out };
        },
        .datetime => blk: {
            const out = try a.alloc(i64, indices.len);
            for (indices, 0..) |si, i| out[i] = if (src.isNull(si)) 0 else src.data.datetime[si];
            break :blk .{ .datetime = out };
        },
        else => return error.TypeMismatch,
    };
    return .{
        .allocator = a,
        .name = name,
        .dtype = src.dtype,
        .len = indices.len,
        .valid = valid,
        .data = data,
    };
}

fn takeUtf8(src: Series, indices: []const usize) Error!Series {
    const a = src.allocator;
    const offsets = try a.alloc(u32, indices.len + 1);
    errdefer a.free(offsets);
    const src_off = src.data.utf8.offsets;
    var total: usize = 0;
    offsets[0] = 0;
    for (indices, 0..) |si, i| {
        if (!src.isNull(si)) total += src_off[si + 1] - src_off[si];
        if (total > std.math.maxInt(u32)) return error.Overflow;
        offsets[i + 1] = @intCast(total);
    }
    const bytes = try a.alloc(u8, total);
    errdefer a.free(bytes);
    var at: usize = 0;
    for (indices) |si| {
        if (src.isNull(si)) continue;
        const start = src_off[si];
        const len = src_off[si + 1] - start;
        @memcpy(bytes[at..][0..len], src.data.utf8.bytes[start..][0..len]);
        at += len;
    }
    const valid = try copyValid(src, indices, a);
    errdefer if (valid) |bits| a.free(bits);
    return .{
        .allocator = a,
        .name = try a.dupe(u8, src.name),
        .dtype = .utf8,
        .len = indices.len,
        .valid = valid,
        .data = .{ .utf8 = .{ .offsets = offsets, .bytes = bytes } },
    };
}

fn takeList(src: Series, indices: []const usize) Error!Series {
    const a = src.allocator;
    var total: usize = 0;
    for (indices) |si| {
        if (src.isNull(si)) continue;
        const start = src.data.list_i64.offsets[si];
        const end = src.data.list_i64.offsets[si + 1];
        total += end - start;
    }
    const offsets = try a.alloc(u32, indices.len + 1);
    errdefer a.free(offsets);
    const values = try a.alloc(i64, total);
    errdefer a.free(values);
    const bits = try bitmap.allocAllValid(a, indices.len);
    errdefer a.free(bits);
    var any_null = false;
    var at: u32 = 0;
    offsets[0] = 0;
    for (indices, 0..) |si, i| {
        if (src.isNull(si)) {
            bitmap.setValid(bits, i, false);
            any_null = true;
            offsets[i + 1] = at;
            continue;
        }
        const start = src.data.list_i64.offsets[si];
        const end = src.data.list_i64.offsets[si + 1];
        const n = end - start;
        @memcpy(values[at..][0..n], src.data.list_i64.values[start..end]);
        at += n;
        offsets[i + 1] = at;
    }
    if (!any_null) a.free(bits);
    return .{
        .allocator = a,
        .name = try a.dupe(u8, src.name),
        .dtype = .list_i64,
        .len = indices.len,
        .valid = if (any_null) bits else null,
        .data = .{ .list_i64 = .{ .offsets = offsets, .values = values, .child_valid = null } },
    };
}

pub fn seriesEqual(a: Series, b: Series) bool {
    if (a.dtype != b.dtype or a.len != b.len) return false;
    if (!std.mem.eql(u8, a.name, b.name)) return false;
    var i: usize = 0;
    while (i < a.len) : (i += 1) {
        const an = a.isNull(i);
        const bn = b.isNull(i);
        if (an != bn) return false;
        if (an) continue;
        switch (a.dtype) {
            .i64 => if (a.data.i64[i] != b.data.i64[i]) return false,
            .f64 => if (a.data.f64[i] != b.data.f64[i]) return false,
            .boolean => if (a.data.boolean[i] != b.data.boolean[i]) return false,
            .date => if (a.data.date[i] != b.data.date[i]) return false,
            .datetime => if (a.data.datetime[i] != b.data.datetime[i]) return false,
            .utf8 => if (!std.mem.eql(u8, a.data.utf8.get(i), b.data.utf8.get(i))) return false,
            .list_i64 => {
                const as = a.data.list_i64.offsets[i];
                const ae = a.data.list_i64.offsets[i + 1];
                const bs = b.data.list_i64.offsets[i];
                const be = b.data.list_i64.offsets[i + 1];
                if (!std.mem.eql(i64, a.data.list_i64.values[as..ae], b.data.list_i64.values[bs..be])) return false;
            },
        }
    }
    return true;
}

test "i64 series reports values" {
    const gpa = std.testing.allocator;
    var s = try Series.fromI64(gpa, "a", &.{ 1, 2, 3 });
    defer s.deinit();
    try std.testing.expectEqual(@as(usize, 3), s.len);
    try std.testing.expectEqual(@as(i64, 2), try s.i64At(1));
    try std.testing.expect(!s.isNull(0));
}

test "null series marks the missing value" {
    const gpa = std.testing.allocator;
    var s = try Series.fromI64Nulls(gpa, "a", &.{ 1, null, 3 });
    defer s.deinit();
    try std.testing.expect(!s.isNull(0));
    try std.testing.expect(s.isNull(1));
    try std.testing.expect(!s.isNull(2));
    try std.testing.expectEqual(@as(usize, 1), s.nullCount());
}
