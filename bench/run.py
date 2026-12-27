#!/usr/bin/env python3
"""Compare zebu and Polars 2.2.0 on the same CSV queries."""
from __future__ import annotations

import csv
import json
import os
import platform
import statistics
import subprocess
import sys
import time
from pathlib import Path

POLARS = "2.2.0"
ROWS = 200_000
KEYS = 100
WARMUP = 2
RUNS = 7
THREADS = 1
QUERIES = ("read", "filter", "group", "join", "sort")
EXTRA = (
    "unique",
    "nunique",
    "join_left",
    "join_full",
    "join_semi",
    "join_anti",
    "contains",
    "lowercase",
    "window",
    "rolling",
    "date_filter",
    "parquet",
    "ipc",
    "scan_project",
    "scan_filter",
)
ROOT = Path(__file__).resolve().parent.parent
BENCH = ROOT / "bench"
SALES = BENCH / "sales.csv"
REGIONS = BENCH / "regions.csv"
DATES = BENCH / "dates.csv"
PARQUET = BENCH / "sales.parquet"
ARROW = BENCH / "sales.arrow"
BIN = ROOT / "zig-out" / "zebu-bench"
RESULTS = BENCH / "results.json"


def main() -> int:
    os.environ["POLARS_MAX_THREADS"] = str(THREADS)
    try:
        import polars as pl
    except ImportError:
        print("polars is required for the benchmark", file=sys.stderr)
        return 1
    if pl.__version__ != POLARS:
        print(f"expected polars {POLARS}, found {pl.__version__}", file=sys.stderr)
        return 1

    write_data()
    write_side_files(pl)
    built = build_zebu()
    if built != 0:
        return built

    rows = run_queries(pl, QUERIES, THREADS)
    extra = run_queries(pl, EXTRA, THREADS)
    thread_n = os.cpu_count() or 1
    os.environ["POLARS_MAX_THREADS"] = str(thread_n)
    threaded = run_queries(pl, QUERIES, thread_n)

    report = {
        "machine": machine_name(),
        "system": platform.platform(),
        "rows": ROWS,
        "keys": KEYS,
        "threads": THREADS,
        "polars": POLARS,
        "warmup": WARMUP,
        "runs": RUNS,
        "queries": rows,
        "extra": extra,
        "threaded": threaded,
        "thread_count": thread_n,
    }
    RESULTS.write_text(json.dumps(report, indent=2) + "\n")

    print("query,engine,median_ms,min_ms,max_ms,check")
    for group in (rows, extra, threaded):
        for row in group:
            for engine in ("polars", "zebu"):
                stats = row[engine]
                print(
                    f"{row['query']},{engine},{stats['median_ms']:.3f},"
                    f"{stats['min_ms']:.3f},{stats['max_ms']:.3f},ok"
                )
    return 0


def run_queries(pl, queries, threads: int):
    rows = []
    for query in queries:
        expect = polars_result(pl, query)
        zebu_times = []
        polars_times = []
        for i in range(WARMUP + RUNS):
            zebu_ms, got = time_zebu(query, threads)
            if not same_table(pl, got, expect, query):
                print(f"zebu {query} does not match Polars", file=sys.stderr)
                print(got.head(8))
                print(expect.head(8))
                raise SystemExit(1)
            polars_ms = time_polars(pl, query)
            if i >= WARMUP:
                zebu_times.append(zebu_ms)
                polars_times.append(polars_ms)
        rows.append(
            {
                "query": query,
                "threads": threads,
                "zebu": summarize(zebu_times),
                "polars": summarize(polars_times),
            }
        )
    return rows


def zig_bin() -> str:
    candidates = []
    env = os.environ.get("ZEBU_ZIG")
    if env:
        candidates.append(env)
    candidates.extend(["zig", "zig-0.16"])
    proto = Path.home() / ".proto" / "bin" / "zig-0.16"
    if proto.exists():
        candidates.append(str(proto))
    for cand in candidates:
        try:
            ver = subprocess.check_output([cand, "version"], text=True, stderr=subprocess.DEVNULL).strip()
        except (OSError, subprocess.CalledProcessError):
            continue
        if ver.startswith("0.16"):
            return cand
    return "zig"


def machine_name() -> str:
    if sys.platform == "darwin":
        try:
            return subprocess.check_output(
                ["sysctl", "-n", "machdep.cpu.brand_string"], text=True
            ).strip()
        except (OSError, subprocess.CalledProcessError):
            pass
    return platform.processor() or platform.machine()


def write_data() -> None:
    with SALES.open("w", newline="") as f:
        w = csv.writer(f)
        w.writerow(["city", "sold"])
        for i in range(ROWS):
            w.writerow([f"c{i % KEYS:03d}", i % 17])
    with REGIONS.open("w", newline="") as f:
        w = csv.writer(f)
        w.writerow(["city", "region"])
        for i in range(KEYS):
            w.writerow([f"c{i:03d}", f"r{i:03d}"])
    with DATES.open("w", newline="") as f:
        w = csv.writer(f)
        w.writerow(["day"])
        for i in range(ROWS):
            w.writerow([f"2026-01-{(i % 28) + 1:02d}"])


def write_side_files(pl) -> None:
    sales = pl.read_csv(SALES)
    sales.write_parquet(PARQUET, compression="uncompressed")
    try:
        import pyarrow as pa
        table = pa.table({
            "city": pa.array(sales["city"].to_list(), type=pa.string()),
            "sold": pa.array(sales["sold"].to_list(), type=pa.int64()),
        })
        with pa.OSFile(str(ARROW), "wb") as sink:
            with pa.ipc.new_file(sink, table.schema) as writer:
                writer.write_table(table)
    except ImportError:
        sales.write_ipc(ARROW)


def build_zebu() -> int:
    BIN.parent.mkdir(parents=True, exist_ok=True)
    built = subprocess.run(
        [
            zig_bin(),
            "build-exe",
            "-OReleaseFast",
            "--dep",
            "zebu",
            "-Mroot=src/bench_main.zig",
            "-Mzebu=src/root.zig",
            f"-femit-bin={BIN}",
        ],
        cwd=ROOT,
        capture_output=True,
        text=True,
    )
    if built.returncode != 0:
        print(built.stderr, file=sys.stderr)
    return built.returncode


def time_zebu(query: str, threads: int = 1) -> tuple[float, "object"]:
    import polars as pl

    cmd = [str(BIN), query, str(threads)]
    ran = subprocess.run(
        cmd,
        cwd=ROOT,
        capture_output=True,
        text=True,
    )
    if ran.returncode != 0:
        print(ran.stderr, file=sys.stderr)
        raise SystemExit(ran.returncode)
    ms = float(ran.stderr.strip().splitlines()[-1])
    got = pl.read_csv(ran.stdout.encode())
    return ms, got


def time_polars(pl, query: str) -> float:
    sales_bytes = SALES.read_bytes() if query in ("read", "scan_project", "scan_filter") else None
    parquet_bytes = PARQUET.read_bytes() if query == "parquet" else None
    ipc_bytes = ARROW.read_bytes() if query == "ipc" else None
    sales = None if query in ("read", "parquet", "ipc", "scan_project", "scan_filter", "date_filter") else pl.read_csv(SALES)
    regions = pl.read_csv(REGIONS) if query.startswith("join") else None
    dates = pl.read_csv(DATES, try_parse_dates=True) if query == "date_filter" else None
    t0 = time.perf_counter()
    polars_result(pl, query, sales, regions, sales_bytes, parquet_bytes, ipc_bytes, dates)
    return (time.perf_counter() - t0) * 1000


def polars_result(pl, query: str, sales=None, regions=None, sales_bytes=None, parquet_bytes=None, ipc_bytes=None, dates=None):
    if query == "read":
        payload = SALES.read_bytes() if sales_bytes is None else sales_bytes
        return pl.read_csv(payload)
    if query == "scan_project":
        payload = SALES.read_bytes() if sales_bytes is None else sales_bytes
        return pl.read_csv(payload).select("sold")
    if query == "scan_filter":
        payload = SALES.read_bytes() if sales_bytes is None else sales_bytes
        return pl.read_csv(payload).filter(pl.col("sold") > 8)
    if query == "parquet":
        payload = PARQUET.read_bytes() if parquet_bytes is None else parquet_bytes
        return pl.read_parquet(payload)
    if query == "ipc":
        payload = ARROW.read_bytes() if ipc_bytes is None else ipc_bytes
        return pl.read_ipc(payload)
    if query == "date_filter":
        frame = pl.read_csv(DATES, try_parse_dates=True) if dates is None else dates
        return frame.filter(pl.col("day") > pl.date(1970, 1, 1))
    if sales is None:
        sales = pl.read_csv(SALES)
    if query == "filter":
        return sales.filter(pl.col("sold") > 8)
    if query == "group":
        return sales.group_by("city").agg(pl.col("sold").sum())
    if query.startswith("join"):
        if regions is None:
            regions = pl.read_csv(REGIONS)
        how = "inner" if query == "join" else query.split("_", 1)[1]
        return sales.join(regions, on="city", how=how)
    if query == "sort":
        return sales.sort("sold")
    if query == "unique":
        return sales.unique(maintain_order=True)
    if query == "nunique":
        return sales.select(pl.col("city").n_unique())
    if query == "contains":
        return sales.filter(pl.col("city").str.contains("c00"))
    if query == "lowercase":
        return sales.with_columns(pl.col("city").str.to_lowercase())
    if query == "window":
        return sales.with_columns(pl.col("sold").sum().over("city").alias("sold"))
    if query == "rolling":
        return sales.select(pl.col("sold").rolling_mean(window_size=2))
    raise ValueError(query)


def same_table(pl, got, expect, query: str) -> bool:
    keys = {
        "read": ["city", "sold"],
        "filter": ["city", "sold"],
        "group": ["city", "sold"],
        "join": ["city", "sold", "region"],
        "join_left": ["city", "sold", "region"],
        "join_full": ["city", "sold", "region"],
        "join_semi": ["city", "sold"],
        "join_anti": ["city", "sold"],
        "sort": ["sold", "city"],
        "unique": ["city", "sold"],
        "nunique": ["city"],
        "contains": ["city", "sold"],
        "lowercase": ["city", "sold"],
        "window": ["city", "sold"],
        "rolling": ["sold"],
        "date_filter": ["day"],
        "parquet": ["city", "sold"],
        "ipc": ["city", "sold"],
        "scan_project": ["sold"],
        "scan_filter": ["city", "sold"],
    }[query]
    left = got.select(keys).sort(keys)
    right = expect.select(keys).sort(keys)
    if query == "rolling":
        lv = left["sold"].to_list()
        rv = right["sold"].to_list()
        if len(lv) != len(rv):
            return False
        for a, b in zip(lv, rv):
            if a is None or b is None:
                if a != b:
                    return False
            elif abs(float(a) - float(b)) > 1e-9:
                return False
        return True
    if query == "date_filter":
        def days(frame):
            out = []
            for value in frame["day"].to_list():
                out.append(str(value)[:10])
            return out
        return days(left) == days(right)
    return left.to_dicts() == right.to_dicts()


def summarize(times: list[float]) -> dict[str, float]:
    return {
        "median_ms": statistics.median(times),
        "min_ms": min(times),
        "max_ms": max(times),
        "samples_ms": times,
    }


if __name__ == "__main__":
    raise SystemExit(main())
