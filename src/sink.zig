const std = @import("std");
const csv = @import("csv.zig");
const DataFrame = @import("frame.zig").DataFrame;
const Error = @import("series.zig").Error;
const Series = @import("series.zig").Series;

pub fn csvSink(allocator: std.mem.Allocator, text: []const u8, filter_col: ?[]const u8, equals: ?i64, writer: *std.Io.Writer) Error!void {
    var df = try csv.read(allocator, text, .{});
    defer df.deinit();
    if (filter_col) |name| {
        const col = (try df.column(name)).*;
        if (col.dtype != .i64) return error.TypeMismatch;
        var mask_vals = try allocator.alloc(bool, df.height);
        defer allocator.free(mask_vals);
        var i: usize = 0;
        while (i < df.height) : (i += 1) {
            mask_vals[i] = !col.isNull(i) and equals != null and col.data.i64[i] == equals.?;
        }
        var mask = try Series.fromBool(allocator, "m", mask_vals);
        defer mask.deinit();
        var kept = try @import("ops.zig").filter(df, mask);
        defer kept.deinit();
        csv.write(kept, writer) catch return error.Compute;
        return;
    }
    csv.write(df, writer) catch return error.Compute;
}
