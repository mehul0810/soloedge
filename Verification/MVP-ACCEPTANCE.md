# SoloEdge MVP acceptance walkthrough

This is a checklist for a **hands-on review**, not a record of completed GUI
testing. The app and fixtures target Apple Silicon and macOS 15 or later. Use a
clean checkout of the revision you intend to verify and note `git rev-parse HEAD`.
The prototype is not a signed installer or public app release.

## Start a disposable workspace

From the repository root:

```sh
demo=$(bash Verification/prepare-demo.sh)
printf 'Demo files: %s\n' "$demo"
swift run --scratch-path "$demo/build" SoloEdge --demo-ledger-dir "$demo"
```

The script creates a private temporary workspace, seeds it with invented data,
and prints its path. It does not launch the app or look at Application Support.
The last command launches the app **only when you're ready to test**. Stop if
you don't see the **Disposable demo workspace** banner. Do not launch without
`--demo-ledger-dir`, drag in an actual statement, or select the regular SoloEdge
data folder. Use only the generated temporary folders for files created below.
Quit between tests that use different workspace directories; run one instance
at a time.

## Walkthrough

1. **Keyboard and labels.** On macOS, enable Keyboard navigation if Tab skips
   controls. Try Tab and Shift–Tab through the company picker, project picker,
   text fields, date pickers, disclosure controls, and buttons. Activate using
   Space or Return. Use Escape or Cancel to dismiss a preview or file dialog.
   If using VoiceOver, check that the demo banner, controls, amounts and error
   notices are announced meaningfully. Record issues or controls that cannot be
   reached; these interactions still need to be verified in the live app.
2. **Companies, projects and draft validation.** Select Fictional Design Studio
   and Example Site Refresh. Optionally add a second fictional company and
   project, then switch back. Try creating a draft for April 2027 with a zero
   or malformed amount. Expect an error and no extra draft. In the seeded
   project expand the USD 200.30 draft, confirm its two lines, and leave it as a
   draft for the report checks. It should not contribute to billed totals.
3. **CSV preview, direct and platform.** Preview `demo-payments-invalid.csv`.
   The currency mismatch must block the whole import. Cancel, then preview
   `demo-payments.csv`: one direct INR and two platform USD receipts. Cancel once
   and verify no changes, then import and confirm all three. Preview that same
   file again: all three should be marked already recorded and nothing should
   be added. If trying manual bank entry as well, do it in a separate demo
   workspace so the expected totals below stay reproducible.
4. **Bundled platform payout.** In Platform payouts, pick Example Processor ·
   Primary and match both receipts. As an invalid attempt, try USD 296.00 on
   May 1, 2027: it should fail because same-currency net receipts equal USD
   295.00. Use reference `demo-payout`, deposit date May 1, 2027, and the actual
   bank currency/amount INR 24,442.55. The two receipts should leave the
   matching list.
5. **Reports and MRR.** Select a date in April 2027. In Month, INR billed is
   1,250.50, INR collected and deposited are 250.50, expenses are 55.05, and net
   bank cash is INR 195.45. USD billed is 500.00, collected is 300.50, fees are
   5.50, and USD 295.00 remains pending at April close even though it settles
   in May. In the April–June quarter, pending USD is zero and net bank cash is
   INR 24,638.00. In Annual, check April 2027–March 2028 versus January–December
   2027. USD closing MRR stays 100 per month, not the annual USD 1,200 retainer
   total; one-off invoices and deposits don't increase it. Never combine INR
   and USD totals. The app displays one selected period at a time; there is
   no automatic growth result. The automated two-year fixture uses completed
   April–March periods with USD closing MRR of 100 then 125 and unchanged INR
   closing MRR of 5,000. Compare within each currency, not across currencies.
6. **PDF save and cancel.** Open Export PDF Preview on the itemized draft.
   Cancel once and verify no preview file appears. Then save to the temporary
   folder and open the PDF: it should say **Draft — Not Issued**, show the
   fictional client and project, and show both lines and USD 200.30. An issued
   record should say it was recorded as issued and is a preview copy. No email
   or send action is involved.
7. **Shareable summary.** Preview the April report’s shareable summary. Check
   currency groups and amounts, not private names, IDs or notes. Close once
   without sharing. If checking Save or Copy, use a temporary file or a local
   scratch document only; no AI tool is needed.
8. **Backup and restore.** Save a new private backup to the demo folder. Preview
   it in the populated workspace. The record counts should appear but restore
   must be disabled there. Cancel and reopen if checking repeated preview.
   Quit SoloEdge. In the same shell, run
   `empty=$(bash Verification/prepare-demo.sh --empty)` and then
   `swift run --scratch-path "$demo/build" SoloEdge --demo-ledger-dir "$empty"`.
   Check the demo banner, preview the backup from **the first demo folder**, then
   explicitly restore into this never-saved workspace. Quit and reopen the
   empty-workspace command with the same path. The invoice, payout, report
   and retainer should still be present. Do not move or overwrite your normal
   ledger to test restoration.
9. **Failed-open recovery (packaged release gate).** In a separate disposable
   workspace, use a synthetic ledger with an unsupported format and keep its
   starting bytes for comparison. Confirm the app refuses to open it and
   leaves it unchanged. Use a known-good synthetic backup and a distinct,
   empty test workspace; confirm the restored invoice, payout and retainer
   reopen with matching records. Confirm the original and backup are unchanged.
   The storage tests exercise this sequence, but the current app's failed-open
   screen exposes no restore action. The disposable demo launch flag from step
   8 is a developer QA route, not proof of packaged recovery. Verify a
   supported recovery route in the actual distributable before recommending
   it for real ledgers.

Record the tested SHA, macOS version, steps passed, and any failure. A native
compile or command-line smoke does not prove file dialogs, focus, VoiceOver,
or interactive relaunch. Retain or remove only your generated demo folders
after reviewing them, as desired.

## Optional headless demo fixture check

Run this on a newly generated pair of disposable folders, not your own ledger.
It writes the synthetic CSV and settlement, generates a PDF in memory, validates
a shareable summary, and restores the backup to the empty demo. It does not
launch SoloEdge.

```sh
demo=$(bash Verification/prepare-demo.sh)
empty=$(bash Verification/prepare-demo.sh --empty)
xcrun swiftc -target arm64-apple-macosx15.0 -swift-version 6 -warnings-as-errors \
  Sources/LedgerCore/*.swift Verification/DemoAcceptanceSmoke.swift -o "$demo/DemoAcceptanceSmoke"
"$demo/DemoAcceptanceSmoke" "$demo" "$empty"
```
