---
title: Lazy plans
description: Scan CSV, select, and collect.
icon: git-branch
order: 80
---

A `LazyFrame` records a plan. `collect` runs it.

```zig
var lf = try zebu.LazyFrame.scanCsv(allocator, text);
defer lf.deinit();
try lf.select(&.{"city"});
var out = try lf.collect();
defer out.deinit();
```

`fromFrame` starts from a table already in memory. A plan can `select`, `filterExpr`, `groupBy`, and `join`.

## Explain

```zig
const text = try lf.explainOptimized(allocator);
defer allocator.free(text);
```

After `scanCsv` and `select(&.{"city"})`, the optimized plan is `SCAN csv columns city`. The scan then reads only that column.

`explain` prints the plan before that rewrite.
