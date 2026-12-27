---
title: Expressions
description: Compute a column from other columns.
icon: sigma
order: 50
---

An `Expr` names a column, a literal, or an operation on two expressions.

```zig
const col = zebu.Expr{ .col = "sold" };
const lit = zebu.Expr{ .lit_i64 = 1 };
const add = zebu.Expr{ .add = .{ &col, &lit } };
const aliased = zebu.Expr{ .alias = .{ .expr = &add, .name = "next" } };
var out = try zebu.expr.withColumns(df, &.{aliased});
defer out.deinit();
```

`withColumns` adds or replaces columns. `selectExprs` keeps only the expressions you pass.

Comparisons are `eq`, `ne`, `lt`, `le`, `gt`, and `ge`. Boolean work is `and`, `or`, and `not`.

`i64` divided by `i64` yields `f64`. Adding, subtracting, or multiplying `i64` values that overflow returns `error.Overflow`.

## Strings, dates, and casts

`strings.toLowercase`, `contains`, `lenBytes`, and `strip` work on `utf8` columns. `cast.cast` converts among `i64`, `f64`, `bool`, and `utf8`. A CSV field such as `2026-12-27` reads as a date.
