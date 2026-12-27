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

ROOT = Path(__file__).resolve().parent.parent
BENCH = ROOT / "bench"
SALES = BENCH / "sales.csv"
REGIONS = BENCH / "regions.csv"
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
    built = build_zebu()
    if built != 0:
        return built

    rows = []
    for query in QUERIES:
        expect = polars_result(pl, query)
        zebu_times = []
        polars_times = []
        for i in range(WARMUP + RUNS):
            zebu_ms, got = time_zebu(query)
            if not same_table(pl, got, expect, query):
                print(f"zebu {query} does not match Polars", file=sys.stderr)
                print(got.head(8))
                print(expect.head(8))
                return 1
            polars_ms = time_polars(pl, query)
            if i >= WARMUP:
                zebu_times.append(zebu_ms)
                polars_times.append(polars_ms)
        rows.append(
            {
                "query": query,
                "zebu": summarize(zebu_times),
                "polars": summarize(polars_times),
            }
        )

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
    }
    RESULTS.write_text(json.dumps(report, indent=2) + "\n")

    print("query,engine,median_ms,min_ms,max_ms,check")
    for row in rows:
        for engine in ("polars", "zebu"):
            stats = row[engine]
            print(
                f"{row['query']},{engine},{stats['median_ms']:.3f},"
                f"{stats['min_ms']:.3f},{stats['max_ms']:.3f},ok"
            )
    return 0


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


def build_zebu() -> int:
    BIN.parent.mkdir(parents=True, exist_ok=True)
    built = subprocess.run(
        [
            "zig",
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


def time_zebu(query: str) -> tuple[float, "object"]:
    import polars as pl

    ran = subprocess.run(
        [str(BIN), query],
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
    sales_bytes = SALES.read_bytes() if query == "read" else None
    sales = None if query == "read" else pl.read_csv(SALES)
    regions = pl.read_csv(REGIONS) if query == "join" else None
    t0 = time.perf_counter()
    polars_result(pl, query, sales, regions, sales_bytes)
    return (time.perf_counter() - t0) * 1000


def polars_result(pl, query: str, sales=None, regions=None, sales_bytes=None):
    if query == "read":
        payload = SALES.read_bytes() if sales_bytes is None else sales_bytes
        return pl.read_csv(payload)
    if sales is None:
        sales = pl.read_csv(SALES)
    if query == "filter":
        return sales.filter(pl.col("sold") > 8)
    if query == "group":
        return sales.group_by("city").agg(pl.col("sold").sum())
    if query == "join":
        if regions is None:
            regions = pl.read_csv(REGIONS)
        return sales.join(regions, on="city", how="inner")
    if query == "sort":
        return sales.sort("sold")
    raise ValueError(query)


def same_table(pl, got, expect, query: str) -> bool:
    keys = {
        "read": ["city", "sold"],
        "filter": ["city", "sold"],
        "group": ["city", "sold"],
        "join": ["city", "sold", "region"],
        "sort": ["sold", "city"],
    }[query]
    left = got.select(keys).sort(keys)
    right = expect.select(keys).sort(keys)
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
