---
title: Files
description: CSV, Parquet, Arrow IPC, and NDJSON.
icon: files
order: 90
---

CSV is the usual start. The other readers take bytes or text and return a `DataFrame`.

## Parquet

```zig
const bytes = try zebu.parquet.write(allocator, df, .none);
defer allocator.free(bytes);
var again = try zebu.parquet.read(allocator, bytes, null);
defer again.deinit();
```

`read` takes an optional list of column names. Pass `null` to read every column. Compression kinds are `none`, `snappy`, `gzip`, and `zstd`.

## Arrow IPC

```zig
const bytes = try zebu.ipc.write(allocator, df);
defer allocator.free(bytes);
var again = try zebu.ipc.read(allocator, bytes);
defer again.deinit();
```

## NDJSON

```zig
var df = try zebu.ndjson.read(allocator,
    \\{"city":"Bern","sold":3}
    \\{"city":"Basel","sold":1}
    \\
);
defer df.deinit();
```

Each line is one JSON object. The keys become columns.
