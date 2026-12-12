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

The prototype includes a local snapshot store and a minimal SwiftUI workspace.
It can export a local PDF preview of an invoice record. It does not send invoices,
assign invoice numbers, import provider statement formats, file taxes, connect to
banks or payment providers, or use AI services.

## Review the MVP safely

Use the [disposable demo walkthrough](Verification/MVP-ACCEPTANCE.md) for a
synthetic ledger and keyboard-first acceptance checklist. Demo mode is opt-in
and cannot use the regular Application Support ledger.

## Try the local workspace

On Apple Silicon with macOS 15 or later and Swift 6, run `swift run SoloEdge`.
Add a company, then a project and an invoice draft with an amount, currency and
dates. Use a single total or turn on **Use line items** to enter descriptions and
positive amounts in the invoice currency. The draft total is the exact decimal
sum. Existing single-total invoices still work unchanged. Expand a saved draft and mark it issued to include it in billed totals.
This does not send anything. On an issued invoice, enter a bank payment you have
already received in that invoice's currency. Partial payments reduce outstanding
balances without changing the billed amount. Quit and reopen SoloEdge to see
the saved invoices and payments. Business expenses can be recorded separately with
an amount, currency, date and optional note. The workspace shows the ten most
recent expenses. In Business reports, choose a month, quarter or year and a date
within it. Quarters and years can follow April–March or January–December.
The date range uses the Mac's time zone and currencies are reported separately.
Billed invoices, customer receipts, bank deposits and net bank cash are
separate. Net bank cash is bank deposits minus recorded expenses, not profit.
Closing MRR is the monthly rate of active retainers at period close, not a sum
over the selected period. Select a project and use Project retainers to record
a monthly, quarterly or annual amount and start date. An optional end date is
the first day the retainer is inactive. Retainer entry does not issue invoices,
record payments or contact a bank. If no retainers are recorded, MRR is unavailable.

### Export a PDF preview

Open a saved invoice and choose **Export PDF Preview**. Choose a destination
in the save dialog; nothing is sent or shared. Drafts are marked **Draft —
Not Issued** on every page. Issued records are also labeled preview copies.
The PDF includes the client company, project, invoice and due dates, exact
currency and amount, any saved line items, and the SoloEdge record UUID. The UUID
is not an invoice number. Seller details and payment terms are not in the data
model yet, so use this PDF as a preview, not as the document you send a customer.

### Match platform payouts

For an issued invoice, record either a payment already deposited directly in
the bank or a platform receipt. Enter the receipt's gross amount, optional fee
in the invoice currency, and unique reference. Use the same platform name and
account label for receipts to be bundled together. These are local labels,
not connected accounts; no platform login, data import or API is used.

In Platform payouts, select unsettled receipts from one platform account and
currency. Enter the payout reference, deposit date, and the actual amount and
currency received at the bank. A payout can settle multiple whole receipts.
The app does not infer an exchange rate and does not count payouts as new
invoice collections. Partial payouts against an individual receipt, refunds,
and chargebacks are not part of this workflow. The app uses
`~/Library/Application Support/SoloEdge/ledger.soloedge.json`. For this development
build, run only one instance at a time. There is no signed installer or Mac App
Store release.

To check the same persistence flow without launching the UI, build and run
the smoke fixture as two separate processes using a new temporary folder:

```sh
out=$(mktemp -d)
xcrun swiftc -target arm64-apple-macosx15.0 -swift-version 6 -warnings-as-errors \
    Sources/LedgerCore/*.swift Verification/WorkspaceSmoke.swift -o "$out/WorkspaceSmoke"
"$out/WorkspaceSmoke" create "$out/fixture.soloedge.json"
"$out/WorkspaceSmoke" reopen "$out/fixture.soloedge.json"
```

Reporting-only snapshots without company or project names remain readable. Those
invoices are preserved but are not listed under a named project.

### Generic payment CSV

Use **Preview Generic Payment CSV** to inspect rows before importing. This local
template is not a bank or payment-provider statement format. Use UTF-8, the
header below, and up to 1,000 records (1 MiB). Replace the example IDs with the
**Invoice ID** shown on an issued invoice. Dates use the Mac’s time zone.

```csv
kind,platform,account,reference,invoice_id,gross,fee,currency,received_on
direct,Example Bank,Operating,EX-100,00000000-0000-4000-8000-000000000001,1250.50,,INR,2027-04-02
platform,Example Processor,Primary,EX-200,00000000-0000-4000-8000-000000000002,50.25,1.05,USD,2027-04-02
```

Use whole or decimal amounts without grouping separators and the invoice’s
currency. Leave fees blank for direct receipts or if the platform charged no
fee. Standard CSV quotes are supported, but field values cannot span lines.
Match existing platform records using exactly the same source kind, platform
name, account label, and receipt reference. Exact repeats are skipped;
conflicts and invalid rows block the entire import. Manually entered direct
receipts have generated references; this importer does not guess if a
differently referenced payment is the same transaction. CSV import adds
invoice receipts only, not settlements or expenses.

### Share an aggregate summary with an AI tool (optional)

With a month, quarter or year selected in **Business reports**, choose
**Preview Shareable Summary** and inspect the exact JSON. Copy it or save it
locally only if you want to use it elsewhere. SoloEdge does not connect to an
AI service or send anything automatically. The export contains only the
selected period, definitions, and totals by currency. It does not contain
client or company names, invoice details, notes, account or transaction IDs,
or filenames. Review the totals before sharing them; they can still be
sensitive. This is not a backup or financial advice.

## Local snapshots and backups

Create a `LedgerSnapshot` from invoices, receipts, payouts, expenses and retainers.
Use `LedgerFileStore` with a file URL in an existing, app-owned directory such as
Application Support. Use a name such as `ledger.soloedge.json` and keep real records
out of source control. `save` validates the existing format before replacing it with
an owner-only file. Use **Save New Private Backup** to write all records to a
new file in a private local folder. **Preview Backup File** checks the version
and record consistency and shows counts without altering the ledger. Restore
is only available before a workspace has saved a ledger file, and cannot
replace any existing file. In code, `saveBackup(to:)` and `restore(from:)` both
create a new file only. These operations require a filesystem that supports
owner-only permissions and atomic no-replace writes. Files over 32 MiB are not
supported by backup and restore.

### File compatibility and rollback

Single-total ledgers still use format 1. Any ledger or backup saved with line
items uses format 2, which older SoloEdge builds refuse to open or overwrite.
Opening a ledger or previewing a backup does not rewrite it. The short-lived
prototype that first supported line items wrote them in format 1. This build
opens those files unchanged; its next explicit save writes format 2. To protect
one without changing the original, use **Save New Private Backup**. That copy
uses format 2 right away.

Before going back to a pre-itemization build, keep the itemized ledger and a
protected backup intact. An older build can only use a separate, known
single-total format-1 copy. No downgrade that discards line items is provided.

Both formats use decimal strings for money, UUIDs and structured transaction
references for identity, and numeric dates measured in seconds since
2001-01-01 00:00:00 UTC. Documents containing malformed records, unsupported
versions, duplicate identities or invalid settlements are rejected. The
replacement is atomic on the local filesystem, not a guarantee against power
loss. Validation is not proof of who created a backup and cannot detect
all intentional changes. The primary file and backup format are not encrypted.
Use an app-owned directory and protect backups separately. A private backup
contains client and financial records; do not use it as an AI summary. This is
a local snapshot, not a sync engine.

### Concurrent sessions

Current builds lock the containing directory briefly while saving and compare
the file against the exact revision the workspace opened. If another session
has saved meanwhile, SoloEdge refuses the stale write. Reopen the app to pick
up those records. If a write is in progress, wait and try again. Reading and
exporting backups do not take the write lock. The destination directory must
be owned by your account and not writable by group or other users. Code using
`LedgerFileStore` must pass the revision from `readForUpdate()` to replace a
ledger. A save without a revision can only create a new one.

A crash releases the lock without leaving a lock file. This only coordinates
current SoloEdge writers using the same local directory. Do not use a build
older than this guard, a cloud-sync folder, or another editor on the same
live ledger. The reproducible synthetic race test is
`bash Verification/verify-writer-concurrency.sh`.
