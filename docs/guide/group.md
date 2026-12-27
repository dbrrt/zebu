---
title: Group and aggregate
description: Reduce a column, or reduce it by key.
icon: layers
order: 60
---

`ops.aggSeries` reduces one series. `ops.groupBy` reduces by key.

```zig
var grouped = try zebu.ops.groupBy(df, &.{"city"}, &.{
    .{ .column = "sold", .how = .sum, .alias = "sold" },
});
defer grouped.deinit();
```

| `how` | Result |
| --- | --- |
| `sum`, `min`, `max` | Same dtype as the column |
| `mean` | `f64` |
| `count`, `len`, `n_unique` | `i64` |

`count` skips nulls. `len` counts every row. The sum of an all-null `i64` column is 0. The mean of an all-null column is null.

## Filter, sort, and unique

```zig
var sorted = try zebu.ops.sort(df, &.{.{ .name = "sold" }});
defer sorted.deinit();
var uniq = try zebu.ops.unique(df);
defer uniq.deinit();
```

`filter` takes a boolean mask. `dropNulls` drops a row that has a null in the named columns, or in any column when the list is null. `fillNullI64` replaces nulls in an `i64` series. `concat` stacks frames that share a schema. `hstack` places two frames of equal height side by side.
