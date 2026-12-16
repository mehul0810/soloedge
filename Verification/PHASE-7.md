# SoloEdge 0.7 local setup and recovery

## Before your first save

Keep a private copy of your original ledger using **Import & Backup → Save New
Private Backup**. This single-ledger JSON file is readable without a key. Keep
it away from shared folders. Opening profiles does not migrate them. The first
save with GST fields, GST included in an expense or a frozen invoice logo
requires format 5. Older versions cannot open those files. Rolling back to
a pre-upgrade copy excludes subsequent changes.

## Business and invoices

With a profile open, press ⌘, and choose **Business & Tax**. Set the legal
name, address, series, invoice currency, payment terms and optional Indian
registration details. The PAN stays in profile settings. A selected PNG or
JPEG becomes a small PNG logo. New drafts copy the defaults. Issued PDFs
use the saved details, so changing a logo or seller later leaves older
documents unchanged. Choose **Save Changes** before switching profiles.

For a service invoice, use ⌘N and select **Apply GST rules for services**.
Enter line values before tax, one SAC and one rate for the document. Supply
the client address, place of supply, rate and applicable tax treatment. The
app checks the GSTIN pattern locally. It cannot check registration status.
The supplier GSTIN prefix and the place code control the domestic split.
Confirm special cases with your accountant. Use INR except for eligible LUT
exports. The editor offers exempt, reverse-charge, LUT and IGST export
treatments. It cannot determine eligibility, special jurisdictions, mixed
rates, FX conversion or legal requirements for signing or e-invoicing.

Issued GST invoices support separate numbered credit and debit notes. Check
the effective date and reason before saving. A credit cannot exceed the
unpaid balance. Reverse or correct any affected receipts before proceeding.
Tax serials use up to 16 letters, digits, slashes and hyphens and start with
a letter or digit. Numbers stay reserved across years, notes and voids.

Use **Reports → GST worksheets** to review monthly outward figures and export
GSTR-1 detail and GSTR-3B summary CSVs. The expense input accepts GST already
included in the INR total. It never adds it a second time. Review recorded
GST separately from input tax credit eligibility. The worksheets are local
preparation aids and exclude tax filing, IRN registration, refunds and
input-credit calculations.

## One encrypted file per recovery point

1. In **Settings → Backup & Sync**, choose **Set Up Backup**. Create a private
   SoloEdge folder in iCloud Drive, Google Drive for desktop or a local volume.
   Optionally choose a second independent folder. Avoid placing one provider's
   sync folder inside another. Keep the working ledger local.
2. Save the 44-character recovery key somewhere independent of this Mac and the
   sync folders. A device-local Keychain copy supports subsequent backups.
   Keep previous keys for older backups after rotating. SoloEdge cannot reset
   the encryption on existing snapshots.
3. Enable automatic backup if wanted. **Save and Back Up** creates an encrypted
   file at each destination. **Back Up Now** makes another recovery point.
   Automatic checks run once a minute while a regular profile is open and
   skip unchanged data within a session. Use manual backup before quitting
   after important edits. No background daemon is installed.
4. Confirm **Verified locally** in the app, then check the sync provider's
   upload status in Finder. Test downloading the file on another device.
   A successful local write does not demonstrate remote durability.
5. **History** marks recommended snapshots for 30 days, 12 weeks and 12
   months with activity. Other snapshots remain available. Review files in
   Finder before cleaning up. Cloud deletions may propagate to other Macs.

Each AES-GCM encrypted file covers all current profiles, the legacy ledger,
recovered copies, attached receipts, correction history, business settings,
saved provider labels, accounting zone, fiscal start and selected invoice
view preferences. Profile names and file contents are inside the encrypted
envelope. The filename reveals when the snapshot was created. Independent
PDF and CSV exports, source images, unsubmitted forms, secrets, folder
permissions and device configuration are excluded. Off-device protection
depends on your selected provider completing its upload. The live ledger
and profile settings remain readable to your macOS account.

The combined limit is 256 MiB with up to 32 MiB per ledger. Check current usage
in **Import & Backup**. A malformed or unreadable profile, including a damaged
recovered copy, can prevent the combined backup. Keep earlier snapshots and
export healthy ledgers separately while investigating.

## Restore on another Mac

Install a compatible SoloEdge version and download the snapshot locally.
At the profile chooser, select **Restore Encrypted Backup**, select the file,
enter the key and verify it. Check the creation date and select all or some
profiles. Restoring creates new profiles, adding suffixes on name collisions.
A failure may leave completed new profiles. Check the list before retrying.

Optionally restore shared reporting and invoice preferences. The restored
calendar affects every profile on this Mac. Check invoice totals, receipts
and accounting dates after opening. Reconnect provider credentials and choose
backup folders separately. An existing automatic plan on this Mac includes
restored and future profiles. Pause it beforehand if necessary.

## Payment reconciliation

Open **Import & Backup → Match Platform Payments**. Select a provider, use a
consistent account label and choose either a normalized CSV or a manual API
request. API mode is unavailable in temporary and recovered-file sessions.
Saved logins are optional and local to Keychain. Removing a login in SoloEdge
does not revoke it at the provider. Never paste credentials into account labels.

| Provider | Input | Accepted candidates |
| --- | --- | --- |
| PayPal | Current reporting bearer token | Supported successful incoming sales, with transaction ID and event code |
| Stripe | Restricted live key | Available charge or payment balance entries, without FX |
| Razorpay | Live key ID and secret | Captured domestic INR payments with known fees and no refunds |
| Wise | Eligible business token and profile, balance and currency | Fee-free credits identified as deposits with a sender |

SoloEdge makes report requests only. A provider may grant a credential
broader powers, so use the narrowest available access. Check the displayed
host before confirming. Enter a period of up to 30 days. Shorten the range
if the provider returns a full page or indicates more results. PayPal token
renewal is manual. For Indian Wise accounts use a statement when balance
statement access is unavailable.

Convert incoming receipts to the following UTF-8 CSV layout for manual import.
The receipt amount is gross. Enter a positive fee or leave that column empty.

```csv
reference,gross,fee,currency,received_on
EXAMPLE-1,1180,18,INR,2026-04-10
```

Check suggestions against the original statement, especially deposits,
refunds and transfers. Matches require a unique unpaid invoice with the same
currency and amount. You can manually match a partial receipt. Review the
preview before recording. Use the same references for CSV and API imports.
When reconciling a deposit under **Payouts**, enter the actual deposit amount,
currency and date. Same-currency suggestions check a single receipt, a pair
or the full eligible account group after fees. Check each reference. A
cross-currency payout always requires manual confirmation of the bank amount.
There is no unattended posting, account polling or transfer of funds.

## Developer checks

Run `swift test` and `bash Packaging/build-local.sh`. For an isolated UI
workspace use the [acceptance walkthrough](MVP-ACCEPTANCE.md). In temporary
mode vault setup uses a transient key and manual writes only. For the
two-destination controller test, on a SwiftPM build producing libLedgerCore.a
in the products folder, run

```sh
out=$(mktemp -d)
bin=$(swift build --show-bin-path)
xcrun swiftc -target arm64-apple-macosx15.0 -swift-version 6 -warnings-as-errors \
    -I "$bin" -L "$bin" -lLedgerCore Sources/SoloEdgeApp/BackupController.swift \
    Verification/BackupControllerSmoke.swift -o "$out/backup-smoke"
"$out/backup-smoke"
```

Test provider access and cloud restore with separately authorized accounts
before relying on them. VoiceOver and narration checks are excluded by owner
direction.
