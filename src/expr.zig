const std = @import("std");
const bitmap = @import("bitmap.zig");
const series_mod = @import("series.zig");
const Series = series_mod.Series;
const DataFrame = @import("frame.zig").DataFrame;
const Error = series_mod.Error;
const Allocator = std.mem.Allocator;

pub const Expr = union(enum) {
    col: []const u8,
    lit_i64: i64,
    lit_f64: f64,
    lit_bool: bool,
    lit_utf8: []const u8,
    add: [2]*const Expr,
    sub: [2]*const Expr,
    mul: [2]*const Expr,
    div: [2]*const Expr,
    eq: [2]*const Expr,
    ne: [2]*const Expr,
    lt: [2]*const Expr,
    le: [2]*const Expr,
    gt: [2]*const Expr,
    ge: [2]*const Expr,
    @"and": [2]*const Expr,
    @"or": [2]*const Expr,
    not: *const Expr,
    alias: struct { expr: *const Expr, name: []const u8 },
};

pub fn eval(df: DataFrame, expr: Expr) Error!Series {
    return evalNamed(df, expr, null);
}

fn evalNamed(df: DataFrame, expr: Expr, name: ?[]const u8) Error!Series {
    switch (expr) {
        .col => |col_name| {
            var s = try (try df.column(col_name)).clone();
            if (name) |n| try s.rename(n);
            return s;
        },
        .alias => |a| return evalNamed(df, a.expr.*, a.name),
        .lit_i64 => |v| return fillI64(df, name orelse "lit", v),
        .lit_f64 => |v| return fillF64(df, name orelse "lit", v),
        .lit_bool => |v| return fillBool(df, name orelse "lit", v),
        .lit_utf8 => |v| return fillUtf8(df, name orelse "lit", v),
        .not => |inner| {
            var s = try evalNamed(df, inner.*, name);
            errdefer s.deinit();
            if (s.dtype != .boolean) return error.TypeMismatch;
            var i: usize = 0;
            while (i < s.len) : (i += 1) {
                if (!s.isNull(i)) s.data.boolean[i] = !s.data.boolean[i];
            }
            return s;
        },
        .add, .sub, .mul, .div => return arith(df, expr, name),
        .eq, .ne, .lt, .le, .gt, .ge => return compare(df, expr, name),
        .@"and", .@"or" => return logic(df, expr, name),
    }
}

fn fillI64(df: DataFrame, name: []const u8, v: i64) Error!Series {
    const values = try df.allocator.alloc(i64, df.height);
    defer df.allocator.free(values);
    @memset(values, v);
    return Series.fromI64(df.allocator, name, values);
}

fn fillF64(df: DataFrame, name: []const u8, v: f64) Error!Series {
    const values = try df.allocator.alloc(f64, df.height);
    defer df.allocator.free(values);
    @memset(values, v);
    return Series.fromF64(df.allocator, name, values);
}

fn fillBool(df: DataFrame, name: []const u8, v: bool) Error!Series {
    const values = try df.allocator.alloc(bool, df.height);
    defer df.allocator.free(values);
    @memset(values, v);
    return Series.fromBool(df.allocator, name, values);
}

fn fillUtf8(df: DataFrame, name: []const u8, v: []const u8) Error!Series {
    const values = try df.allocator.alloc([]const u8, df.height);
    defer df.allocator.free(values);
    @memset(values, v);
    return Series.fromUtf8(df.allocator, name, values);
}

fn arith(df: DataFrame, expr: Expr, name: ?[]const u8) Error!Series {
    const pair = switch (expr) {
        .add, .sub, .mul, .div => |p| p,
        else => unreachable,
    };
    var left = try evalNamed(df, pair[0].*, null);
    defer left.deinit();
    var right = try evalNamed(df, pair[1].*, null);
    defer right.deinit();
    const out_name = name orelse left.name;
    const as_float = expr == .div or left.dtype == .f64 or right.dtype == .f64;
    if (as_float) {
        var out = try series_mod.emptyLike(df.allocator, out_name, .f64, df.height);
        errdefer out.deinit();
        var i: usize = 0;
        while (i < df.height) : (i += 1) {
            if (left.isNull(i) or right.isNull(i)) {
                bitmap.setValid(out.valid.?, i, false);
                continue;
            }
            const lv = try asF64(left, i);
            const rv = try asF64(right, i);
            out.data.f64[i] = switch (expr) {
                .add => lv + rv,
                .sub => lv - rv,
                .mul => lv * rv,
                .div => lv / rv,
                else => unreachable,
            };
        }
        return out;
    }
    if (left.dtype != .i64 or right.dtype != .i64) return error.TypeMismatch;
    var out = try series_mod.emptyLike(df.allocator, out_name, .i64, df.height);
    errdefer out.deinit();
    var i: usize = 0;
    while (i < df.height) : (i += 1) {
        if (left.isNull(i) or right.isNull(i)) {
            bitmap.setValid(out.valid.?, i, false);
            continue;
        }
        const lv = left.data.i64[i];
        const rv = right.data.i64[i];
        out.data.i64[i] = switch (expr) {
            .add => std.math.add(i64, lv, rv) catch return error.Overflow,
            .sub => std.math.sub(i64, lv, rv) catch return error.Overflow,
            .mul => std.math.mul(i64, lv, rv) catch return error.Overflow,
            else => unreachable,
        };
    }
    return out;
}

fn asF64(s: Series, i: usize) Error!f64 {
    return switch (s.dtype) {
        .i64 => @floatFromInt(s.data.i64[i]),
        .f64 => s.data.f64[i],
        else => error.TypeMismatch,
    };
}

fn compare(df: DataFrame, expr: Expr, name: ?[]const u8) Error!Series {
    const pair = switch (expr) {
        .eq, .ne, .lt, .le, .gt, .ge => |p| p,
        else => unreachable,
    };
    var left = try evalNamed(df, pair[0].*, null);
    defer left.deinit();
    var right = try evalNamed(df, pair[1].*, null);
    defer right.deinit();
    var out = try series_mod.emptyLike(df.allocator, name orelse "cmp", .boolean, df.height);
    errdefer out.deinit();
    var i: usize = 0;
    while (i < df.height) : (i += 1) {
        if (left.isNull(i) or right.isNull(i)) {
            bitmap.setValid(out.valid.?, i, false);
            continue;
        }
        const ord = try compareValues(left, right, i);
        out.data.boolean[i] = switch (expr) {
            .eq => ord == .eq,
            .ne => ord != .eq,
            .lt => ord == .lt,
            .le => ord != .gt,
            .gt => ord == .gt,
            .ge => ord != .lt,
            else => unreachable,
        };
    }
    return out;
}

fn compareValues(left: Series, right: Series, i: usize) Error!std.math.Order {
    if (left.dtype == .utf8 and right.dtype == .utf8) {
        return std.mem.order(u8, left.data.utf8.get(i), right.data.utf8.get(i));
    }
    if (left.dtype == .boolean and right.dtype == .boolean) {
        return std.math.order(@intFromBool(left.data.boolean[i]), @intFromBool(right.data.boolean[i]));
    }
    const lv = try asF64(left, i);
    const rv = try asF64(right, i);
    return std.math.order(lv, rv);
}

fn logic(df: DataFrame, expr: Expr, name: ?[]const u8) Error!Series {
    const pair = switch (expr) {
        .@"and", .@"or" => |p| p,
        else => unreachable,
    };
    var left = try evalNamed(df, pair[0].*, null);
    defer left.deinit();
    var right = try evalNamed(df, pair[1].*, null);
    defer right.deinit();
    if (left.dtype != .boolean or right.dtype != .boolean) return error.TypeMismatch;
    var out = try series_mod.emptyLike(df.allocator, name orelse "logic", .boolean, df.height);
    errdefer out.deinit();
    var i: usize = 0;
    while (i < df.height) : (i += 1) {
        if (left.isNull(i) or right.isNull(i)) {
            bitmap.setValid(out.valid.?, i, false);
            continue;
        }
        out.data.boolean[i] = if (expr == .@"and") left.data.boolean[i] and right.data.boolean[i] else left.data.boolean[i] or right.data.boolean[i];
    }
    return out;
}

pub fn withColumns(df: DataFrame, exprs: []const Expr) Error!DataFrame {
    var cols: std.ArrayList(Series) = .empty;
    defer {
        for (cols.items) |*c| c.deinit();
        cols.deinit(df.allocator);
    }
    for (df.columns) |col| try cols.append(df.allocator, try col.clone());
    for (exprs) |expr| {
        var s = try eval(df, expr);
        errdefer s.deinit();
        var replaced = false;
        for (cols.items) |*col| {
            if (std.mem.eql(u8, col.name, s.name)) {
                col.deinit();
                col.* = s;
                replaced = true;
                break;
            }
        }
        if (!replaced) try cols.append(df.allocator, s);
    }
    return DataFrame.init(df.allocator, cols.items);
}

pub fn selectExprs(df: DataFrame, exprs: []const Expr) Error!DataFrame {
    const cols = try df.allocator.alloc(Series, exprs.len);
    var n: usize = 0;
    errdefer {
        var i: usize = 0;
        while (i < n) : (i += 1) cols[i].deinit();
        df.allocator.free(cols);
    }
    while (n < exprs.len) : (n += 1) cols[n] = try eval(df, exprs[n]);
    defer {
        for (cols) |*c| c.deinit();
        df.allocator.free(cols);
    }
    return DataFrame.init(df.allocator, cols);
}

test "add literal" {
    const gpa = std.testing.allocator;
    var s = try Series.fromI64(gpa, "a", &.{ 1, 2, 3 });
    defer s.deinit();
    var df = try DataFrame.init(gpa, &.{s});
    defer df.deinit();
    const lit = Expr{ .lit_i64 = 1 };
    const col = Expr{ .col = "a" };
    const add = Expr{ .add = .{ &col, &lit } };
    var out = try eval(df, add);
    defer out.deinit();
    try std.testing.expectEqual(@as(i64, 2), try out.i64At(0));
    try std.testing.expectEqual(@as(i64, 4), try out.i64At(2));
}
