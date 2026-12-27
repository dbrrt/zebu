---
title: Operations
description: Filter, sort, aggregate, join, and read files.
icon: wrench
order: 130
---

## ops

| Call | Result |
| --- | --- |
| `filter(df, mask)` | Rows whose mask is true |
| `sort(df, keys)` | Rows ordered by the keys. Nulls first |
| `aggSeries(series, how)` | One reduced value |
| `groupBy(df, keys, aggs)` | One row per key |
| `unique(df)` | First row of each distinct row |
| `dropNulls(df, names)` | Rows with no null in those columns |
| `fillNullI64(series, value)` | Nulls replaced |
| `concat(allocator, frames)` | Frames stacked |
| `join(left, right, key, how)` | Rows matched on `key` |
| `hstack(left, right)` | Columns side by side |

## Files

| Call | Result |
| --- | --- |
| `csv.read(allocator, text, options)` | A frame from CSV |
| `csv.write(df, writer)` | CSV text |
| `parquet.read(allocator, bytes, columns)` | A frame from Parquet |
| `parquet.write(allocator, df, kind)` | Parquet bytes |
| `ipc.read` / `ipc.write` | Arrow IPC |
| `ndjson.read` / `ndjson.write` | Newline-delimited JSON |

## More

`strings` works on `utf8`. `more.windowSum`, `rollingMean`, `explode`, `asofJoin`, `simdAdd`, and `threadFilter` cover the later table operations. `sink.csvSink` reads CSV, optionally filters one `i64` column, and writes CSV.
