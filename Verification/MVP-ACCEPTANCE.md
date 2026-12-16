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
The last command opens the profile chooser. Verify **Temporary test folder**,
then select **Existing ledger** for the seeded fixture. Stop if
you don't see the **Disposable demo workspace** banner. Do not launch without
`--demo-ledger-dir`, drag in an actual statement, or select the regular SoloEdge
data folder. Use only the generated temporary folders for files created below.
Quit between tests that use different workspace directories; run one instance
at a time.

## Packaged demo

For a separate test of the extracted local app, quit the source build first.
Run these commands from the repository root.

```sh
app=$(bash Packaging/build-local.sh | tail -n 1)
demo=$(bash Verification/prepare-demo.sh)
test -d "$demo" && test -d "$app" && \
  "$(dirname "$app")/check/SoloEdge.app/Contents/MacOS/SoloEdge" --demo-ledger-dir "$demo"
```

Select **Existing ledger** in the temporary test folder. Check the demo banner.
Use ⌘1 through ⌘9 in Go menu order, then ⌘, for Settings. Check that General
and the toolbar agree on appearance. In Business & Tax, verify that the
Save Changes button stays visible when scrolling and remains disabled until
something changes. Check that Backup & Sync identifies the temporary folder.
Expand More in the sidebar to reach Activity History and Import & Backup.
Change the window width with an invoice selected. Check that the
selected invoice remains reachable, ⌘[ closes it, and switching invoices
keeps unposted amounts separate. Inspect the PDF before saving a draft.
In Reports advance from December to January and back. Check keyboard focus,
contrast and control labels in light and dark appearances and repeat on
the minimum supported macOS version before distribution.

Local signature checks do not establish distribution readiness. Before any
separately approved release, confirm the bundle identifier and build number,
review signing and notarization, validate the final archive on a clean Mac
and exercise backup recovery with disposable data. VoiceOver and narration
checks are excluded by owner direction.

## Local profiles

Use a fresh `--empty` fixture and the temporary launch command above. Check
that an empty name disables creation and a path like `../example` is rejected.
Create Studio, save a fictional client, then switch profiles. Cancel once and
check the client remains. Confirm the switch, reject the duplicate name
`studio`, then create Personal. Verify its clients and recovered copies are
empty. Quit and reopen with the same temporary directory. Select Studio and
confirm its client remains. Check that an existing ledger still opens separately.

## Walkthrough

1. **Keyboard and labels.** On macOS, enable Keyboard navigation if Tab skips
   controls. Try Tab and Shift–Tab through the client list, project list,
   text fields, date pickers, disclosure controls, and buttons. Activate using
   Space or Return. Use Escape or Cancel to dismiss a preview or file dialog.
   Use ⌘F to find Example Site Refresh. Press Return to open Projects.
   Check the demo banner, control labels and focus. VoiceOver checks are
   excluded by owner direction.
2. **Companies, projects and draft validation.** Select Fictional Design Studio
   and Example Site Refresh. Optionally add a second fictional company and
   project, then switch back. Open Invoices and use ⌘N. Enter an amount,
   press Escape, then cancel the discard prompt and verify the amount remains.
   Try creating a draft for April 2027 with a zero
   or malformed amount. Expect an error and no extra draft. In the seeded
   project open the USD 200.30 draft, confirm its two lines, and leave it as a
   draft for the report checks. It should not contribute to billed totals.
3. **CSV preview, direct and platform.** In Import & Backup, preview `demo-payments-invalid.csv`.
   The currency mismatch must block the whole import. Cancel, then preview
   `demo-payments.csv`: one direct INR and two platform USD receipts. Cancel once
   and verify no changes, then import and confirm all three. Preview that same
   file again: all three should be marked already recorded and nothing should
   be added. In Overview, select April 2027 and INR. Open the INR invoice
   from recent activity. Enter 250.50 dated April 3, 2027. Choose Record Bank
   Payment and cancel the duplicate prompt. Check that 1,000 remains outstanding.
   If trying manual bank entry as well, do it in a separate demo
   workspace so the expected totals below stay reproducible.
4. **Bundled platform payout.** In Platform payouts, pick Example Processor ·
   Primary · USD and select both receipts. Check USD 300.50 gross,
   5.50 fees and 295.00 expected net. As an invalid attempt, try USD 296.00 on
   May 1, 2027: it should fail because same-currency net receipts equal USD
   295.00. Use reference `demo-payout`, deposit date May 1, 2027, and the actual
   bank currency/amount INR 24,442.55. Check the effective rate against
   24,442.55 divided by 295. Review and record the payout. The two receipts should leave the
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
   Create a local profile in the temporary test folder. Check the demo banner, preview the backup from **the first demo folder**, then
   explicitly restore into this never-saved workspace. Quit and reopen the
   empty-workspace command with the same path and select that profile. The invoice, payout, report
   and retainer should still be present. Do not move or overwrite your normal
   ledger to test restoration.
9. **Failed-open recovery (packaged release gate).** In a separate disposable
   workspace, use a synthetic ledger with an unsupported format and keep its
   starting bytes for comparison. Confirm the app refuses to open it and
   leaves it unchanged. Use **Browse Backup History** on the failed-open
   screen to locate a known-good synthetic backup. Preview its counts,
   choose **Recover Separate Copy**, then **Open Copy**. Verify the banner
   and restored invoice, payout and retainer. Record a test expense, restart,
   reopen the copy and confirm the edit persisted only there. Compare the
   original and backup bytes. The demo proves development behavior. Verify a
   supported recovery route in the actual distributable before recommending
   it for real ledgers.

Record the tested SHA, macOS version, steps passed, and any failure. A native
compile or command-line smoke does not prove file dialogs, focus, VoiceOver,
or interactive relaunch. Retain or remove only your generated demo folders
after reviewing them, as desired.

## Billing and corrections in a separate fresh demo

1. Find the itemized draft with ⌘F. Edit it, enter fictional seller details
   and terms, save, and verify both lines and the original ID. Check the
   format-3 notice before the first save.
2. Issue as `INV-0001`. Check that the draft cannot be edited. Export the final
   PDF into the demo folder and verify seller, client, dates, amount, terms,
   number and absence of the internal UUID. Cancel a second export.
3. Duplicate the issued invoice. Save the copy, try issuing with `inv-0001`
   and expect a rejection. Discard the copy with a reason.
4. Void the original with a replacement draft. Check that the original number
   remains reserved and the replacement is unbilled. Issue the replacement with
   the next number and reopen the same demo. Search by invoice number.
5. Correct the stationery expense from INR 55.05 to INR 45.05 with a reason.
   Confirm April net cash increases by INR 10. Check both amounts in Activity History.
   Preview a backup and check the correction count.
6. In a separate demo after the bundled payout walkthrough, confirm the matched
   payment cannot be reversed until the payout is reversed. Reverse the payout,
   correct a receipt fee and rematch with a fresh payout reference. Verify bank
   totals and receipt balances after reopening.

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


### Expense tracking and term changes

Use a fresh disposable demo for these checks so the report totals above stay reproducible.

1. Save a private backup. Record INR 125.80 under Hosting on 31 January
   2028 with a monthly repeat and a fictional PDF. Check the format 4
   notice before saving. Filter by Hosting and January and verify the total.
2. Review the 29 February suggestion. Cancel and verify no new expense.
   Record it once without a file. Check that March returns to the 31st.
   Stop the schedule via Manage and check both charges remain in history.
3. Reverse the January charge with a reason. Save and preview a backup.
   Confirm one attachment remains. Restore into an empty demo and verify
   the original PDF can be saved from correction history to a new file.
4. Add an ongoing monthly INR 10,000 retainer to a separate demo project.
   Renew at INR 12,000 from the first of the following month. Check both
   months' closing MRR and the boundary between the two terms. End the new
   term on the first of the third month and verify its MRR contribution stops.

### Advanced reports

After the April demo import, choose April 2027 in Reports. In INR, expand
the 1–30 day band and check the open amount of 1,000. In Clients, verify
1,250.50 billed and 250.50 collected. In Monthly cash flow, check 250.50
deposited, 55.05 spent and 195.45 net. Switch to USD and confirm the two
processor receipts count toward collections without a USD bank deposit.

### Dashboard and invoice navigation

1. After importing the demo payments, use ⌘F to search for a payment reference.
   Verify its invoice context, select a result with the arrow keys and press Return.
2. In Invoices, filter by Draft, switch to All and search for the formatted
   amount of an issued invoice. Open it and use ⌘[ to check the filter remains.
3. Open a partially paid invoice and choose Use Balance. Record a small
   fictional expense with ⇧⌘E. Check the invoice and payment amount remain
   visible and the payment has not been posted.
4. In a separate demo, make a second client and project. Start a new draft
   with ⌘N, switch projects and check that the saved invoice belongs to the
   chosen client. Check the counts in Clients.
