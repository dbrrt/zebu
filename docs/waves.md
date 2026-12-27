# Waves

zebu is built as numbered waves. One wave is one capability. A later wave
waits for the waves it depends on. A wave is done only when its exit test
passes.

The library is a Zig module named `zebu`. Tests run with `zig build test`.

## Round 1 — a table in memory

1. The package. An `i64` Series and a DataFrame. Select columns.
2. Nulls, as a validity bit per value.
3. `i64`, `f64`, `bool`, and `utf8` columns.
4. Read CSV from bytes. An empty field is null.
5. Write CSV.
6. Filter rows.
7. Sort, nulls first.
8. Head, tail, and slice.
9. Column expressions.
10. Aggregations: sum, mean, min, max, count, len.

## Round 2 — combine and reshape

11. Group by and aggregate.
12. Unique rows and distinct counts.
13. Drop nulls and fill nulls.
14. Cast among the four dtypes.
15. Vertical concat.
16. Inner join.
17. Left join.
18. Full, semi, anti, and cross joins.
19. Rename, drop, and row index.
20. Add or replace columns from expressions.

## Round 3 — lazy plans

21. LazyFrame, collect, and the same plan for eager work.
22. Scan CSV lazily.
23. Projection pushdown.
24. Predicate pushdown.
25. Explain the plan.
26. Lazy group by.
27. Lazy join.
28. Execute in morsels.

## Round 4 — files

29. Parquet schema.
30. Read uncompressed PLAIN Parquet.
31. Write uncompressed PLAIN Parquet.
32. Parquet dictionary and definition levels.
33. Parquet compression.
34. Read Arrow IPC.
35. Write Arrow IPC.
36. CSV separator, header, and null token.
37. Scan Parquet with projection.
38. Newline-delimited JSON.

## Round 5 — more expressions

39. String expressions.
40. Date and datetime.
41. Window aggregations.
42. Rolling aggregations.
43. List columns and explode.
44. Horizontal stack.
45. As-of join.
46. Threads.

## Round 6 — measure and ship

47. SIMD kernels.
48. Benchmark against a pinned Polars version.
49. Streaming CSV sink.
50. README sample of the first public slice.

A command-line program, a Python binding, a browser build, and SQL wait for
their own specification.
