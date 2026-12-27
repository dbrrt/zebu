---
title: Joins
description: Match rows on one key.
icon: git-merge
order: 70
---

`ops.join` matches two frames on one key.

```zig
var joined = try zebu.ops.join(grouped, right, "city", .inner);
defer joined.deinit();
```

| `how` | Rows kept |
| --- | --- |
| `inner` | Keys that appear on both sides |
| `left` | Every left row. Missing right cells are null |
| `full` | Every key from either side |
| `semi` | Left rows whose key is on the right |
| `anti` | Left rows whose key is not on the right |
| `cross` | Every left row with every right row |

The key columns must have the same dtype. `more.asofJoin` matches the nearest earlier `i64` key.
