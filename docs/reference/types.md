---
title: Types
description: DType, Series, DataFrame, Expr, and LazyFrame.
icon: boxes
order: 110
---

## DType

| Value | Name |
| --- | --- |
| `i64` | `i64` |
| `f64` | `f64` |
| `boolean` | `bool` |
| `utf8` | `utf8` |
| `date` | `date` |
| `datetime` | `datetime` |
| `list_i64` | `list[i64]` |

## Series

A named column. `dtype` and `len` describe it. `isNull(i)` reports a missing cell.

## DataFrame

A table of series with the same length. `height` is the row count. `width()` is the column count.

## Expr

A column, a literal, or an operation. `expr.eval` returns a series. `expr.withColumns` and `expr.selectExprs` return a frame.

## LazyFrame

A plan over a frame or a CSV scan. `collect` returns a `DataFrame`.
