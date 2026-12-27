# Profile of the five published queries

Apple M4 Pro. One thread. 200,000 sales rows and 100 region keys. Times are
one sample in milliseconds, from the library as it stood after wave 050.
The published medians of that run stay the baseline: Read 30.17, Filter 1.82,
Group 18.13, Join 17.26, Sort 17.30.

| Query | Split | ms |
| --- | --- | --- |
| Read | CSV parse of `sales.csv` | 29.92 |
| Filter | Evaluate `sold > 8` | 0.98 |
| Filter | Keep rows and take columns | 0.76 |
| Group | Hash `city` and sum `sold` | 17.62 |
| Join | Hash `city` and gather | 17.10 |
| Sort | Compare `sold` and take columns | 16.69 |
| Clone | Copy the loaded sales frame | 0.98 |

Read is almost entirely the parse. Filter spends about half its time
evaluating the mask and half taking rows. Group, join, and sort each spend
most of their time hashing or comparing, then copying the result.

The parse allocated a heap string for every cell and built a row table before
columns. Group and join formatted every key as a string. Sort looked up the
column by name on every compare. Take copied every column one value at a
time.
