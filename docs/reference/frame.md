---
title: Frame
description: Build a table and take columns or rows from it.
icon: table
order: 120
---

| Call | Result |
| --- | --- |
| `DataFrame.init(allocator, columns)` | A frame. Column lengths must match |
| `deinit` | Free the frame |
| `column(name)` | One series, or `error.MissingColumn` |
| `select(names)` | Those columns, in that order |
| `head(n)`, `tail(n)`, `slice(offset, length)` | A row range |
| `rename(from, to)` | One column renamed |
| `drop(name)` | The frame without that column |
| `withRowIndex(name)` | An `i64` index column in front |
| `clone` | A copy |
| `eql(other)` | True when every cell matches |

`Series.fromI64`, `fromF64`, `fromBool`, and `fromUtf8` build a column. The `Nulls` forms accept missing values.
