---
title: Install
description: Zig 0.16.0, a fetch, and a build.zig import.
icon: download
order: 20
---

## Requirements

| Requirement | What you need |
| --- | --- |
| Zig | `0.16.0` |
| Other libraries | None. zebu uses the standard library only |

## Fetch the package

```bash
zig fetch --save git+https://github.com/dbrrt/zebu.git
```

## Add it to build.zig

```zig build.zig
const zebu_dep = b.dependency("zebu", .{
    .target = target,
    .optimize = optimize,
});
exe.root_module.addImport("zebu", zebu_dep.module("zebu"));
```

## Use a local path

A checkout can point at a directory instead of a fetch.

```zig build.zig.zon
.zebu = .{ .path = "../zebu" },
```

## Test a checkout

```bash
zig build test
```
