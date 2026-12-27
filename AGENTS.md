# zebu

zebu is a DataFrame library in pure Zig: an alternative to Polars. Polars is
the reference for results and speed.

## Stack

- The library is Zig 0.16.0, with the standard library only.
- Tests run with `zig build test` using Zig 0.16.0.
- The benchmark is `uv run --with polars==2.2.0 --with pyarrow python bench/run.py`.
- Lasting differences from Polars 2.2.0 are in `docs/limits.md`.
- The wave list is in `docs/waves.md`.

## Planning

Work follows Spec Kit in numbered waves: one `specs/NNN-name/` directory per
wave, one exit test per wave. Principles are in
`.specify/memory/constitution.md`.

`specs/` is ignored by git. Never commit it, force-add it, or link to it from
a committed file. Lasting decisions belong in committed documentation. If it
exists in your checkout, `specs/ROADMAP.md` holds the wave order.

Skills: `/speckit-constitution`, `/speckit-specify`, `/speckit-clarify`,
`/speckit-plan`, `/speckit-checklist`, `/speckit-tasks`, `/speckit-analyze`,
`/speckit-implement`, `/speckit-converge`.
