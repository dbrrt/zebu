const std = @import("std");
const series_mod = @import("series.zig");
const Series = series_mod.Series;
const Error = series_mod.Error;
const DType = @import("dtype.zig").DType;
const Allocator = std.mem.Allocator;

pub const DataFrame = struct {
    allocator: Allocator,
    columns: []Series,
    height: usize,

    pub fn deinit(self: *DataFrame) void {
        for (self.columns) |*col| col.deinit();
        self.allocator.free(self.columns);
        self.* = undefined;
    }

    pub fn init(allocator: Allocator, columns: []const Series) Error!DataFrame {
        if (columns.len == 0) {
            return .{
                .allocator = allocator,
                .columns = try allocator.alloc(Series, 0),
                .height = 0,
            };
        }
        const height = columns[0].len;
        for (columns) |col| {
            if (col.len != height) return error.LengthMismatch;
        }
        const owned = try allocator.alloc(Series, columns.len);
        errdefer allocator.free(owned);
        var i: usize = 0;
        errdefer {
            var j: usize = 0;
            while (j < i) : (j += 1) owned[j].deinit();
        }
        while (i < columns.len) : (i += 1) {
            owned[i] = try columns[i].clone();
        }
        return .{ .allocator = allocator, .columns = owned, .height = height };
    }

    /// Take ownership of `columns`. The slice and every Series must come from `allocator`.
    pub fn fromOwned(allocator: Allocator, columns: []Series) Error!DataFrame {
        if (columns.len == 0) {
            return .{ .allocator = allocator, .columns = columns, .height = 0 };
        }
        const height = columns[0].len;
        for (columns) |col| {
            if (col.len != height) return error.LengthMismatch;
        }
        return .{ .allocator = allocator, .columns = columns, .height = height };
    }

    pub fn width(self: DataFrame) usize {
        return self.columns.len;
    }

    pub fn column(self: DataFrame, name: []const u8) Error!*const Series {
        for (self.columns) |*col| {
            if (std.mem.eql(u8, col.name, name)) return col;
        }
        return error.MissingColumn;
    }

    pub fn columnIndex(self: DataFrame, name: []const u8) Error!usize {
        for (self.columns, 0..) |col, i| {
            if (std.mem.eql(u8, col.name, name)) return i;
        }
        return error.MissingColumn;
    }

    pub fn clone(self: DataFrame) Error!DataFrame {
        return init(self.allocator, self.columns);
    }

    pub fn select(self: DataFrame, names: []const []const u8) Error!DataFrame {
        const cols = try self.allocator.alloc(Series, names.len);
        defer self.allocator.free(cols);
        for (names, 0..) |name, i| {
            cols[i] = (try self.column(name)).*;
        }
        return init(self.allocator, cols);
    }

    pub fn take(self: DataFrame, indices: []const usize) Error!DataFrame {
        const cols = try self.allocator.alloc(Series, self.columns.len);
        errdefer self.allocator.free(cols);
        var n: usize = 0;
        errdefer {
            var i: usize = 0;
            while (i < n) : (i += 1) cols[i].deinit();
        }
        while (n < self.columns.len) : (n += 1) {
            cols[n] = try self.columns[n].take(indices);
        }
        return fromOwned(self.allocator, cols);
    }

    pub fn head(self: DataFrame, n: usize) Error!DataFrame {
        return self.slice(0, n);
    }

    pub fn tail(self: DataFrame, n: usize) Error!DataFrame {
        const start = if (n >= self.height) 0 else self.height - n;
        return self.slice(start, self.height - start);
    }

    pub fn slice(self: DataFrame, offset: usize, length: usize) Error!DataFrame {
        const start = @min(offset, self.height);
        const end = @min(start + length, self.height);
        const idx = try self.allocator.alloc(usize, end - start);
        defer self.allocator.free(idx);
        for (idx, 0..) |*slot, i| slot.* = start + i;
        return self.take(idx);
    }

    pub fn rename(self: DataFrame, from: []const u8, to: []const u8) Error!DataFrame {
        if (!std.mem.eql(u8, from, to)) {
            for (self.columns) |col| {
                if (std.mem.eql(u8, col.name, to)) return error.DuplicateName;
            }
        }
        var out = try self.clone();
        errdefer out.deinit();
        const i = try out.columnIndex(from);
        try out.columns[i].rename(to);
        return out;
    }

    pub fn drop(self: DataFrame, name: []const u8) Error!DataFrame {
        _ = try self.columnIndex(name);
        var names = try self.allocator.alloc([]const u8, self.columns.len - 1);
        defer self.allocator.free(names);
        var n: usize = 0;
        for (self.columns) |col| {
            if (std.mem.eql(u8, col.name, name)) continue;
            names[n] = col.name;
            n += 1;
        }
        return self.select(names);
    }

    pub fn withRowIndex(self: DataFrame, name: []const u8) Error!DataFrame {
        const idx = try self.allocator.alloc(i64, self.height);
        defer self.allocator.free(idx);
        for (idx, 0..) |*slot, i| slot.* = @intCast(i);
        var index_col = try Series.fromI64(self.allocator, name, idx);
        defer index_col.deinit();
        const cols = try self.allocator.alloc(Series, self.columns.len + 1);
        defer self.allocator.free(cols);
        cols[0] = index_col;
        for (self.columns, 0..) |col, i| cols[i + 1] = col;
        return init(self.allocator, cols);
    }

    pub fn eql(self: DataFrame, other: DataFrame) bool {
        if (self.height != other.height or self.columns.len != other.columns.len) return false;
        for (self.columns, other.columns) |a, b| {
            if (!series_mod.seriesEqual(a, b)) return false;
        }
        return true;
    }
};

test "frame select and shape" {
    const gpa = std.testing.allocator;
    var a = try Series.fromI64(gpa, "a", &.{ 1, 2, 3 });
    defer a.deinit();
    var b = try Series.fromI64(gpa, "b", &.{ 4, 5, 6 });
    defer b.deinit();
    var df = try DataFrame.init(gpa, &.{ a, b });
    defer df.deinit();
    try std.testing.expectEqual(@as(usize, 3), df.height);
    try std.testing.expectEqual(@as(usize, 2), df.width());
    var one = try df.select(&.{"b"});
    defer one.deinit();
    try std.testing.expectEqual(@as(usize, 1), one.width());
    try std.testing.expectEqual(@as(i64, 5), try one.columns[0].i64At(1));
    try std.testing.expectError(error.MissingColumn, df.select(&.{"z"}));
}

test "unequal column lengths error" {
    const gpa = std.testing.allocator;
    var a = try Series.fromI64(gpa, "a", &.{ 1, 2 });
    defer a.deinit();
    var b = try Series.fromI64(gpa, "b", &.{1});
    defer b.deinit();
    try std.testing.expectError(error.LengthMismatch, DataFrame.init(gpa, &.{ a, b }));
}
