const std = @import("std");
const zebu = @import("root.zig");

pub fn main(init: std.process.Init) !void {
    const text = try std.Io.Dir.cwd().readFileAlloc(init.io, "bench/data.csv", init.gpa, .limited(16 * 1024 * 1024));
    defer init.gpa.free(text);
    var df = try zebu.csv.read(init.gpa, text, .{});
    defer df.deinit();
    var grouped = try zebu.ops.groupBy(df, &.{"city"}, &.{
        .{ .column = "sold", .how = .sum, .alias = "sold" },
    });
    defer grouped.deinit();
    var sorted = try zebu.ops.sort(grouped, &.{.{ .name = "city" }});
    defer sorted.deinit();
    var out_buf: [4096]u8 = undefined;
    var stdout_file = std.Io.File.stdout().writerStreaming(init.io, &out_buf);
    try zebu.csv.write(sorted, &stdout_file.interface);
    try stdout_file.interface.flush();
}
