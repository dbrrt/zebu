//! zebu is a DataFrame library in Zig, with no dependency but the standard library.
const std = @import("std");

pub const DType = @import("dtype.zig").DType;
pub const Series = @import("series.zig").Series;
pub const DataFrame = @import("frame.zig").DataFrame;
pub const csv = @import("csv.zig");
pub const ops = @import("ops.zig");
pub const expr = @import("expr.zig");
pub const cast = @import("cast.zig");
pub const lazy = @import("lazy.zig");
pub const strings = @import("strings.zig");
pub const parquet = @import("parquet.zig");
pub const ipc = @import("ipc.zig");
pub const ndjson = @import("ndjson.zig");
pub const more = @import("more.zig");
pub const sink = @import("sink.zig");
pub const codec = @import("codec.zig");
pub const Expr = expr.Expr;
pub const LazyFrame = lazy.LazyFrame;

test {
    _ = @import("series.zig");
    _ = @import("frame.zig");
    _ = @import("csv.zig");
    _ = @import("expr.zig");
    _ = @import("ops.zig");
    _ = @import("cast.zig");
    _ = @import("lazy.zig");
    _ = @import("waves_test.zig");
    _ = @import("strings.zig");
    _ = @import("codec.zig");
    _ = @import("parquet.zig");
    _ = @import("ipc.zig");
    _ = @import("ndjson.zig");
    _ = @import("more.zig");
    _ = @import("sink.zig");
    _ = @import("hash.zig");
    _ = @import("kernel.zig");
    _ = std;
}
