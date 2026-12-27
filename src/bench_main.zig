const std = @import("std");
const zebu = @import("root.zig");

const Query = enum {
    read,
    filter,
    group,
    join,
    sort,
    unique,
    nunique,
    join_left,
    join_full,
    join_semi,
    join_anti,
    contains,
    lowercase,
    window,
    rolling,
    date_filter,
    parquet,
    ipc,
    scan_project,
    scan_filter,
    filter_threads,
};

pub fn main(init: std.process.Init) !void {
    var args = try std.process.Args.Iterator.initAllocator(init.minimal.args, init.gpa);
    defer args.deinit();
    _ = args.next();
    const name = args.next() orelse {
        std.debug.print("usage: zebu-bench <query> [threads]\n", .{});
        return error.MissingQuery;
    };
    const query = std.meta.stringToEnum(Query, name) orelse {
        std.debug.print("unknown query {s}\n", .{name});
        return error.UnknownQuery;
    };
    const threads: usize = if (args.next()) |t| std.fmt.parseInt(usize, t, 10) catch 1 else 1;

    const sales_text = try std.Io.Dir.cwd().readFileAlloc(init.io, "bench/sales.csv", init.gpa, .limited(64 * 1024 * 1024));
    defer init.gpa.free(sales_text);
    const regions_text = try std.Io.Dir.cwd().readFileAlloc(init.io, "bench/regions.csv", init.gpa, .limited(1024 * 1024));
    defer init.gpa.free(regions_text);
    const dates_text = try std.Io.Dir.cwd().readFileAlloc(init.io, "bench/dates.csv", init.gpa, .limited(16 * 1024 * 1024));
    defer init.gpa.free(dates_text);
    const parquet_bytes = try std.Io.Dir.cwd().readFileAlloc(init.io, "bench/sales.parquet", init.gpa, .limited(64 * 1024 * 1024));
    defer init.gpa.free(parquet_bytes);
    const ipc_bytes = try std.Io.Dir.cwd().readFileAlloc(init.io, "bench/sales.arrow", init.gpa, .limited(64 * 1024 * 1024));
    defer init.gpa.free(ipc_bytes);

    var sales: zebu.DataFrame = undefined;
    var regions: zebu.DataFrame = undefined;
    var dates: zebu.DataFrame = undefined;
    var have_sales = false;
    var have_regions = false;
    var have_dates = false;
    defer if (have_sales) sales.deinit();
    defer if (have_regions) regions.deinit();
    defer if (have_dates) dates.deinit();

    const load_table = switch (query) {
        .read, .parquet, .ipc, .scan_project, .scan_filter, .date_filter => false,
        else => true,
    };
    if (load_table) {
        sales = try zebu.csv.read(init.gpa, sales_text, .{});
        have_sales = true;
    }
    if (query == .join or query == .join_left or query == .join_full or query == .join_semi or query == .join_anti) {
        regions = try zebu.csv.read(init.gpa, regions_text, .{});
        have_regions = true;
    }
    if (query == .date_filter) {
        dates = try zebu.csv.read(init.gpa, dates_text, .{});
        have_dates = true;
    }

    const started = std.Io.Clock.awake.now(init.io);
    var result = try runQuery(init.gpa, query, sales_text, parquet_bytes, ipc_bytes, sales, regions, dates, threads);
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
    parquet_bytes: []const u8,
    ipc_bytes: []const u8,
    sales: zebu.DataFrame,
    regions: zebu.DataFrame,
    dates: zebu.DataFrame,
    threads: usize,
) !zebu.DataFrame {
    return switch (query) {
        .read => if (threads > 1) zebu.more.threadReadCsv(allocator, sales_text, threads) else zebu.csv.read(allocator, sales_text, .{}),
        .filter => if (threads > 1) filterThreads(sales, threads) else zebu.ops.filterGtI64(sales, "sold", 8),
        .group => if (threads > 1) zebu.more.threadGroupSum(sales, threads) else zebu.ops.groupBy(sales, &.{"city"}, &.{
            .{ .column = "sold", .how = .sum, .alias = "sold" },
        }),
        .join => if (threads > 1) zebu.more.threadJoin(sales, regions, threads) else zebu.ops.join(sales, regions, "city", .inner),
        .sort => if (threads > 1) zebu.more.threadSort(sales, threads) else zebu.ops.sort(sales, &.{.{ .name = "sold" }}),
        .unique => zebu.ops.unique(sales),
        .nunique => nuniqueFrame(allocator, sales),
        .join_left => zebu.ops.join(sales, regions, "city", .left),
        .join_full => zebu.ops.join(sales, regions, "city", .full),
        .join_semi => zebu.ops.join(sales, regions, "city", .semi),
        .join_anti => zebu.ops.join(sales, regions, "city", .anti),
        .contains => containsFrame(sales),
        .lowercase => lowercaseFrame(sales),
        .window => windowFrame(sales),
        .rolling => rollingFrame(sales),
        .date_filter => dateFilter(dates),
        .parquet => zebu.parquet.read(allocator, parquet_bytes, null),
        .ipc => zebu.ipc.read(allocator, ipc_bytes),
        .scan_project => scanProject(allocator, sales_text),
        .scan_filter => scanFilter(allocator, sales_text),
        .filter_threads => filterThreads(sales, threads),
    };
}

fn nuniqueFrame(allocator: std.mem.Allocator, sales: zebu.DataFrame) !zebu.DataFrame {
    var counted = try zebu.ops.aggSeries((try sales.column("city")).*, .n_unique);
    errdefer counted.deinit();
    try counted.rename("city");
    const cols = try allocator.alloc(zebu.Series, 1);
    cols[0] = counted;
    return zebu.DataFrame.fromOwned(allocator, cols);
}

fn containsFrame(sales: zebu.DataFrame) !zebu.DataFrame {
    var mask = try zebu.strings.contains((try sales.column("city")).*, "c00");
    defer mask.deinit();
    return zebu.ops.filter(sales, mask);
}

fn lowercaseFrame(sales: zebu.DataFrame) !zebu.DataFrame {
    var lower = try zebu.strings.toLowercase((try sales.column("city")).*);
    errdefer lower.deinit();
    try lower.rename("city");
    const cols = try sales.allocator.alloc(zebu.Series, 2);
    cols[0] = lower;
    cols[1] = try (try sales.column("sold")).clone();
    return zebu.DataFrame.fromOwned(sales.allocator, cols);
}

fn windowFrame(sales: zebu.DataFrame) !zebu.DataFrame {
    var w = try zebu.more.windowSum(sales, "sold", "city");
    errdefer w.deinit();
    try w.rename("sold");
    const cols = try sales.allocator.alloc(zebu.Series, 2);
    cols[0] = try (try sales.column("city")).clone();
    cols[1] = w;
    return zebu.DataFrame.fromOwned(sales.allocator, cols);
}

fn rollingFrame(sales: zebu.DataFrame) !zebu.DataFrame {
    var r = try zebu.more.rollingMean((try sales.column("sold")).*, 2);
    errdefer r.deinit();
    try r.rename("sold");
    const cols = try sales.allocator.alloc(zebu.Series, 1);
    cols[0] = r;
    return zebu.DataFrame.fromOwned(sales.allocator, cols);
}

fn dateFilter(dates: zebu.DataFrame) !zebu.DataFrame {
    const col = (try dates.column("day")).*;
    var n: usize = 0;
    var i: usize = 0;
    while (i < dates.height) : (i += 1) {
        if (!col.isNull(i) and col.data.date[i] > 0) n += 1;
    }
    const idx = try dates.allocator.alloc(usize, n);
    defer dates.allocator.free(idx);
    i = 0;
    var at: usize = 0;
    while (i < dates.height) : (i += 1) {
        if (!col.isNull(i) and col.data.date[i] > 0) {
            idx[at] = i;
            at += 1;
        }
    }
    return dates.take(idx);
}

fn scanProject(allocator: std.mem.Allocator, text: []const u8) !zebu.DataFrame {
    var lf = try zebu.LazyFrame.scanCsv(allocator, text);
    defer lf.deinit();
    try lf.select(&.{"sold"});
    return lf.collect();
}

fn scanFilter(allocator: std.mem.Allocator, text: []const u8) !zebu.DataFrame {
    var lf = try zebu.LazyFrame.scanCsv(allocator, text);
    defer lf.deinit();
    const col = zebu.Expr{ .col = "sold" };
    const lit = zebu.Expr{ .lit_i64 = 8 };
    const gt = zebu.Expr{ .gt = .{ &col, &lit } };
    try lf.filterExpr(gt);
    return lf.collect();
}

fn filterThreads(sales: zebu.DataFrame, threads: usize) !zebu.DataFrame {
    if (threads <= 1) return zebu.ops.filterGtI64(sales, "sold", 8);
    const col = zebu.Expr{ .col = "sold" };
    const lit = zebu.Expr{ .lit_i64 = 8 };
    const gt = zebu.Expr{ .gt = .{ &col, &lit } };
    var mask = try zebu.expr.eval(sales, gt);
    defer mask.deinit();
    return zebu.more.threadFilter(sales, mask, threads);
}
