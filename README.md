# SoloEdge

A Swift reporting core for an Apple Silicon Mac invoicing app. This prototype
calculates invoice balances, reconciles platform receipts with bank deposits and
reports monthly recurring revenue (MRR). It is not a finished app.

## What the reports measure

- Group invoices by company and project. Exclude drafts, track partial payments
  and show outstanding and overdue balances at the end of each reporting period.
- Keep currencies separate. Receipt totals are gross; processor fees, unsettled
  proceeds and bank deposits appear separately. A payout is not a second sale.
- Match a payout to whole receipts from one account and currency. Enter the
  actual deposit for cross-currency settlements rather than inferring a rate.
  Exact repeat references are counted once; conflicting rows, unmatched payouts
  and duplicate settlements are rejected.
- Calculate closing MRR from active retainers, not one-off invoices or deposits.
  Report by month, quarter or year using the chosen time zone. The fiscal year
  starts in April by default; use January for calendar years.

## Verification

With Xcode and Swift 6 on Apple Silicon, run `swift test` for the package tests.
To run both standalone checks with the macOS 15 deployment target:

```sh
set -e
out=$(mktemp -d)
for fixture in Smoke ReconciliationSmoke; do
    xcrun swiftc -target arm64-apple-macosx15.0 -swift-version 6 -warnings-as-errors \
        Sources/LedgerCore/*.swift "Verification/$fixture.swift" -o "$out/$fixture"
    "$out/$fixture"
done
```

The fixtures use fictional USD and INR transactions. No credentials, bank
connections or customer records are needed. Compiling for macOS 15 does not
verify runtime compatibility on that OS.

## Scope

The prototype runs in memory. It does not include app screens, persistent
storage, import or restore, invoice PDFs, tax filing, bank sync or AI services.
