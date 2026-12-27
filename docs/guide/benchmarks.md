---
title: Benchmarks
description: How the Polars comparison is measured.
icon: gauge
order: 95
---

The home page table is one run of `bench/run.py` against Polars 2.2.0. It is a sample, not a ranking.

```bash
uv run --with polars==2.2.0 --with pyarrow python bench/run.py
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
| Read | 3.51 (3.00–3.70) | 2.33 (2.27–3.00) |
| Filter | 0.40 (0.36–0.55) | 0.36 (0.35–0.44) |
| Group | 2.79 (2.55–9.78) | 0.86 (0.85–1.03) |
| Join | 3.24 (2.89–3.81) | 2.64 (2.49–3.93) |
| Sort | 1.56 (1.43–1.73) | 1.39 (1.23–1.74) |

The same runner also records unique, remaining joins, strings, window, rolling, dates, Parquet, IPC, and lazy scan, plus a matching multi-thread table. Those queries stay in `bench/results.json`. A query zebu loses stays in that file.
