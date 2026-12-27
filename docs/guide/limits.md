---
title: Limits
description: Overflow, Parquet pages, and work that is not in this library yet.
icon: shield
order: 100
---

## Integer overflow

Adding, subtracting, or multiplying `i64` values that overflow is an error. zebu reports overflow so a silent wrap cannot become a wrong total.

## Parquet pages left uncompressed

When a compressed Parquet page is stored with equal compressed and uncompressed sizes, zebu reads the bytes as uncompressed. Some writers do that for small pages.

## Not yet supported

A command-line program, a Python binding, a browser build, SQL, and categorical types wait for their own specification. Nested types other than a list of `i64` wait as well.
