# Limits and differences from Polars

The reference is Polars 2.2.0. A result that differs is listed here with its
reason.

## Integer overflow

Adding, subtracting, or multiplying `i64` values that overflow is an error.
Polars 2.2.0 wraps. zebu reports overflow so a silent wrap cannot become a
wrong total.

## Parquet pages left uncompressed

When a compressed Parquet page is stored with equal compressed and
uncompressed sizes, zebu reads the bytes as uncompressed. Some writers do
that for small pages.

## Not yet supported

A command-line program, a Python binding, a browser build, SQL, and
categorical types wait for their own specification.
