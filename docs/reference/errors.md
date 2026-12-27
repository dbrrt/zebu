---
title: Errors
description: Errors a caller can receive from a table operation.
icon: circle-alert
order: 140
---

| Error | When |
| --- | --- |
| `TypeMismatch` | A column or mask has the wrong dtype |
| `LengthMismatch` | Columns or frames do not share a length |
| `Overflow` | An `i64` add, subtract, or multiply does not fit |
| `CastFailed` | A cast cannot convert a value |
| `MissingColumn` | The name is not in the frame |
| `DuplicateName` | A rename or stack would reuse a name |
| `SchemaMismatch` | A CSV row is short, or concat schemas differ |
| `Compute` | The operation cannot finish on these values |
| `Damaged` | Parquet, Arrow IPC, or compressed bytes are not readable |

Allocator failure is also returned.
