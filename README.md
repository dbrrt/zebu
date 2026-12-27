<h1 align="center">
  <img src="apps/site/public/logo.png" alt="zebu" width="480">
</h1>

<p align="center">
<b>A DataFrame library in pure Zig.</b>
</p>

```zig
const std = @import("std");
const zebu = @import("zebu");

pub fn main() !void {
    var debug = std.heap.DebugAllocator(.{}){};
    defer _ = debug.deinit();
    const allocator = debug.allocator();

    var df = try zebu.csv.read(allocator,
        \\city,sold
        \\Bern,3
        \\Basel,1
        \\Bern,2
        \\
    , .{});
    defer df.deinit();

    var grouped = try zebu.ops.groupBy(df, &.{"city"}, &.{
        .{ .column = "sold", .how = .sum, .alias = "sold" },
    });
    defer grouped.deinit();

    var right = try zebu.csv.read(allocator,
        \\city,region
        \\Bern,BE
        \\Basel,BS
        \\
    , .{});
    defer right.deinit();
    var joined = try zebu.ops.join(grouped, right, "city", .inner);
    defer joined.deinit();

    var out: std.Io.Writer.Allocating = .init(allocator);
    defer out.deinit();
    try zebu.csv.write(joined, &out.writer);
}
```

## Install

You need Zig 0.16.0.

```sh
zig fetch --save git+https://github.com/dbrrt/zebu.git
```

```zig
const zebu_dep = b.dependency("zebu", .{
    .target = target,
    .optimize = optimize,
});
exe.root_module.addImport("zebu", zebu_dep.module("zebu"));
```

A checkout can use `.zebu = .{ .path = "../zebu" }` instead of a fetch.

## Build

```sh
zig build test
```

## Benchmarks

Median milliseconds for 200,000 rows, one thread. Lower is faster. One run on one Mac is a sample, not a ranking.

| Library | Read | Filter | Group | Join | Sort |
| --- | --- | --- | --- | --- | --- |
| Polars 2.2.0 | 3.09 | 0.38 | 2.13 | 2.73 | 1.67 |
| zebu | 2.34 | 0.34 | 0.85 | 2.62 | 1.31 |

```sh
uv run --with polars==2.2.0 --with pyarrow python bench/run.py
```

## Docs

- [Guide](https://dbrrt.github.io/zebu/docs/)
- [Benchmarks](https://dbrrt.github.io/zebu/docs/guide/benchmarks/)
- [Waves](docs/waves.md)
- [Limits](docs/limits.md)
