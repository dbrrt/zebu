---
title: zebu
sidebarTitle: Overview
description: A DataFrame library in pure Zig.
icon: table
order: 0
---

```zig main.zig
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

The program writes:

```csv out.csv
city,sold,region
Bern,5,BE
Basel,1,BS
```

## Start here

<Columns cols={2}>
  <Card title="Install" icon="download" href="/guide/install">
    Zig 0.16.0, a fetch, and a build.zig import.
  </Card>
  <Card title="Tables" icon="table" href="/guide/tables">
    Columns, nulls, select, and slice.
  </Card>
  <Card title="Group and join" icon="git-merge" href="/guide/group">
    Aggregate by key, then join another table.
  </Card>
  <Card title="Lazy plans" icon="git-branch" href="/guide/lazy">
    Scan CSV, select, and collect.
  </Card>
</Columns>

The [reference](/reference/types) lists the public types and errors.
