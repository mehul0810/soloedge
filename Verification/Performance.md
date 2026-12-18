# Overview performance

Run from the repository root with Xcode installed. The executable creates a private, temporary directory for fictional ledgers and removes it on normal completion. The output executable and compiler cache stay in the printed build directory. No profile, credential, provider or cloud folder is needed.

```sh
out=$(mktemp -d)
echo "$out"
xcrun swiftc -package-name SoloLedgerPrototype -module-cache-path "$out/cache" -target arm64-apple-macosx15.0 \
    -swift-version 6 -warnings-as-errors -O -whole-module-optimization \
    -DOVERVIEW_BENCHMARK Sources/LedgerCore/*.swift Sources/SoloEdgeApp/OverviewData.swift \
    Verification/PerformanceSmoke.swift Verification/PerformanceOverview.swift \
    -o "$out/performance" && "$out/performance"
```

The original core-only command in the README remains available. The extra flag and files above include the same Overview query as the app. Each ten transactions comprise four invoices, three payments, one payout and two expenses. The fixture spans USD and INR, 20 clients and up to 175 different invoice dates. The 1,000-transaction fixture ends before June, so its June activity list is empty.

## Local measurements

Measured on Apple silicon, macOS 27.0.1, Apple Swift 6.4, during development based on `2db22cf`. The benchmark used an isolated copy of LedgerCore while parallel development continued. The OverviewData.swift SHA-256 was `b090df3b010bc258c0be6fc34fec0d611369e0d311413c18aa09032aa81026b9`.

| Transactions | File bytes | Create ms | Open ms | Replace ms | Six-month report ms | June Overview median ms |
| ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 1,000 | 239,554 | 18.674 | 10.755 | 21.962 | 0.963 | 1.057 |
| 10,000 | 2,368,054 | 86.575 | 99.823 | 185.109 | 9.121 | 12.094 |
| 50,000 | 11,852,054 | 418.871 | 517.702 | 918.534 | 46.593 | 60.963 |

Storage and report times are single passes, excluding fixture generation. Opening includes validation. Replacement checks the starting revision and writes a full snapshot. At 50,000 transactions, replacement still took about 0.92 seconds. No storage changes are part of this optimization.

Overview measures one complete June 2026 USD query with the clock set to July 1 UTC. The median uses five samples after one warm-up. Checks outside the timed section compare chart endpoints, overdue counts and prior deposits against the ledger, check January activity in both currencies, verify tied-date ordering and invoice states, and check the empty future-period fallback. These measurements exclude rendering, lazy row labels, task scheduling, receipt attachments and interactive latency.

A separate local comparison extracted the pre-change Overview helpers from the baseline and timed one summary, activity build, chart and overdue calculation alongside the new query. Both paths used the same snapshot and fixed clock. Activity count, overdue count, ending deposits, previous deposits and latest date agreed for all three sizes. The previous implementation created navigation labels and sorted all activity before filtering. The new query sorts only the selected period and defers labels to visible rows. It also shares one chart and overdue result across the two layout options. The comparison counted just one layout for the baseline.

| Transactions | Previous preparation median ms | New preparation median ms |
| ---: | ---: | ---: |
| 1,000 | 5.590 | 1.075 |
| 10,000 | 47.375 | 12.073 |
| 50,000 | 208.593 | 61.592 |

The command above benchmarks the current implementation. The paired run used a temporary copy of the previous helpers. Results vary with machine load and fixture composition. These numbers are local observations, not release thresholds.
