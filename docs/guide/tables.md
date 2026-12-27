---
title: Tables
description: Columns, nulls, select, and slice.
icon: table
order: 30
---

A `DataFrame` holds named `Series` of equal length. A missing value is a null on that cell.

## Build a table

```zig
var city = try zebu.Series.fromUtf8(allocator, "city", &.{ "Bern", "Basel" });
defer city.deinit();
var sold = try zebu.Series.fromI64Nulls(allocator, "sold", &.{ 3, null });
defer sold.deinit();
var df = try zebu.DataFrame.init(allocator, &.{ city, sold });
defer df.deinit();
```

`fromI64`, `fromF64`, `fromBool`, and `fromUtf8` take values with no nulls. The `Nulls` forms take optionals.

## Select and slice

```zig
var cities = try df.select(&.{"city"});
defer cities.deinit();
var first = try df.head(1);
defer first.deinit();
```

`tail`, `slice`, `rename`, `drop`, and `withRowIndex` return a new frame. The caller frees it with `deinit`.

## Nulls

`isNull` reports one cell. `nullCount` counts them. Sort puts nulls first in both directions. Filter keeps a row only when the mask is true and not null.
