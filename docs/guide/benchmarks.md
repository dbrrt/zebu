---
title: Benchmarks
description: How the Polars comparison is measured.
icon: gauge
order: 95
---

The home page table is one run of `bench/run.py` against Polars 2.2.0. It is a sample, not a ranking.

```bash
uv run --with polars==2.2.0 python bench/run.py
```

## Data

The runner writes `bench/sales.csv` with 200,000 rows and `bench/regions.csv` with 100 keys. `city` is `c000` through `c099`. `sold` is `i % 17`. Those files stay out of git.

## Queries

| Query | Work |
| --- | --- |
| Read | Parse `sales.csv` from bytes already in memory |
| Filter | Keep rows where `sold` is greater than 8 |
| Group | Sum `sold` by `city` |
| Join | Inner join `sales` to `regions` on `city` |
| Sort | Sort by `sold` |

Each engine uses one thread. Polars reads `POLARS_MAX_THREADS=1`. zebu runs the query on the calling thread.

## Timing

The runner builds `zig-out/zebu-bench` with `-OReleaseFast`. Each query warms up twice, then runs seven times. The table shows the median. A query that does not match Polars fails the run.

Read times the parse. The other queries load the table first, then time the operation.

## This run

Apple M4 Pro. Median, then the slowest and fastest of the seven samples, in milliseconds.

| Query | Polars 2.2.0 | zebu |
| --- | --- | --- |
| Read | 3.17 (2.93–4.62) | 30.17 (29.29–31.08) |
| Filter | 0.47 (0.36–0.57) | 1.82 (1.66–2.16) |
| Group | 2.65 (1.75–3.36) | 18.13 (17.30–24.60) |
| Join | 2.83 (2.75–3.10) | 17.26 (16.84–18.37) |
| Sort | 1.52 (1.47–1.66) | 17.30 (16.76–18.42) |
