---
title: CSV
description: Read CSV from bytes and write it back.
icon: file-spreadsheet
order: 40
---

`csv.read` parses a table from bytes. An empty field is null.

```zig
var df = try zebu.csv.read(allocator,
    \\city,sold
    \\Bern,3
    \\Basel,
    \\
, .{});
defer df.deinit();
```

`sold` on the Basel row is null.

## Options

| Option | Default | What it does |
| --- | --- | --- |
| `separator` | `,` | Field separator |
| `header` | `true` | First row names the columns |
| `null_token` | none | Extra token that means null |
| `columns` | all | Keep these columns after the read |

Without a header, columns are named `column_1`, `column_2`, and so on.

```zig
var df = try zebu.csv.read(allocator, "a;b\n1;2\n", .{ .separator = ';' });
```

A token such as `NA` is null when `null_token` is `"NA"`.

## Write

```zig
var out: std.Io.Writer.Allocating = .init(allocator);
defer out.deinit();
try zebu.csv.write(df, &out.writer);
```

A null cell is an empty field.
