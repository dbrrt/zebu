#!/usr/bin/env python3
"""Compare zebu and Polars 2.2.0 on a generated CSV group-by."""
import csv
import os
import subprocess
import sys
import time

POLARS = "2.2.0"

def main() -> int:
    try:
        import polars as pl
    except ImportError:
        print("polars is required for the benchmark", file=sys.stderr)
        return 1
    if pl.__version__ != POLARS:
        print(f"expected polars {POLARS}, found {pl.__version__}", file=sys.stderr)
        return 1
    root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    path = os.path.join(root, "bench", "data.csv")
    with open(path, "w", newline="") as f:
        w = csv.writer(f)
        w.writerow(["city", "sold"])
        for i in range(1000):
            w.writerow(["Bern" if i % 2 == 0 else "Basel", i % 7])
    expect = pl.read_csv(path).group_by("city").agg(pl.col("sold").sum()).sort("city")
    t0 = time.perf_counter()
    pl.read_csv(path).group_by("city").agg(pl.col("sold").sum()).sort("city")
    polars_ms = (time.perf_counter() - t0) * 1000
    zig = "/Users/david/.proto/bin/zig-0.16"
    build = subprocess.run([zig, "build", "-Doptimize=ReleaseFast"], cwd=root, capture_output=True, text=True)
    # The bench binary is built by `zig build bench` but that also runs it.
    built = subprocess.run(
        [zig, "build-exe", "-OReleaseFast", "--dep", "zebu", "-Mroot=src/bench_main.zig", "-Mzebu=src/root.zig", "-femit-bin=zig-out/zebu-bench"],
        cwd=root,
        capture_output=True,
        text=True,
    )
    if built.returncode != 0:
        print(built.stderr)
        return built.returncode
    t1 = time.perf_counter()
    ran = subprocess.run([os.path.join(root, "zig-out", "zebu-bench")], cwd=root, capture_output=True, text=True)
    zebu_ms = (time.perf_counter() - t1) * 1000
    if ran.returncode != 0:
        print(ran.stderr)
        return ran.returncode
    got = pl.read_csv(ran.stdout.encode())
    if got.sort("city").select(["city", "sold"]).to_dicts() != expect.select(["city", "sold"]).to_dicts():
        print("zebu result does not match Polars", file=sys.stderr)
        print(got)
        print(expect)
        return 1
    print("engine,ms,check")
    print(f"polars,{polars_ms:.3f},ok")
    print(f"zebu,{zebu_ms:.3f},ok")
    _ = build
    return 0

if __name__ == "__main__":
    raise SystemExit(main())
