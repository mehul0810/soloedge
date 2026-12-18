# Phase 10 invoice search

On macOS 27.0.1 arm64 with Apple Swift 6.4 and locale `en_IN`, the new
predicate avoided formatting amounts for text searches. Numeric and mixed
queries still visited the amount formatters for most rows and ran slightly
slower in this sample.

| Query | Matching IDs | Before (ms) | After (ms) |
| --- | ---: | ---: | ---: |
| studio | 10,000 | 70.30 | 10.38 |
| unmatched | 0 | 144.55 | 58.26 |
| USD | 5,000 | 129.40 | 48.33 |
| SE-105 | 100 | 144.77 | 146.95 |
| 1234.25 | 1 | 143.74 | 146.16 |
| 1,234.25 | 1 | 145.74 | 148.04 |
| USD 1,234.25 | 1 | 145.86 | 149.73 |

## Method and limits

A temporary standalone Swift fixture compiled with `xcrun swiftc -O` ran
both predicates extracted from the `rows` property of
[InvoiceBrowser.swift](../Sources/SoloEdgeApp/InvoiceBrowser.swift), using
commit `124419e` as the baseline and the Phase 10 working tree as the candidate.
Each pass used the same 10,000 synthetic invoice rows with lightweight
Foundation values and the application's label, decimal and display formatting.
For zero-based index i, client was Studio (i modulo 100), project was Project
(i modulo 500), invoice number was SE- followed by 10000 + i, and amount
was 1000.25 + i, alternating USD and INR starting with USD. UUIDs used
`00000000-0000-4000-8000-` plus i padded to 12 decimal digits.

Each predicate ran once to warm up for each query, then five times with
alternating execution order. The table gives median elapsed times measured
with DispatchTime for filtering and collecting IDs. Every ordered ID array
matched the baseline in full. The test excluded fixture generation, ID
comparison, ledger validation, balance calculation, sorting and rendering.
These local timings cannot establish end-to-end search latency or equivalence
for all locales or input strings.

## Overview and storage

The [Overview benchmark](Performance.md) also checks the new balance
drill-downs in USD and INR against the report and verifies that both
currencies return three leading clients for January. On the same Mac,
the June query took 1.05, 11.91 and 61.15 ms (median of five warmed
samples) at 1,000, 10,000 and 50,000 transactions respectively. A single
replacement of the 50,000-transaction fixture took 920 ms. The workload
excludes display, attachments and interactive input. These figures are
observations of this build, not a before-and-after comparison.
