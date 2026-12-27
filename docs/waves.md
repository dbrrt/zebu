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

## Round 7 — stop copying

51. Profile the five published queries.
52. Move finished columns into a frame without cloning.
53. Gather rows with a direct take.
54. Resolve column names once per query.
55. One scratch arena per query.

## Round 8 — Read

56. Parse CSV into columns.
57. Keep unquoted fields as slices into the input.
58. Parse short decimal integers on the hot path.
59. Scan delimiters in word-sized chunks.
60. Infer and build a column in one scan.
61. Keep the quoted and damaged CSV path correct.
62. Read gate: beat Polars on the published Read query.

## Round 9 — Filter

63. Borrow columns while evaluating expressions.
64. Boolean masks as bits.
65. SIMD comparison of an `i64` column with a literal.
66. Compact kept rows from a mask bitmap.
67. Fuse `sold > 8` with filter.
68. Filter gate: beat Polars on the published Filter query.

## Round 10 — Group

69. Hash group keys from raw bytes.
70. Typed maps for utf8 and `i64` keys.
71. Accumulate group aggregates in place.
72. Dictionary-encode a repeated utf8 key.
73. Build group output without a final clone.
74. Group gate: beat Polars on the published Group query.

## Round 11 — Join

75. Hash join on raw keys.
76. Unique-right join path.
77. Gather join columns from index lists.
78. Left, full, semi, and anti joins stay correct.
79. Join gate: beat Polars on the published Join query.

## Round 12 — Sort

80. Compare cached sort keys.
81. Radix sort a single `i64` key.
82. Counting sort a small `i64` range.
83. Sort a utf8 key.
84. Sort gate: beat Polars on the published Sort query.

## Round 13 — hold the five

85. One published one-thread run wins Read, Filter, Group, Join, and Sort.

## Round 14 — the rest of the library

86. Add unique, remaining joins, and string queries to the one-thread suite.
87. Fast unique and remaining joins.
88. Fast string kernels.
89. Add window, rolling, and date queries to the suite.
90. Fast window and rolling.
91. Add Parquet and Arrow IPC reads to the suite.
92. Fast Parquet and IPC decode.
93. Lazy CSV scan with projection and predicate pushdown.

## Round 15 — matching threads

94. A real thread pool and a matching multi-thread table.
95. Multi-thread hold: beat Polars on the five original queries.

A command-line program, a Python binding, a browser build, and SQL wait for
their own specification.
