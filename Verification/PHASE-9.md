# SoloEdge 0.9 payment imports

## Review a payment

1. Open **Import & Backup → Match Platform Payments**. Choose the platform and use the same account label on every import. Use a label unique to the account or store. A recorded payment includes the platform, account label and transaction reference.
2. Choose a UTF-8 CSV with a header. Confirm the reference, gross, currency, fee and date columns. If the file contains only one currency, choose the fixed currency option. Verify the gross amount before fees. Do not use a deposit or net earnings column.
3. If fees appear as negative amounts, select that option. Only confirm blank fees as zero after checking the original statement. If the export has no fee column, select **No fee** only for actual zero-fee payments. Otherwise supply fees first.
4. Map a status column and select only incoming paid statuses. If the same reference occurs in both included and excluded rows, resolve the conflict in the source report first. A file with no status filter must contain only eligible incoming payments.
5. Match each row manually or accept a suggested invoice. Suggestions use unique outstanding balances in the receipt currency. The invoice picker deducts other selections as you work. Check the **Selected** and **Check** filters before confirming. Filters never remove selections.
6. Check the provider again for refunds, disputes and duplicate sales. Review the final preview before importing. Use **Payouts** separately to record the actual bank deposit and account for differences.

### Sample CSV

```csv
Payment ID,Status,Gross,Fee,Currency,Date
9001,paid,500,2.40,USD,2027-04-06
9002,refunded,50,2.40,USD,2027-04-07
```

Select **paid**. The first record should match a unique open USD 500 invoice issued before April 6, 2027. The second row is excluded. Check that a replay shows the first reference as recorded.

CSV limits are 1 MiB, 1,000 rows, 128 columns and 128 bytes per header. The status picker accepts up to 64 labels of 96 bytes each. Dates support YYYY-MM-DD, DD/MM/YYYY, MM/DD/YYYY, local YYYY-MM-DD HH:mm:ss and ISO 8601 timestamps with a zone. Use a zoned timestamp during an ambiguous local hour.

## Provider coverage

- PayPal, Stripe and Razorpay can read successive pages for the existing manual 30-day request. The combined limits are 1,000 raw rows and 4 MiB. A failed page discards the entire preview. Wise keeps its existing statement flow. Use shorter intervals if limits are exceeded.
- WooCommerce and Freemius support local CSV and JSON files. This build does not send credentials to either service. Request construction and pagination for these two providers are exercised with mock responses only.
- For WooCommerce JSON, use an orders array with payment metadata. Only live WooPayments orders in processing or completed status, without refunds, with a paid date and a same-currency processor fee qualify. If present, processor net plus fee must agree with the order total. Missing fee metadata or other gateways require a verified CSV. Use the gateway transaction ID as the reference.
- For Freemius JSON, use a single product’s payments response. Only native production payments in USD, EUR or GBP with zero VAT and a known gateway fee qualify. Use the payment ID. The gateway fee excludes platform revenue share. Verify the actual payout separately.
- A file only includes what was exported. Check for later reversals and refunds outside the file. A storefront order may describe the same sale as a gateway payment. Use one source per sale. Shared WooCommerce gateway IDs are blocked across intermediary imports. Different IDs, dates, currencies or amounts can defeat duplicate detection. A same-day, same-currency amount in another account prompts review.

## Development checks

Run `swift test -Xswiftc -warnings-as-errors` and `bash Packaging/build-local.sh`. Tests use fixture responses, temporary ledgers and fictional payments. No provider account, Keychain login, cloud account or live ledger is required. VoiceOver and narration checks are excluded by owner direction.

Provider references include [WooCommerce orders](https://developer.woocommerce.com/docs/apis/rest-api/v3/orders/), [WooPayments fee metadata](https://github.com/Automattic/woocommerce-payments/blob/develop/includes/class-wc-payments-order-service.php#L2912-L2931), [Freemius payments](https://freemius.com/help/api/payments/list/), [Stripe balance transactions](https://docs.stripe.com/api/balance_transactions/list), [PayPal transaction search](https://github.com/paypal/paypal-rest-api-specifications/blob/main/openapi/reporting_transactions_v1.json) and [Razorpay payments](https://razorpay.com/docs/api/payments/fetch-all-payments/).

## Local verification

104 tests passed with warnings treated as errors. The packaged Apple Silicon app opened a disposable profile. The sample CSV above produced one eligible payment and one excluded refund. The initial build displayed a blank confirmation sheet. After the sheet was changed to carry its review data, the rebuilt app displayed USD 500 gross and USD 2.40 fee, imported one payment, then showed **Already recorded** with review disabled after quitting, reopening and selecting the same file. The local ZIP passed extraction and code signature checks. Live requests and remote account access were not tested.
