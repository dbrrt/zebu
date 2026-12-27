<!--
Sync Impact Report
- Version change: (unratified template) → 1.0.0
- Modified principles:
  - [PRINCIPLE_1_NAME] → I. Pure Zig
  - [PRINCIPLE_2_NAME] → II. Correct Before Fast (NON-NEGOTIABLE)
  - [PRINCIPLE_3_NAME] → III. Measured Performance
  - [PRINCIPLE_4_NAME] → IV. Columns, Expressions, Lazy Plans
  - [PRINCIPLE_5_NAME] → V. Untrusted Input Is the Default
- Added sections:
  - Technical Constraints
  - Development Workflow
- Removed sections: none (template placeholders replaced)
- Follow-up TODOs: none
-->

# zebu Constitution

zebu is a DataFrame library written in pure Zig: an alternative to Polars.
Polars is its reference, for both results and speed.

## Core Principles

### I. Pure Zig

- The library MUST depend only on the Zig standard library. It MUST NOT link C
  or C++ code, and MUST NOT contain Polars, Arrow, or another DataFrame engine.
- Codecs, parsers and file formats that the standard library lacks MUST be
  written in Zig here.
- Polars and Python MAY be used by tests and benchmarks. They MUST NOT be
  needed to build or run zebu.

Rationale: one toolchain builds everything for every target, and the whole hot
path can be read and tuned.

### II. Correct Before Fast (NON-NEGOTIABLE)

- A feature MUST return the same results as the pinned Polars version, or the
  difference MUST be listed in committed documentation with its reason.
- What is not supported MUST be refused with an error that names it. It MUST
  NOT be approximated.
- Integer and decimal arithmetic MUST report overflow. It MUST NOT wrap.
- Nulls MUST follow the pinned Polars semantics for that operation, or the
  difference MUST be listed with its reason.
- A query MUST give the same result with any number of threads. Without an
  explicit sort, only the order of the rows may differ.

### III. Measured Performance

- Every performance claim MUST come from a benchmark that another person can
  rerun from the repository, and that checks the results before it reports a
  time.
- Comparisons MUST use the pinned Polars version on the same machine, with the
  same data, query and thread count, and MUST record the spread over repeated
  runs.
- A change MUST NOT lose a measurement that was won before.
- Queries that zebu loses MUST stay in the published table.
- A change made for speed MUST show before and after results beyond run-to-run
  variation.

### IV. Columns, Expressions, Lazy Plans

- Data MUST be stored and processed as columns. A row-oriented layout MAY exist
  only as an interchange view the caller asks for.
- Transformations MUST be expressions over columns. A change that evaluates
  user work one Python-style row callback at a time is rejected.
- Lazy plans MUST be the path that can be optimized. Eager execution MAY exist
  as a convenience that runs the same plan.
- Expressions MUST NOT allocate per row or per column chunk.
- Every function that allocates MUST take an allocator, and MUST be free of
  leaks on every error path. Tests MUST inject allocation failures.

### V. Untrusted Input Is the Default

- CSV, Parquet, Arrow IPC, and any other file the library reads MUST NOT cause
  a crash, unbounded recursion or undefined behaviour, whatever they contain.
- Every parser and decoder MUST have a test with damaged input.
- A failed read or query MUST leave caller-owned data as it was.

## Technical Constraints

- The Zig version is 0.16.0, recorded in `build.zig.zon` when the package is
  created. Changing it MUST be a separate change without feature work.
- The Polars version is pinned in the benchmark runner when that runner is
  added.
- Data the library writes MUST stay in open formats: CSV, Parquet, and Arrow
  IPC. A private on-disk format needs its own specification.
- The public surface is a Zig library. A command-line program, a Python
  binding, and a browser build each wait for their own specification.

## Development Workflow

- One wave of the roadmap is one Spec Kit feature: specify, plan, tasks,
  implement.
- `specs/` is local and not committed, so lasting decisions MUST also be
  recorded in committed documentation.
- A wave is met only when its exit test passes. A wave that changes execution
  MUST also rerun the benchmark once a benchmark exists, and update the README.

## Governance

This constitution takes precedence over other project practices. An amendment
is an edit of this file with a stated reason and a version bump: MAJOR for
removing or redefining a principle, MINOR for adding or expanding one, PATCH
for clarifications. Every plan MUST include a constitution check. A violation
MUST be justified in the plan's Complexity Tracking section or removed.

**Version**: 1.0.0 | **Ratified**: 2026-12-27 | **Last Amended**: 2026-12-27
