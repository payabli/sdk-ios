# Card-not-present payments on iOS

Take a card or bank account payment that the payer enters, in the SDK's SwiftUI form or in your own UI.
This guide is part of the [Payabli iOS SDK](../../README.md); set up the SDK and its session there first.

> [!IMPORTANT]
> **Notice:** This SDK is in beta. Its public interface can change in ways that aren't backward compatible. See
> [Versioning and support](../../README.md#versioning-and-support).

## Requirements

### Your app

- iOS 16.0 or later as the deployment target. The form runs in the simulator.

### Your account

OAuth2 credentials with a permission for each operation you use:

| Operation | Permission |
|---|---|
| `capture(_:)`, `authorize(_:)`, `captureAuthorizedTransaction(_:)` | `inboundpayments_create` |
| `voidTransaction(_:)` | `inboundpayments_void` |
| `readTransaction(_:)` | `inboundpayments_read` |
| `storeMethod(_:)` | `tokens_create` |

## Before you start

### Choose the form or your own UI

- **The SDK's form** keeps the card number inside SDK-owned state. It isn't written into a text field's
  `text`, an accessibility value or a callback, so your code never handles a card number.
- **Your own UI** passes `PayabliPayInCardData` you collected to the direct API. Your app then handles card
  numbers and security codes, which brings it into scope for PCI DSS.

## Set up

`PayabliPayIn` runs on the session `PayabliSession.initialize` returned. It is `@MainActor`.

```swift
import PayabliSDKCore
import PayabliSDKPayIn

let session = try await PayabliSession.initialize(config: PayabliConfig(
    entryPoint: "your-entry-point",
    environment: .sandbox,
    tokenProvider: { try await fetchPayabliAccessToken() }
))
let payIn = PayabliPayIn(session: session)
```

One `PayabliPayIn` serves every form and call on the session.

## Take a payment

### Use the SDK's form

`PayabliPayInForm` renders a card and bank account form and submits it with the operation you chose. A capture
or an authorization carries the payment it sends, as a `PayabliPayInRequestConfiguration`; a direct call takes a
`PayabliPayInRequest` instead.

```swift
import SwiftUI
import PayabliSDKPayIn

struct CheckoutView: View {
    let payIn: PayabliPayIn

    var body: some View {
        PayabliPayInForm(
            payIn: payIn,
            operation: .capture(PayabliPayInRequestConfiguration(
                paymentDetails: PayabliPayInPaymentDetails(totalAmount: 12.34),
                orderId: order.id // your own reference, to find the payment if its outcome is unknown
            )),
            configuration: PayabliPayInFormConfiguration(),
            onCompleted: { success in
                // Store the identifiers; don't log them.
                switch success {
                case let .payment(result):
                    order.paymentTransId = result.transaction?.paymentTransId
                case let .method(stored):
                    order.storedMethodId = stored.storedMethodId
                }
            },
            onFailed: { error in /* see Outcomes and errors */ },
            onMethodChanged: { method in /* the payer switched method, or the configuration withdrew one */ }
        )
    }
}
```

`onMethodChanged` fires when the payer switches between card and bank account, or the configuration
withdraws the method the payer had chosen. It never fires for the method the form opens with.

To show the form in a sheet, use
`.payabliPayInSheet(isPresented:payIn:operation:configuration:labels:sheetConfiguration:style:onCompleted:onFailed:onMethodChanged:)`.
It renders the same form and takes the same configuration, labels and style.

### Call the API from your own UI

```swift
let result = try await payIn.capture(
    PayabliPayInRequest(
        paymentMethod: .card(.init(data: PayabliPayInCardData(
            cardNumber: "4012000098765439",
            expiryMonth: 12,
            expiryYear: 2030,
            securityCode: "999",
            holderName: "Jane Doe",
            postalCode: "12345"
        ))),
        options: PayabliPayInRequestConfiguration(
            paymentDetails: PayabliPayInPaymentDetails(totalAmount: 12.34),
            orderId: order.id
        )
    )
)
order.paymentTransId = result.transaction?.paymentTransId // store it; don't log it
```

A card's postal code is a US ZIP: five digits, 0-9, checked once leading and trailing whitespace is removed. On a card the app supplies itself, anything else is refused before sending, with `VALIDATION_ERROR`, and a ZIP+4 is refused rather than cut to five digits. The form's postal code fields keep only digits, up to five. A `customerData.billingZip` the app supplies itself is sent as given and is not checked, unless the payer types one into a shown billing postal code field, which replaces it and is checked.

In sandbox, use Payabli's [test cards](https://docs.payabli.com/guides/test-accounts-reference).

### Store a payment method and charge it later

`storeMethod(_:)` saves a card or bank account and returns a `PayabliPayInStoredMethod`. The form does
the same with `.storePaymentMethod(options)`, which sends those options with what the payer entered.
The `storedMethodId` of a stored method is always present. A save the service reports as successful without
naming the method, or whose outcome can't be read, fails with `PayabliPayInError.Undecodable`: `storeMethod(_:)`
throws it and the form passes it to `onFailed`. The method may still have been saved, so read the stored methods
back from your backend before saving again. To charge a saved method, pass
`.stored(.init(method: .card, storedMethodId: id))` as the payment method.

### Authorize, then capture

`authorize(_:)` holds an amount on a card, a stored card or a cloud device without charging it. The form
authorizes a card only. `captureAuthorizedTransaction(_:)` captures that authorization later, and `voidTransaction(_:)`
releases it or voids a transaction that hasn't settled.

### Retry safely

A charge always sends an idempotency key, which the SDK makes and keeps; your app never handles one. Name each
payment with `paymentReference` on the request's options, or leave it unset on a new payment and the SDK names it.
The reference stays on the device. Calling again is a new payment unless you say otherwise.

When a charge ends in `PayabliPayInError.Unsettled`, its outcome is unknown. The error carries the payment's
`paymentReference` and, when the service named one, its `paymentTransId`. Find the transaction first. If you charge
again, set `attempt: .retry` and that `paymentReference` on the options: the SDK sends that payment's key, so the
service refuses a repeat while it still recognises the key. On the form, pass a new operation carrying the same
configuration with `attempt: .retry`. When it refuses one, the charge ends in
`Unsettled` with type `.retryRefused`, which means the earlier attempt reached the service. A refusal that
names an earlier payment matching this one ends with type `.conflict`. `captureAuthorizedTransaction(_:)` and
`voidTransaction(_:)` do this for their transaction without being asked.

Cancelling the task that runs a charge ends the call with a `CancellationError`, whether or not the request was
sent, so treat its outcome as unknown. If your app cancels charges, name each payment with `paymentReference` and
retry under it with `attempt: .retry`. The form reports a cancelled charge to its failure handler
as `PayabliPayInError.Interrupted`, or as `Unsettled` with type `.userCancelled` when it may have been sent.

A retry describes the same payment as the attempt it repeats: the same amount, fee, surcharge, currency (an omitted
one is USD), kind of payment method and, if the first attempt set one, order identifier. A retry that describes
another payment is refused before anything is sent, with type `.retryNotSamePayment`, and the earlier attempt's key
stays for the right retry. A new payment that names a reference whose payment is still unresolved is refused before anything is sent,
with type `.paymentReferenceOpen`. So is any call on a payment another `PayabliPayIn` is still sending, a declared
retry included, and a capture or void of a transaction another one is still capturing or voiding. A blank reference
is refused as invalid input, and so is a retry that names no reference.

On the form, while a payment's outcome is unknown, pass only that attempt's method in `allowedMethods`. The form
then draws no method selector, so the total you show can't move to another method's fee. Pass the full list again
once the outcome is settled.

Every `PayabliPayIn` in your app for the same entry point and environment shares the keys the SDK holds, so a retry
from a `PayabliPayIn` you built again sends the payment's key. The SDK holds a key in memory for a few minutes after
its latest send, and holds at most 16 for each entry point and environment. A retry after that, or after your app
restarts, sends a new key and can charge twice, so a reference you keep is a name and not a guard against a second
charge. Past that point, read the transaction back instead, as
[After your app restarts mid-payment](#after-your-app-restarts-mid-payment) describes.

### After your app restarts mid-payment

The SDK holds a payment's key in memory only. When your app is closed before a capture or authorization returns,
the relaunched app holds no key for that payment, and the SDK doesn't look the payment up for you. Settle it from
your own records:

1. Set your own `orderId` on every capture and authorization, one for each payment and at most 255 characters,
   and store it before you call the SDK. The SDK sends it without spaces at either end, so store it that way too.
2. After a relaunch, for a payment whose outcome your app never received, read the payment back from your backend
   by that `orderId` before paying again:
   [`GET /api/Query/transactions/{entry}?orderId(eq)=<orderId>`](https://docs.payabli.com/developers/api-reference/query/get-list-of-transactions-for-an-entrypoint).
3. Read the `TransStatus` of every record returned, and act on the first case that matches:
   - **Any record is paid**: `1` (captured), or `11` (authorized) after `authorize(_:)`. The payment went through.
     Show it and send nothing.
   - **Any record's outcome isn't known yet**: `10`, `11` after `capture(_:)`, `-1`, `0`, or any other value. Query
     again later, and don't pay.
   - **No record is paid, or there is no record**: every one is `2` or `3` (declined), `5` (voided) or `-2`
     (blocked), or the query returned none. Start a new payment with `attempt: .newPayment`, a new
     `paymentReference` and the same `orderId`.
   - **The query failed**: query again. A failed query never means no record.

Don't set `attempt: .retry` across a relaunch. The SDK no longer holds the key, so it sends a new one, and the
payment can be charged twice if the first attempt went through.

## Outcomes and errors

A returned result means what the call did, which depends on the call:

| Call | A result means | `PayabliPayInError.Refused` means |
|---|---|---|
| `capture(_:)` | The payment was charged | Not charged |
| `authorize(_:)` | An amount is held. Nothing is charged until you capture it | No hold was placed |
| `captureAuthorizedTransaction(_:)` | The held amount was charged | The hold wasn't captured |
| `voidTransaction(_:)` | The transaction was voided | The void was refused. It doesn't mean the original payment wasn't charged |

The outcomes are the ones in the root README's [Handle the outcome](../../README.md#handle-the-outcome). For
`authorize(_:)`, `captureAuthorizedTransaction(_:)` and `voidTransaction(_:)`, read "charged" as "held",
"captured" or "voided":

| Result | Outcome | What to do |
|---|---|---|
| The call returns a `PayabliPayInResult` | Charged, or saved | Store the transaction ID or the stored method ID |
| `PayabliPayInError.Refused`, for example a decline | Not charged | You can retry |
| `PayabliPayInError.ServiceError` | The service failed the call without declining it | Branch on its `type` |
| `PayabliPayInError.InvalidInput`, `.AlreadySubmitting` | Not charged; refused before anything was sent | Fix the value its `field` names, or wait for the running submission |
| A core `PayabliError` whose `type` is `.tokenProviderFailed` | Not charged; your token provider failed | Fix the token provider |
| `PayabliPayInError.Unsettled` | Unknown | Read the transaction back with `readTransaction(_:)` before charging again: pass its `paymentTransId` when it carries one. Otherwise, after `capture(_:)` or `authorize(_:)`, read it back from your backend by your `orderId`, as [After your app restarts mid-payment](#after-your-app-restarts-mid-payment) describes. After `captureAuthorizedTransaction(_:)` or `voidTransaction(_:)`, read back the transaction ID you passed. Then decide whether to call again |
| A core `PayabliError`, such as a validation failure, a refused credential or a rate limit | On a charge, not charged; the service's answer | Branch on its `type` |
| `PayabliPayInError.InvalidInput` or `.Refused` from `storeMethod(_:)` | The method wasn't saved | `InvalidInput` was refused before sending; `Refused` is the service refusing it. A failed status arrives as the core `PayabliError` for that status instead, and a 400 is `.validation` with the service's explanation in `detail` |
| From `storeMethod(_:)` or a form storing a method: `PayabliPayInError.Undecodable`, a core `PayabliError` whose `type` is `.networkError` or `.serverError`, a `CancellationError`, or `PayabliPayInError.Interrupted` from the form | Unknown: the method may have been saved | Read the stored methods back from your backend before saving again |

Catch the family with `catch let error as PayabliPayInError`, or one failure by its type, for example
`catch let error as PayabliPayInError.Unsettled`.

Don't show `error.localizedDescription` to the payer or log it: it names what the service rejected and can
quote what was submitted. Show the payer a message for the error's `category`, and log
`(error as? any PayabliError)?.code`. Check for `Unsettled` first: it keeps its cause's category, so a
retried payment refused for a rate limit or a credential is still one that may have gone through, and its message says so.

## Reference

### Operations

| Operation | What a form submission does |
|---|---|
| `.storePaymentMethod(options)` | Saves the card or bank account as a stored payment method, sent with `options` |
| `.capture(configuration)` | Charges the payment method for the payment `configuration` describes |
| `.authorize(configuration)` | Authorizes a card without capturing it |

### Methods

| Method | What it does |
|---|---|
| `capture(_:)` | Charges a card, bank account, stored payment method, cloud device, check or cash |
| `authorize(_:)` | Authorizes a card, a stored card or a cloud device |
| `captureAuthorizedTransaction(_:)` | Captures an earlier authorization |
| `voidTransaction(_:)` | Voids a transaction that hasn't settled |
| `readTransaction(_:)` | Reads a transaction back and returns its `status`. A failure of type `TRANSACTION_NOT_FOUND` means nothing is visible under that ID yet, which isn't proof no payment was made: read again later rather than charging again |
| `storeMethod(_:)` | Saves a card or bank account and returns its stored ID |

### Form configuration

`PayabliPayInFormConfiguration` chooses what the form shows:

| Parameter | Sets |
|---|---|
| `allowedMethods`, `defaultMethod` | Card, bank account, or both, and which opens first. Pass one method to hide the method selector. For a card-only form, pass `[.card]`. |
| `cardFieldOrder`, `bankFieldOrder`, `cardSections`, `bankSections` | The fields, their order, and their sections |
| `requiredFields`, `options` | Fields the payer must fill, and form options |
| `accountHolderType` | The holder type sent when the form doesn't show that field |
| `labelLayout`, `showsFieldLabels`, `hiddenFieldLabels` | Where labels sit, and whether they show |
| `failureMessagePlacement`, `showsFailureMessage` | Where the form's failure message sits, and whether the form draws it; the marks a failure puts on fields stay |
| `formatting`, `inputSizing`, `cardBrandIconPlacement` | Formatting, field sizes, and the card brand icon |
| `paymentSummary` | The fee, surcharge and total rows |

The wording is separate: the form takes `labels: PayabliPayInFormLabels`. Its
`declinedMessage`, `retryLaterMessage`, `outcomeUnknownMessage` and `otherMessage` replace the payer's
message for their failure category; left nil or blank, the SDK's own message is drawn.

`PayabliPayInFormLabels(fieldPlaceholders:)` sets placeholders per field. `labelLayout: .placeholder` or
`showsFieldLabels: false` hides the visible labels and keeps the accessible ones.

Group fields with `PayabliPayInFieldSection`:

```swift
PayabliPayInFieldSection(
    title: "Card Information",
    fields: [.cardholderName, .cardNumber, .cardExpiration, .cardSecurityCode, .cardPostalCode],
    inputVerticalSpacing: 4,
    inputHorizontalSpacing: 8,
    fieldVerticalSpacings: [.cardNumber: 2, .cardSecurityCode: 2]
)
```

Capture and authorize forms add a summary section with the fee, the surcharge and the total. A form storing a payment method
leaves it out. A summary section with no title is headed "Payment"; an inputs section with no title has no
heading.

### Styling

`PayabliPayInFormStyle`, applied with `.payabliPayInStyle(_:)`, sets:

- the title, subtitle, label, section title, error and submit button text styles;
- the input font, with `input.uiFont` for the UIKit-backed text fields;
- the input text, placeholder, background, focus, border and picker icon colors;
- the layout spacing.

A custom font must be registered by your app: add the files to the app target, list them under
`UIAppFonts` in `Info.plist`, and use `Font.custom(_:size:)` for SwiftUI text and `UIFont(name:size:)`
for the text fields.

### Accessibility

- Touch targets of at least 44 points.
- Accessible labels, including when the visible labels are hidden.
- Secure accessibility values for the card number and CVV, and for the account number while
  `formatting.masksAccountNumber` is on, which is the default. The routing number isn't masked.
- Announcements when card number validation changes.
- Dynamic Type, with paired fields stacked at accessibility sizes.

## Go live

- `.production` and a production entry point, with credentials carrying the permissions in
  [Requirements](#requirements).
- Production card details only. The sandbox test cards don't work in production.
- The transaction ID stored with every order, so any outcome can be reconciled.

## Related docs

- [Payabli iOS SDK](../../README.md): setup, the token endpoint, outcomes and go-live
- [Tap to Pay on iPhone](../PayabliSDKTapToPay/README.md)
- [`Documentation/PayInIntegrationGuide.md`](../../Documentation/PayInIntegrationGuide.md): every
  configuration and styling option, with examples
- [Sample app](../../Example/PayabliDemo/)
- [Pay In API reference](https://docs.payabli.com/developers/api-reference/moneyin/get-details-for-a-processed-transaction)
