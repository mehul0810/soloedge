# SoloEdge

A Swift reporting core for an Apple Silicon Mac invoicing app. This prototype
calculates invoice balances, reconciles platform receipts with bank deposits and
reports monthly recurring revenue (MRR). It is not a finished app.

## Everyday workflows in 0.10.0

- Start with **Overview → New**. New Invoice (⌘N) can add missing clients and projects without leaving the workflow. Saving a client or project commits it separately even if you later cancel the invoice.
- Press ⇧⌘C for a client or ⇧⌘P for a project. Enter a currency with hourly rates or budgets. Project defaults take priority over client defaults on new drafts. Verify billing information and GST before issuing. Changing directory records leaves saved invoices intact.
- Choose a previous service from the same project and currency to reuse its description and pricing. Review quantities and dates before saving. Use Space for the selected invoice preview or attached receipt and ⌘D to duplicate a record in its inspector.
- Use ⇧⌘E for a quick expense. Expand **More details** to link a project, specify a vendor or set a repeat schedule. Drop one local receipt on the drop area or choose **Paste image**. Check suggested categories before recording.
- Select a financial metric on Overview to inspect its records. Collected uses gross receipts. Net cash includes direct receipts after fees, platform deposits and expenses. Project billed less expenses excludes unassigned costs and does not measure profit after all costs.
- Use the eye control to hide the main workspace temporarily. Other windows, files and exports remain visible. This control does not lock the app.
- Use ⌘F for scoped record searches and ⌘K for commands. **File → Import & Backup** and Settings → Data management open the active workspace’s import and recovery tools.

See the [invoice search measurements](Verification/Phase10Performance.md) for benchmark scope and limitations.

## Payment imports in 0.9.0

Open **Import & Backup → Match Platform Payments** to map statement columns, select paid statuses and review open invoice balances. WooCommerce and Freemius accept local CSV and JSON reports. PayPal, Stripe and Razorpay now support multi-page reports. Wise keeps its existing import flow.

Read the [payment import guide](Verification/PHASE-9.md) for eligible transactions, limits and duplicate checks.

## Billing and expenses

- Press **⌘K** to find a command or screen. Use the arrow keys and Return to select a result.
- In **Invoices**, use fixed prices or enter hours, days or units with a rate. Choose Classic, Navy or Graphite and check Preview. Business settings supply the logo for new invoices.
- Open **Invoice tools → Recurring invoices** to review the current retainer term or repeat a numbered invoice monthly, quarterly or yearly. The next proposal appears after issuance. Saving a draft reserves that occurrence. There is no background posting or sending.
- **Payment follow-ups** lists overdue numbered invoices. Review and copy a message or save an all-day Calendar file with the invoice number. Importing the file is a separate step.
- Attach a JPEG, PNG or PDF to an expense and choose **Read receipt on this Mac**. Check the suggestions before applying them. Recognition uses the first PDF page. Raw recognition text stays out of the ledger. Duplicate warnings are advisory.
- **Expenses → Renewals** shows upcoming charges and annual software estimates by currency. Confirm actual payments individually.
- See the [Overview performance measurements](Verification/Performance.md) and [verification notes](Verification/PHASE-8.md).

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

### Explore a report

Select **Reports** and a month, quarter or year. **Summary** shows every
currency. The other views let you select one currency at a time.

- **Overdue aging** groups unpaid amounts by days past due at close. Expand
  a band to see invoices. The first day counts at the end of the due date.
- **Clients** shows amounts billed and collected during the period alongside
  the balance still open at close. A payment can relate to an earlier invoice.
- **Monthly cash flow** compares the twelve calendar months ending at period
  close, including months with no activity. Check each month's deposits,
  expenses and net against the chart. Future months show only recorded entries.

The shareable summary continues to exclude client names and invoice identifiers.

## Verification

With Xcode and Swift 6 on Apple Silicon, run `swift test` for the package tests.
To run both standalone checks with the macOS 15 deployment target:

```sh
set -e
out=$(mktemp -d)
for fixture in Smoke ReconciliationSmoke; do
    xcrun swiftc -package-name SoloLedgerPrototype -target arm64-apple-macosx15.0 -swift-version 6 -warnings-as-errors \
        Sources/LedgerCore/*.swift "Verification/$fixture.swift" -o "$out/$fixture"
    "$out/$fixture"
done
```

The fixtures use fictional USD and INR transactions. No credentials, bank
connections or customer records are needed. Compiling for macOS 15 does not
verify runtime compatibility on that OS.

For a synthetic benchmark of 1,000, 10,000 and 50,000 records, run

```sh
out=$(mktemp -d)
xcrun swiftc -package-name SoloLedgerPrototype -O -whole-module-optimization -target arm64-apple-macosx15.0 \
    -swift-version 6 -warnings-as-errors Sources/LedgerCore/*.swift \
    Verification/PerformanceSmoke.swift -o "$out/performance" && "$out/performance"
```

Each run times one pass per size, excluding fixture generation. Opening
includes validation and reconciliation. Replacement checks the previous
revision and writes the full snapshot. The final column measures aging,
client totals and twelve months of flows together. The benchmark excludes
attachments, drawing and user interaction.

## Scope

The prototype includes a local snapshot store and a native SwiftUI workspace.
It can issue numbered invoices, export PDFs and correct saved records locally.
It supports encrypted backups to selected Finder folders, optional read-only
payment reports and service GST worksheets. It does not move funds, send
invoices, file returns or register government e-invoices. See the
[Phase 7 setup and recovery guide](Verification/PHASE-7.md).

## Review the MVP safely

Use the [disposable demo walkthrough](Verification/MVP-ACCEPTANCE.md) for a
synthetic ledger and keyboard-first acceptance checklist. Demo mode is opt-in
and cannot use the regular Application Support ledger.

## Build a local Mac app

Run `bash Packaging/build-local.sh` with the macOS developer tools installed.
The last line gives the app path in a fresh directory under `.build`. The
script generates the icon, builds for arm64, applies a local ad hoc signature,
archives the app and verifies the extracted copy. The adjacent
`SoloEdge-local.zip` is a development build. No installation or upload occurs.
Opening the app normally uses the regular ledger. For isolated testing follow
the [packaged demo walkthrough](Verification/MVP-ACCEPTANCE.md#packaged-demo).

## Try the local workspace

On Apple Silicon with macOS 15 or later and Swift 6, run `swift run SoloEdge`.
On first launch, enter your name or business and choose **Create Profile**.
Each new profile starts empty. You can restore a backup before saving your
first record. On later launches, choose a profile or select **New Profile**.
Select the profile name at the top of the sidebar to return to the chooser.
Save unfinished work first. The switch discards unsubmitted forms.

Profiles are local to your macOS account. Names are visible in Finder. Anyone
using that account can open its profiles. The accounting time zone, financial
year and table preferences are shared. Each profile has its own ledger and
recovered copies. Back up each profile separately. Older versions only know
the original ledger, which remains accessible as **Existing ledger**.

In **Clients**, add a company. In **Projects**, select that company and add a project.
Use **New Invoice** (⌘N) to open the draft editor for the selected project. Check
the client and project before entering an amount, currency and dates. Use a single total or turn on **Use line items** to enter descriptions and
positive amounts in the invoice currency. The draft total is the exact decimal
sum. Add seller details and payment terms, then open the saved draft,
review the invoice number and choose **Mark as Issued** to include it in billed totals.
This does not send anything. On an issued invoice, enter a bank payment you have
already received in that invoice's currency. Partial payments reduce outstanding
balances without changing the billed amount. Quit and reopen SoloEdge to see
the saved invoices and payments. Business expenses can be recorded separately with
an amount, currency, date and optional note. **Expenses** shows recorded entries newest first. In **Reports**, choose a month, quarter or year and a date
within it. Quarters and years can follow April–March or January–December.
The date range uses the accounting time zone and currencies are reported separately.
Billed invoices, customer receipts, bank deposits and net bank cash are
separate. Net bank cash is bank deposits minus recorded expenses, not profit.
Closing MRR is the monthly rate of active retainers at period close, not a sum
over the selected period. Select a project and use Project retainers to record
a monthly, quarterly or annual amount and start date. An optional end date is
the first day the retainer is inactive. Retainer entry does not issue invoices,
record payments or contact a bank. If no retainers are recorded, MRR is unavailable.

### Navigate the workspace

Use the **Go** menu or ⌘1 through ⌘5 for Overview, Clients,
Projects, Invoices and Retainers. Use ⌘8 for Expenses and ⌘9 for Reports.
Customize the toolbar from the View menu. Open Settings with ⌘, to check
the accounting calendar. General offers Studio light, Dark and Follow system. The selection stays
on this Mac across profiles. Temporary test sessions keep their own selection. Business profile, Invoicing and Taxes share a Save Changes button. Backup & Sync manages encrypted copies of all profiles.
In Reports, move by one month, quarter or year
using the previous and next controls.

**Overview** shows one currency at a time. Choose Month, Quarter or Year.
Current periods run through today. The chart shows cumulative bank activity.
**Reports** uses the full
selected period. Select recent activity to open a record. **Overdue invoices**
opens the list for the displayed currency and cutoff. Opening an individual
invoice shows its latest balance, including later payments.

**Invoices** brings all projects together. Filter by date or status, search by client,
project, number or amount, and click a column heading to sort. Select a row to inspect it beside the list or, in
a narrow window, in place of the list. Use ⌘[ to close details. Selecting
multiple rows shows a count without changing any records. SoloEdge remembers
column preferences, sort order and the last regular status filter. **Use Balance** fills in the bank payment amount for review.
Check the date and record the payment separately. Unposted payment fields
stay in memory per invoice and are cleared when switching ledgers or quitting.

Use ⌘F to find a client, project, invoice, payment, payout, expense or retainer.
Use the arrow keys to select a result and Return to open it. ⇧⌘E opens a
new expense without switching workspaces. ⌘N starts a draft with a client and
project picker. You can choose another project before saving a new draft.
The editor previews a draft PDF locally with a temporary identifier. Saving
a draft leaves the invoice unissued.

**Import & Backup** contains CSV preview and private
backup tools. A platform receipt fully consumed by its fee still counts toward
gross collections and fees, with no outstanding deposit to match.

**Settings** stores the accounting time zone locally when first opening a regular profile,
using the Mac's current zone. Verify this before entering or importing data,
especially if you previously used SoloEdge in another zone. Existing timestamps
are unchanged. Changing this setting can shift displayed dates and fiscal periods.
Encrypted vault snapshots include the time zone. For plain JSON backups, select the same zone manually on a new Mac.
Demo sessions use the system zone initially and never persist zone changes.

If a cash calculation cannot be represented exactly, the app rejects the
operation. Extreme values previously accepted with rounding may prevent a
ledger from opening. Keep the original file and backups intact.

### Edit, issue and export invoices

Before saving a new draft or correction, use **Import & Backup → Save New
Private Backup** if you need to return to an older build. These changes use
at least format 3. Earlier builds cannot read an upgraded ledger.

- **Edit Draft** keeps its identity. **Duplicate** starts an independent draft
  with the same dates, amounts and billing details. Check the copied dates.
  No payment, status or invoice number transfers. Choose a payment schedule or
  custom due date and enter the instructions you want printed.
- **Mark as Issued** requires seller details and payment terms. Review the
  suggested number or enter your own. Start with a letter or digit and use up to
  32 ASCII letters, digits, hyphens, underscores or slashes. Numbers are unique
  across the ledger including voided invoices, ignoring case. Check your own
  numbering sequence before confirming, especially for pre-existing invoices.
- **Export PDF Preview** includes a status label and internal UUID.
  **Export Final PDF** is available for issued, numbered invoices. The final
  copy uses the time zone at issuance and omits the internal ID. Save to a new
  filename in a private folder. Review the contents and required business
  fields yourself before sharing. Nothing is sent automatically.
- Legacy issued records stay unnumbered and preview-only. Editing a legacy
  draft adds billing details without changing the underlying draft ID.

### Correct a saved record

Expand the record in **Activity History**, **Expenses** or
**Retainers** and choose **Correct or Reverse**. Adjust the fields or choose
**Reverse entry**, enter a reason, and review the change. A correction restates
the affected periods, including historical reports. Reversal removes the
entry from active totals. This records a bookkeeping correction only.

For a payment matched to a payout, reverse the payout first. This returns
its positive-net receipts to matching. Correct the payment, then match again
with a new reference. To change a payment's invoice or source, reverse it
and enter a new record. Reversed references stay reserved, including for CSV
imports. Reverse all attached payments before voiding an issued invoice.

In **Invoices**, use **Void or Replace Invoice** to void an invoice or create a
replacement draft in the same operation. Check the new draft before issuing it.
Use **Discard Draft** for an unwanted draft. **Activity History** keeps each prior
record, any replacement, the reason and when it changed. Draft edits before
issuance are not versioned. Backups include correction history, which can
contain billing details and notes even after a reversal. Existing exported
documents are not changed or recalled.

### Track expenses and retainer renewals

In **Expenses**, filter by month or category, or search for a note, date,
currency or amount. Totals follow the filters and stay separate by currency.
**New Expense** records one charge. Choose monthly, quarterly or annual
repeats to suggest the next date. **Review Next** lets you check the charge
and attach a fresh receipt before recording it. Changing a charge date leaves
the schedule anchored to the first date. Use **Manage** on the latest charge
to stop repeats. Reversing it can restore the preceding reminder.

Only attach a PDF, JPEG or PNG you intend to keep (4 MiB maximum per file).
The full file and its metadata remain in the unencrypted ledger and private
backups, including correction history after removal or reversal. Encoded
attachments count toward the 32 MiB total. Keep your original receipts.
The shareable summary excludes these attachments.

In **Retainers**, choose a project and review **Terms and renewals**. Renew a
fixed term at its first inactive date. For an ongoing term, choose the date
the new rate takes effect. SoloEdge closes the old term and records its
successor together. **End Retainer** sets the first inactive date. Use
**Correct or Reverse Retainer** for historical errors. Review dates never
trigger automatic charges, invoices or renewals.

### Match platform payouts

For an issued invoice, record either a payment already deposited directly in
the bank or a platform receipt. Enter the receipt's gross amount, optional fee
in the invoice currency, and unique reference. Use the same platform name and
account label for receipts to be bundled together. These are local labels,
independent of the optional API connections in **Import & Backup**.

In **Activity History**, select unsettled receipts from one platform account and
currency. Enter the payout reference, deposit date, and the actual amount and
currency received at the bank. A payout can settle multiple whole receipts.
Compare gross receipts, fees and expected net before **Review Payout**.
A same-currency deposit must equal the net. For a different currency,
the effective rate shows the bank amount divided by net proceeds. It is
for reference only. Recording a payout leaves invoice collections unchanged. Partial payouts against an individual receipt, refunds,
and chargebacks are not part of this workflow. Named profiles use
`~/Library/Application Support/SoloEdge/Profiles/<name>/ledger.soloedge.json`.
The original stays at `~/Library/Application Support/SoloEdge/ledger.soloedge.json`. For this development
build, run only one instance at a time. There is no signed installer or Mac App
Store release.

To check the same persistence flow without launching the UI, build and run
the smoke fixture as two separate processes using a new temporary folder:

```sh
out=$(mktemp -d)
xcrun swiftc -package-name SoloLedgerPrototype -target arm64-apple-macosx15.0 -swift-version 6 -warnings-as-errors \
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
**Invoice ID** shown on an issued invoice. Dates use the accounting time zone.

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
conflicts and invalid rows block the entire import. Manual bank payments use the source
`Manual bank payment` and account `Local entry`. Enter a bank reference or
leave it blank to generate one locally. A different reference with the same
invoice, accounting day and gross amount triggers a possible duplicate warning.
Review the flagged payments before confirming. Remove any repeated payments
from the CSV and preview again. Different dates or amounts can evade this check. CSV import adds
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

### Recover a separate workspace

1. Open **Import & Backup** or use the recovery controls shown when the
   ledger fails to open in a valid workspace. Choose **Browse Backup History**
   and a private folder. This lists its visible `.soloedge.json` files by
   modification date. Use **Preview Backup File** for a renamed JSON file.
2. Preview a trusted file and check the format and record counts. Choose
   **Recover Separate Copy** to write a new unencrypted file beside the
   launch ledger. The original and backup remain in place.
3. Choose **Open Copy** under **Recovered workspaces**. Check the banner,
   time zone and balances. Edits go to that copy. Restarting returns to the
   original location. Select the same copy again to resume your edits.
   Save a separate private backup of your recovered work.

Plain JSON backup history is read on demand. Encrypted backups can run
automatically while a profile is open after you configure **Settings → Backup
& Sync**. Demo copies remain temporary.

### File compatibility and rollback

Ledgers without directory details, expense tracking, billing details or corrections use format 1 for single totals
and format 2 for itemized invoices. Opening a ledger or previewing a backup
does not rewrite it. Early format-1 ledgers with line items remain readable.
Their next explicit save or backup uses at least format 2.

Billing details, invoice numbers and correction history require format 3.
The first save with a category, repeat schedule or attached receipt uses
format 4. GST documents, GST recorded on expenses and embedded invoice logos
require format 5. Saving calculated lines, Navy or Graphite templates, or a recurring
invoice occurrence requires format 6. Corrections retain that history.

In **Clients** or **Projects**, use **New client**, **New project** or **Edit details**.
Client contacts, email addresses, phone numbers and billing addresses are optional.
Projects can have a reference, scope and notes. Saving any of these details requires
format 7. They stay in the profile ledger and its backups, including plaintext copies.
They do not change invoice content. Name-only entries need no upgrade.

The per-ledger limit remains
32 MiB. The combined encrypted vault is limited to 256 MiB.
Keep a separate pre-upgrade backup for rollback. Older builds refuse newer
formats and cannot include changes made since that backup.

Saving billing preferences, project status, dates or budget, client tax or classification
fields, or a vendor or project on an expense uses format 8. These fields travel with
ledger backups and may be present in correction history. Earlier versions cannot open
format 8. Make a private backup before saving new fields. Unsaved entries stay in
memory and do not survive quitting.

All eight formats use decimal strings for money, UUIDs and structured transaction
references for identity, and numeric dates measured in seconds since
2001-01-01 00:00:00 UTC. Documents containing malformed records, unsupported
versions, duplicate identities or invalid settlements are rejected. The
replacement is atomic on the local filesystem, not a guarantee against power
loss. Validation is not proof of who created a backup and cannot detect
all intentional changes. The primary file and plain JSON exports are unencrypted.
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
