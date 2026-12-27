const std = @import("std");
const zebu = @import("root.zig");

const Query = enum { read, filter, group, join, sort };

pub fn main(init: std.process.Init) !void {
    var args = try std.process.Args.Iterator.initAllocator(init.minimal.args, init.gpa);
    defer args.deinit();
    _ = args.next();
    const name = args.next() orelse {
        std.debug.print("usage: zebu-bench read|filter|group|join|sort\n", .{});
        return error.MissingQuery;
    };
    const query = std.meta.stringToEnum(Query, name) orelse {
        std.debug.print("unknown query {s}\n", .{name});
        return error.UnknownQuery;
    };

    const sales_text = try std.Io.Dir.cwd().readFileAlloc(init.io, "bench/sales.csv", init.gpa, .limited(64 * 1024 * 1024));
    defer init.gpa.free(sales_text);
    const regions_text = try std.Io.Dir.cwd().readFileAlloc(init.io, "bench/regions.csv", init.gpa, .limited(1024 * 1024));
    defer init.gpa.free(regions_text);

    var sales: zebu.DataFrame = undefined;
    var regions: zebu.DataFrame = undefined;
    var have_sales = false;
    var have_regions = false;
    defer if (have_sales) sales.deinit();
    defer if (have_regions) regions.deinit();

    if (query != .read) {
        sales = try zebu.csv.read(init.gpa, sales_text, .{});
        have_sales = true;
    }
    if (query == .join) {
        regions = try zebu.csv.read(init.gpa, regions_text, .{});
        have_regions = true;
    }

    const started = std.Io.Clock.awake.now(init.io);
    var result = try runQuery(init.gpa, query, sales_text, sales, regions);
    defer result.deinit();
    const elapsed = started.durationTo(std.Io.Clock.awake.now(init.io));
    const ms = @as(f64, @floatFromInt(elapsed.nanoseconds)) / 1_000_000.0;

    var out_buf: [4096]u8 = undefined;
    var stdout_file = std.Io.File.stdout().writerStreaming(init.io, &out_buf);
    try zebu.csv.write(result, &stdout_file.interface);
    try stdout_file.interface.flush();

    var err_buf: [128]u8 = undefined;
    var stderr_file = std.Io.File.stderr().writerStreaming(init.io, &err_buf);
    try stderr_file.interface.print("{d:.6}\n", .{ms});
    try stderr_file.interface.flush();
}

fn runQuery(
    allocator: std.mem.Allocator,
    query: Query,
    sales_text: []const u8,
    sales: zebu.DataFrame,
    regions: zebu.DataFrame,
) !zebu.DataFrame {
    return switch (query) {
        .read => zebu.csv.read(allocator, sales_text, .{}),
        .filter => filterSold(sales),
        .group => zebu.ops.groupBy(sales, &.{"city"}, &.{
            .{ .column = "sold", .how = .sum, .alias = "sold" },
        }),
        .join => zebu.ops.join(sales, regions, "city", .inner),
        .sort => zebu.ops.sort(sales, &.{.{ .name = "sold" }}),
    };
}

fn filterSold(df: zebu.DataFrame) !zebu.DataFrame {
    const col = zebu.Expr{ .col = "sold" };
    const lit = zebu.Expr{ .lit_i64 = 8 };
    const gt = zebu.Expr{ .gt = .{ &col, &lit } };
    var mask = try zebu.expr.eval(df, gt);
    defer mask.deinit();
    return zebu.ops.filter(df, mask);
}
