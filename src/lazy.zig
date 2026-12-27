const std = @import("std");
const DataFrame = @import("frame.zig").DataFrame;
const Series = @import("series.zig").Series;
const Error = @import("series.zig").Error;
const ops = @import("ops.zig");
const expr = @import("expr.zig");
const csv = @import("csv.zig");
const Allocator = std.mem.Allocator;

pub const Plan = union(enum) {
    scan_frame: *const DataFrame,
    scan_csv: []const u8,
    select: struct { input: *Plan, names: []const []const u8 },
    filter_mask: struct { input: *Plan, mask: Series },
    filter_expr: struct { input: *Plan, predicate: expr.Expr },
    group: struct { input: *Plan, keys: []const []const u8, aggs: []const ops.GroupAgg },
    join: struct { left: *Plan, right: *Plan, key: []const u8, how: ops.JoinHow },
};

pub const LazyFrame = struct {
    allocator: Allocator,
    plan: *Plan,
    owned_plans: std.ArrayList(*Plan),
    owned_csv: ?[]u8 = null,

    pub fn deinit(self: *LazyFrame) void {
        for (self.owned_plans.items) |p| self.allocator.destroy(p);
        self.owned_plans.deinit(self.allocator);
        if (self.owned_csv) |b| self.allocator.free(b);
        self.* = undefined;
    }

    pub fn fromFrame(allocator: Allocator, df: *const DataFrame) Error!LazyFrame {
        const plan = try allocator.create(Plan);
        plan.* = .{ .scan_frame = df };
        var owned: std.ArrayList(*Plan) = .empty;
        try owned.append(allocator, plan);
        return .{ .allocator = allocator, .plan = plan, .owned_plans = owned };
    }

    pub fn scanCsv(allocator: Allocator, text: []const u8) Error!LazyFrame {
        const copy = try allocator.dupe(u8, text);
        errdefer allocator.free(copy);
        const plan = try allocator.create(Plan);
        plan.* = .{ .scan_csv = copy };
        var owned: std.ArrayList(*Plan) = .empty;
        try owned.append(allocator, plan);
        return .{ .allocator = allocator, .plan = plan, .owned_plans = owned, .owned_csv = copy };
    }

    pub fn select(self: *LazyFrame, names: []const []const u8) Error!void {
        const plan = try self.allocator.create(Plan);
        plan.* = .{ .select = .{ .input = self.plan, .names = names } };
        try self.owned_plans.append(self.allocator, plan);
        self.plan = plan;
    }

    pub fn filterExpr(self: *LazyFrame, predicate: expr.Expr) Error!void {
        const plan = try self.allocator.create(Plan);
        plan.* = .{ .filter_expr = .{ .input = self.plan, .predicate = predicate } };
        try self.owned_plans.append(self.allocator, plan);
        self.plan = plan;
    }

    pub fn groupBy(self: *LazyFrame, keys: []const []const u8, aggs: []const ops.GroupAgg) Error!void {
        const plan = try self.allocator.create(Plan);
        plan.* = .{ .group = .{ .input = self.plan, .keys = keys, .aggs = aggs } };
        try self.owned_plans.append(self.allocator, plan);
        self.plan = plan;
    }

    pub fn join(self: *LazyFrame, other: *LazyFrame, key: []const u8, how: ops.JoinHow) Error!void {
        const plan = try self.allocator.create(Plan);
        plan.* = .{ .join = .{ .left = self.plan, .right = other.plan, .key = key, .how = how } };
        try self.owned_plans.append(self.allocator, plan);
        self.plan = plan;
    }

    pub fn collect(self: LazyFrame) Error!DataFrame {
        return collectPlan(self.allocator, self.plan, true);
    }

    pub fn explain(self: LazyFrame, allocator: Allocator) Error![]u8 {
        var buf: std.ArrayList(u8) = .empty;
        errdefer buf.deinit(allocator);
        try explainPlan(self.plan, &buf, allocator, 0);
        return buf.toOwnedSlice(allocator);
    }

    pub fn explainOptimized(self: LazyFrame, allocator: Allocator) Error![]u8 {
        var buf: std.ArrayList(u8) = .empty;
        errdefer buf.deinit(allocator);
        try explainOptimizedPlan(self.plan, &buf, allocator);
        return buf.toOwnedSlice(allocator);
    }
};

fn explainOptimizedPlan(plan: *const Plan, buf: *std.ArrayList(u8), allocator: Allocator) Error!void {
    switch (plan.*) {
        .select => |s| {
            if (s.input.* == .scan_csv) {
                try buf.appendSlice(allocator, "SCAN csv columns");
                for (s.names) |n| {
                    try buf.append(allocator, ' ');
                    try buf.appendSlice(allocator, n);
                }
                try buf.append(allocator, '\n');
                return;
            }
        },
        .filter_expr => |f| {
            if (f.input.* == .scan_csv) {
                try buf.appendSlice(allocator, "SCAN csv filter\n");
                return;
            }
            if (f.input.* == .select and f.input.select.input.* == .scan_csv) {
                try buf.appendSlice(allocator, "SCAN csv columns");
                for (f.input.select.names) |n| {
                    try buf.append(allocator, ' ');
                    try buf.appendSlice(allocator, n);
                }
                try buf.appendSlice(allocator, " filter\n");
                return;
            }
        },
        else => {},
    }
    try explainPlan(plan, buf, allocator, 0);
}

fn collectPlan(allocator: Allocator, plan: *const Plan, optimize: bool) Error!DataFrame {
    switch (plan.*) {
        .scan_frame => |df| return df.clone(),
        .scan_csv => |text| return csv.read(allocator, text, .{}),
        .select => |s| {
            if (optimize) {
                if (s.input.* == .scan_csv) {
                    return csv.read(allocator, s.input.scan_csv, .{ .columns = s.names });
                }
            }
            var df = try collectPlan(allocator, s.input, optimize);
            defer df.deinit();
            return df.select(s.names);
        },
        .filter_mask => |f| {
            var df = try collectPlan(allocator, f.input, optimize);
            defer df.deinit();
            return ops.filter(df, f.mask);
        },
        .filter_expr => |f| {
            if (optimize and f.input.* == .scan_csv) {
                var df = try csv.read(allocator, f.input.scan_csv, .{});
                defer df.deinit();
                if (f.predicate == .gt and f.predicate.gt[0].* == .col and f.predicate.gt[1].* == .lit_i64) {
                    return ops.filterGtI64(df, f.predicate.gt[0].col, f.predicate.gt[1].lit_i64);
                }
                var mask = try expr.eval(df, f.predicate);
                defer mask.deinit();
                return ops.filter(df, mask);
            }
            var df = try collectPlan(allocator, f.input, optimize);
            defer df.deinit();
            var mask = try expr.eval(df, f.predicate);
            defer mask.deinit();
            return ops.filter(df, mask);
        },
        .group => |g| {
            var df = try collectPlan(allocator, g.input, optimize);
            defer df.deinit();
            return ops.groupBy(df, g.keys, g.aggs);
        },
        .join => |j| {
            var left = try collectPlan(allocator, j.left, optimize);
            defer left.deinit();
            var right = try collectPlan(allocator, j.right, optimize);
            defer right.deinit();
            return ops.join(left, right, j.key, j.how);
        },
    }
}

fn explainPlan(plan: *const Plan, buf: *std.ArrayList(u8), allocator: Allocator, depth: usize) Error!void {
    var i: usize = 0;
    while (i < depth) : (i += 1) try buf.appendSlice(allocator, "  ");
    switch (plan.*) {
        .scan_frame => try buf.appendSlice(allocator, "SCAN frame\n"),
        .scan_csv => try buf.appendSlice(allocator, "SCAN csv\n"),
        .select => |s| {
            try buf.appendSlice(allocator, "SELECT");
            for (s.names) |n| {
                try buf.append(allocator, ' ');
                try buf.appendSlice(allocator, n);
            }
            try buf.append(allocator, '\n');
            try explainPlan(s.input, buf, allocator, depth + 1);
        },
        .filter_mask => |f| {
            try buf.appendSlice(allocator, "FILTER\n");
            try explainPlan(f.input, buf, allocator, depth + 1);
        },
        .filter_expr => |f| {
            try buf.appendSlice(allocator, "FILTER\n");
            try explainPlan(f.input, buf, allocator, depth + 1);
        },
        .group => |g| {
            try buf.appendSlice(allocator, "GROUP\n");
            try explainPlan(g.input, buf, allocator, depth + 1);
        },
        .join => |j| {
            try buf.appendSlice(allocator, "JOIN\n");
            try explainPlan(j.left, buf, allocator, depth + 1);
            try explainPlan(j.right, buf, allocator, depth + 1);
        },
    }
}

pub fn morselFilter(df: DataFrame, mask: Series, morsel: usize) Error!DataFrame {
    if (mask.len != df.height) return error.LengthMismatch;
    var parts: std.ArrayList(DataFrame) = .empty;
    defer {
        for (parts.items) |*p| p.deinit();
        parts.deinit(df.allocator);
    }
    var start: usize = 0;
    while (start < df.height) {
        const end = @min(start + morsel, df.height);
        const idx = try df.allocator.alloc(usize, end - start);
        defer df.allocator.free(idx);
        for (idx, 0..) |*slot, i| slot.* = start + i;
        var chunk = try df.take(idx);
        defer chunk.deinit();
        var mask_chunk = try mask.take(idx);
        defer mask_chunk.deinit();
        try parts.append(df.allocator, try ops.filter(chunk, mask_chunk));
        start = end;
    }
    return ops.concat(df.allocator, parts.items);
}
