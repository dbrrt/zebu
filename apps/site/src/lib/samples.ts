export const fetchCommand = "zig fetch --save git+https://github.com/dbrrt/zebu.git";

export const heroSample = `const std = @import("std");
const zebu = @import("zebu");

pub fn main() !void {
    var debug = std.heap.DebugAllocator(.{}){};
    defer _ = debug.deinit();
    const allocator = debug.allocator();

    var df = try zebu.csv.read(allocator,
        \\\\city,sold
        \\\\Bern,3
        \\\\Basel,1
        \\\\Bern,2
        \\\\
    , .{});
    defer df.deinit();

    var grouped = try zebu.ops.groupBy(df, &.{"city"}, &.{
        .{ .column = "sold", .how = .sum, .alias = "sold" },
    });
    defer grouped.deinit();

    var right = try zebu.csv.read(allocator,
        \\\\city,region
        \\\\Bern,BE
        \\\\Basel,BS
        \\\\
    , .{});
    defer right.deinit();
    var joined = try zebu.ops.join(grouped, right, "city", .inner);
    defer joined.deinit();

    var out: std.Io.Writer.Allocating = .init(allocator);
    defer out.deinit();
    try zebu.csv.write(joined, &out.writer);
}`;

export const heroResult = `city,sold,region
Bern,5,BE
Basel,1,BS
`;
