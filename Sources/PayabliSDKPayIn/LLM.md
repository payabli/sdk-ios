# PayabliSDKPayIn LLM Guide

This file is the canonical local guide for generating code, examples, and
documentation against `PayabliSDKPayIn`.

Use this guide when answering questions about the PayIn payment flow component.
Prefer the symbols and patterns below over older component names.

## Module Identity

`PayabliSDKPayIn` is the unified iOS PayIn component for:

- storing card or bank account payment methods
- capturing a MoneyIn transaction
- authorizing a card, stored card, or cloud-device transaction
- capturing a previously authorized transaction by transaction ID

It was built to give iOS integrators one native PayIn surface for the common
payment lifecycle instead of asking them to wire together separate
payment-method and payment-capture components. The component centralizes mobile
access-token handling, hosted sensitive-field collection, transaction request
construction, result handling, and SwiftUI presentation
customization.

When summarizing the component, describe the overall capabilities as:

- Hosted SwiftUI payment forms for inline and sheet presentation.
- Direct async APIs for advanced integrations and server-controlled workflows.
- Card and bank account token storage through Token Storage.
- MoneyIn capture for card, bank account, stored method, cloud device, check, and cash
  payments through the direct API.
- Hosted capture for SDK-collected card or bank account payment details.
- Authorization of a card, stored card, or cloud device, and follow-up capture
  of a prior authorization.
- Configurable fields, sections, labels, placeholders, the account holder type,
  payment summary rows, validation, and visual styling.
- A security model that lets hosted-form integrations avoid host-app access to
  clear PAN while keeping direct APIs available for PCI-ready hosts.
- Stable accessibility identifiers, Dynamic Type support,
  and unified stored-method or transaction results.

Import:

```swift
import PayabliSDKCore
import PayabliSDKPayIn
```

`PayabliSDKPayIn` does not re-export Core, and `PayabliError`,
`PayabliErrorType` and `PayabliEnvironment` live there.

Swift package product:

```swift
.product(name: "PayabliSDKPayIn", package: "sdk-ios")
```

Do not suggest these removed products:

- `PayabliSDKPaymentMethod`
- `PayabliSDKPaymentCapture`

Core public types are prefixed with `PayabliPayIn`.

## Authentication Rules

Every operation runs on the one session the process starts, which holds the credential and the
transport that sends it. Start it once with `initialize`, which is `async throws`:

```swift
let session = try await PayabliSession.initialize(config: try PayabliConfig(
    entryPoint: entryPoint,
    environment: .sandbox,
    tokenProvider: { try await backend.fetchPayInAccessToken() }
))
let component = PayabliPayIn(session: session)
```

Never construct a `PayabliSession` directly; its initializer is not public.

Never generate capture or authorize code that manually adds a `requestToken`
header, or that passes a token to the component. The session's holder calls
`PayabliConfig.tokenProvider` when it needs one and attaches the bearer itself.

There is no initializer that accepts a token. Generate the session form above.

## Security Model

There are two integration modes with different PCI implications.

Hosted SwiftUI view or sheet:

- Recommended when the integrator must avoid host-app access to clear PAN.
- The SDK owns the sensitive form state.
- Full PAN, CVV, account number, routing number, access tokens, and
  customer contact details are not exposed in result models, accessibility
  values, UIKit text storage, or callbacks.
- The view uses `.privacySensitive()`.

Direct async APIs:

- PCI-sensitive because the host app creates `PayabliPayInCardData`
  or `PayabliPayInBankAccountData`.
- Use only when the host app is prepared to handle clear card or bank data.
- Do not describe direct APIs as PAN-isolating.

`PayabliTransport` is `package`, so a host app cannot supply one and sample code
cannot show it being supplied.

## Operations

`PayabliPayInOperation`, which the form takes as `operation:`:

| Value | Hosted form behavior | Direct API |
| --- | --- | --- |
| `.storePaymentMethod(options)` | Collects card or bank account and calls token storage with `options`. `options` defaults to empty. | `storeMethod(_:)` |
| `.capture(configuration)` | Collects card or bank account and sends a MoneyIn getpaid request built from `configuration`. | `capture(_:)` supports card, bank account, stored method, cloud, check, and cash. |
| `.authorize(configuration)` | Collects card only and sends a MoneyIn authorize request built from `configuration`. | `authorize(_:)` accepts card, stored card, and cloud. |

`captureAuthorizedTransaction(_:)` is a separate direct API for a prior
authorization. It does not render as a hosted form mode.

`voidTransaction(_:)` is a separate direct API that reverses a transaction,
releasing an authorization's hold or undoing a capture that has not settled. It
does not render as a hosted form mode, and it takes the transaction and nothing
else: the route carries the identifier in its path, so there is no partial void.
Which transactions can still be reversed is the service's to decide; a state it
will not reverse arrives as the refusal it sent, carrying its own reason. A void
answers `A0003` and calls itself canceled, where a capture answers `A0000`.

Authorize guidance:

- The direct API authorizes a card, a stored card (`method: .card`), or a
  cloud device with its `device` set.
- Do not generate bank account, stored bank account, check, or cash authorize requests.
- The hosted authorize form collects a card only.

## Component Initializers And State

The public initializer:

```swift
PayabliPayIn(session: PayabliSession)
```

Public state:

- `isSubmitting`: true while one submission is active.
- `lastResult`: last stored-method or transaction result. A reversal is not
  published here: `voidTransaction(_:)` returns its result to its caller and
  leaves this as the last submission left it.
- `lastStoredPaymentMethod`: convenience accessor for stored-method results.

Configuration methods:

- `configure(config:)`: keeps the flow on the session it was built on, when that session is installed and
  `config` matches it. Otherwise nothing is applied and later submissions fail with `invalidConfiguration`;
  a flow for a newly installed session is built on that session.
- `configure(config:theme:)`; theme is accepted for component uniformity.

## Hosted SwiftUI View

Inline form:

```swift
PayabliPayInForm(
    payIn: paymentFlow,
    operation: .capture(payment),
    configuration: configuration,
    labels: labels,
    style: style,
    onCompleted: { success in
        switch success {
        case let .payment(result):
            paymentTransId = result.transaction?.paymentTransId
        case let .method(stored):
            // A stored-method id is a token: keep it, do not log it.
            storedMethodId = stored.storedMethodId
            storedMethodType = stored.method
        }
    },
    onFailed: { error in
        // The form has already shown the payer a message. Keep the code; don't show
        // or log the description, which can quote what was submitted.
        errorCode = (error as? any PayabliError)?.code
    },
    onMethodChanged: { method in
        // The payer switched method, or the configuration withdrew the chosen one.
        // Never called for the method the form opens with.
    }
)
```

Sheet:

```swift
.payabliPayInSheet(
    isPresented: $isPresented,
    payIn: paymentFlow,
    operation: .capture(payment),
    configuration: configuration,
    labels: labels,
    sheetConfiguration: PayabliPayInSheetConfiguration(
        title: "Payment",
        subtitle: "Review and submit"
    ),
    style: style,
    onCompleted: { success in
        switch success {
        case let .payment(result):
            outcome = result.code
        case .method:
            outcome = "stored"
        }
    },
    onFailed: { error in
        // The form has already shown the payer a message. Keep the code; don't show
        // or log the description, which can quote what was submitted.
        errorCode = (error as? any PayabliError)?.code
    },
    onMethodChanged: { _ in }
)
```

## Direct Store APIs

```swift
let storedCard = try await paymentFlow.storeMethod(PayabliPayInStoreRequest(
    instrument: .card(PayabliPayInCardData(
        cardNumber: "4111111111111111",
        expiryMonth: 2,
        expiryYear: 2028,
        securityCode: "123",
        holderName: "Jane Doe",
        postalCode: "33139"
    )),
    options: PayabliPayInStoreOptions(
        createAnonymous: false,
        forceCustomerCreation: true,
        source: "ios-sdk"
    )
))
```

```swift
let storedBankAccount = try await paymentFlow.storeMethod(PayabliPayInStoreRequest(
    instrument: .bankAccount(PayabliPayInBankAccountData(
        accountNumber: "111111111111",
        routingNumber: "123456780",
        accountType: .checking,
        holderName: "Jane Doe",
        holderType: .personal,
        secCode: .web
    )),
    options: PayabliPayInStoreOptions()
))
```

`PayabliPayInCardData` fields:

| Field | Notes |
| --- | --- |
| `cardNumber` | Full PAN. Direct API only; PCI-sensitive. Digits are normalized before request. |
| `expiryMonth` | `1` to `12`. |
| `expiryYear` | Four digits, `2099` at the latest. An expiry before the current month is refused before sending, with `VALIDATION_ERROR`. |
| `securityCode` | Required. Direct API only; PCI-sensitive. |
| `holderName` | Required. |
| `postalCode` | Postal code for card billing. A US ZIP: five digits, 0-9, checked once leading and trailing whitespace is removed. On a card the app supplies itself, anything else is refused before sending, with `VALIDATION_ERROR`; a ZIP+4 is refused, not cut. A `customerData.billingZip` the app supplies itself is sent as given and is not checked, unless the payer types one into a shown billing postal code field, which replaces it and is checked. Default label is `Postal code`. |

`PayabliPayInBankAccountData` fields:

| Field | Notes |
| --- | --- |
| `accountNumber` | Required. Direct API only; sensitive. |
| `routingNumber` | Required routing number; checksum validation enabled by default. |
| `accountType` | `.checking` or `.savings`; raw values are `Checking` and `Savings`. |
| `holderName` | Required account holder name. |
| `holderType` | Optional `.personal` or `.business`. |
| `secCode` | Optional; `WEB` is sent when none is given. Values: `.ppd`, `.web`, `.tel`, `.ccd`, `.boc`. |

`cardNumber`, `securityCode` and `accountNumber` are passed as `String` and copied into buffers the SDK overwrites once each request is written. They can be set, and never read back from the value.

`PayabliPayInStoreOptions` is what a store request carries besides the
instrument, and what a form's `.storePaymentMethod(options)` sends. The form
configuration carries none. It carries no idempotency key: a repeat is not
recognizable on the store route, so a key sent there is read by nothing.

| Field | Meaning |
| --- | --- |
| `achValidation` | Verifies a bank account before it is stored. On the store route this flag is the only way the check is requested. |
| `createAnonymous` | Whether to create an anonymous stored method. |
| `forceCustomerCreation` | Applies only when the payer can't be matched to an existing customer: `true` creates a new customer record each time. No effect when the payer is identified. |
| `temporary` | Whether the stored method is temporary. |
| `customerData` | `PayabliPayInCustomerData` merged into storage request. |
| `vendorData` | Optional `PayabliPayInVendorData`. |
| `fallbackAuth` | Optional fallback authorization flag. |
| `fallbackAuthAmount` | Optional fallback authorization amount in the endpoint's expected units. |
| `methodDescription` | Description stored with the method. |
| `source` | Source string for tracking integrations. |
| `subdomain` | Optional subdomain query value. |
| `validation` | Client-side validation toggles. Defaults to `.default`. |

## Direct Capture And Authorize APIs

`PayabliPayInPaymentDetails`:

| Field | Notes |
| --- | --- |
| `totalAmount` | Required. The amount charged, including any surcharge sent. Must be greater than 0. |
| `serviceFee` | Optional. Must not be negative. Currency JSON is normalized to two decimals such as `0.10`. |
| `surchargeFee` | Optional. Already included in `totalAmount`. Must not be negative. Currency JSON is normalized to two decimals such as `0.30`. |
| `currency` | Optional `PayabliCurrency`, for example `.usd`. When omitted, the payment is sent in USD. |
| `checkNumber` | Optional for check flows. |
| `checkUniqueId` | Optional for check flows. |

`PayabliPayInRequestConfiguration` fields used by hosted capture and
authorize forms:

| Field | Notes |
| --- | --- |
| `paymentDetails` | Required amount/fee/currency details. |
| `accountId` | Optional account identifier. |
| `customerData` | Customer data merged with the form's customer fields. |
| `ipAddress` | Optional customer IP address. |
| `orderDescription` | Optional order description. |
| `orderId` | Optional merchant order ID. |
| `source` | Optional integration source string. |
| `subdomain` | Optional subdomain query value. |
| `subscriptionId` | Optional subscription ID. |
| `paymentReference` | Optional. Your app's own name for the payment, kept on the device and never sent. Left unset on a new payment, the SDK names the payment and returns the name on `PayabliPayInError.Unsettled`. A call your app cancels throws `CancellationError`, whose outcome is unknown and which carries no name, so an app that cancels charges names each payment. A blank one is refused with `PayabliPayInError.InvalidInput`, field `paymentReference`, reason "The paymentReference cannot be blank.". The SDK makes and keeps every idempotency key; the app never sets one. |
| `attempt` | `.newPayment` by default, which sends a new key. `.retry` after `Unsettled`, naming the same `paymentReference`, sends that payment's held key, so the service refuses a repeat; a refused retry ends in `Unsettled` with type `.retryRefused`. A retry must describe the same payment (amount, fee, surcharge, currency with an omitted one read as USD, kind of method, and the order ID if the first attempt set one), or it is refused unsent with `.retryNotSamePayment` and the key stays. A retry that names no `paymentReference` is refused unsent with `InvalidInput`, field `paymentReference`; a retry naming a reference with nothing held sends a new key. A new payment naming a reference whose payment is still unresolved is refused unsent with `.paymentReferenceOpen`, as is any call, a retry included, on a payment or transaction another `PayabliPayIn` is still sending. Every `PayabliPayIn` for the same entry point and environment shares the held keys. |
| `achValidation` | Verifies a bank account before it is debited. `true` adds the check to any the merchant's account already applies, and never turns one off. A failed check is a decline. |
| `forceCustomerCreation` | Applies only when the payer can't be matched to an existing customer: `true` creates a new customer record each time. No effect when the payer is identified. |
| `validation` | Client validation toggles. |

Direct request:

```swift
let request = PayabliPayInRequest(
    paymentMethod: .card(PayabliPayInPaymentMethod.Card(data: cardData)),
    options: PayabliPayInRequestConfiguration(
        paymentDetails: PayabliPayInPaymentDetails(
            totalAmount: 1.00,
            serviceFee: 0.10,
            currency: .usd
        ),
        orderDescription: "iOS checkout",
        source: "ios-sdk"
    )
)

let captured = try await paymentFlow.capture(request)
```

Payment method cases for direct capture:

| Case | Fields |
| --- | --- |
| `.card(PayabliPayInPaymentMethod.Card)` | `data`, `initiator` default `payor`, optional `saveIfSuccess`. |
| `.bankAccount(PayabliPayInPaymentMethod.BankAccount)` | `data`. |
| `.stored(PayabliPayInPaymentMethod.Stored)` | `method` (`.card`, `.bankAccount`), `storedMethodId`. |
| `.cloudDevice(PayabliPayInPaymentMethod.CloudDevice)` | `device`, optional `saveIfSuccess`. |
| `.check(PayabliPayInPaymentMethod.Check)` | `holderName`. |
| `.cash` | No additional fields. |

Direct authorize:

```swift
let authorized = try await paymentFlow.authorize(PayabliPayInRequest(
    paymentMethod: .card(PayabliPayInPaymentMethod.Card(data: cardData)),
    options: PayabliPayInRequestConfiguration(
        paymentDetails: PayabliPayInPaymentDetails(totalAmount: 1.00)
    )
))
```

Capture prior authorization:

```swift
let captured = try await paymentFlow.captureAuthorizedTransaction(
    PayabliPayInAuthorizedRequest(
        transId: "authorized-transaction-id",
        paymentDetails: PayabliPayInPaymentDetails(
            totalAmount: 1.00,
            serviceFee: 0.10,
            currency: .usd
        )
    )
)
```

## Form Configuration Reference

`PayabliPayInFormConfiguration` controls method availability, field
layout, labels, placeholders, the holder type, validation, and payment summary
display.

| Field | Default | Purpose |
| --- | --- | --- |
| `allowedMethods` | `[.card, .bankAccount]` | Which hosted methods can be selected. Authorize is normalized to card only. |
| `defaultMethod` | `.card` | Initial selected method when it is included in `allowedMethods`. |
| `cardFieldOrder` | cardholder, number, expiration, CVV, postal code | Legacy flat field order for card. Used when custom sections are not supplied. |
| `bankFieldOrder` | holder, routing, account, account type, holder type | Legacy flat field order for the bank account. The form never asks for a SEC code and sends `WEB`. |
| `cardSections` | card fields, then an untitled summary | Section grouping for card UI. Section titles are configurable; an untitled summary is headed "Payment". |
| `bankSections` | bank account fields, then an untitled summary | Section grouping for the bank account form. Section titles are configurable; an untitled summary is headed "Payment". |
| `accountHolderType` | nil | The holder type sent when the form doesn't show `.accountHolderType`. When it does, the payer's choice is sent. |
| `options` | empty options | Token-storage options for hosted store-payment-method submissions. |
| `labelLayout` | `.external` | High-level label mode: `.external` or `.placeholder`. |
| `showsFieldLabels` | follows `labelLayout` | Global visible-label switch. Set false for placeholder-only UI. |
| `hiddenFieldLabels` | empty set | Hide labels for specific fields while preserving accessibility labels. |
| `formatting` | card spaces on, `/`, account number masking on | Input formatting behavior. |
| `inputSizing` | 52pt high, 14pt padding | Default and per-field input size. Height is clamped to accessibility minimum. |
| `cardBrandIconPlacement` | `.trailing` | `.leading`, `.trailing`, or `.hidden`. |
| `failureMessagePlacement` | `.aboveSubmitButton` | `.top` or `.aboveSubmitButton`. |
| `showsFailureMessage` | `true` | Whether the form draws its failure message. The marks a failure puts on fields stay, and the failure still reaches the host. |
| `requiredFields` | amount always required | Optional fields that should be required when visible. |
| `paymentSummary` | fee/total defaults | Read-only Fee, Surcharge and Total rows for capture/authorize. |

All `PayabliPayInField` values:

| Field | Default label | Category |
| --- | --- | --- |
| `.cardholderName` | Name on card | Card |
| `.cardNumber` | Card number | Card |
| `.cardExpiration` | Expiration | Card |
| `.cardSecurityCode` | CVV | Card |
| `.cardPostalCode` | Postal code | Card; a five-digit ZIP, see below |
| `.accountHolder` | Account holder | Bank account |
| `.routingNumber` | Routing number | Bank account |
| `.accountNumber` | Account number | Bank account |
| `.accountType` | Account type | Bank account |
| `.accountHolderType` | Holder type | Bank account |
| `.firstName` | First name | Customer |
| `.lastName` | Last name | Customer |
| `.customerNumber` | Customer number | Customer |
| `.billingEmail` | Billing email | Customer |
| `.billingPostalCode` | Billing postal code | Customer; a five-digit ZIP, see below |
| `.amount` | Amount | Payment summary, drawing no row |
| `.serviceFee` | Fee | Payment summary |
| `.surchargeFee` | Surcharge | Payment summary |

The two postal code fields take a US ZIP, five digits, 0-9: they are on a number pad and keep only digits, up to five. A field holding something other than five digits shows "Enter 5 digits" under it and keeps the submit button disabled; a blank field shows no message. A `customerData.billingZip` the app supplies itself is sent as given and is not checked, unless the payer types one into a shown billing postal code field, which replaces it and is checked.

`PayabliPayInFieldSection`:

| Field | Purpose |
| --- | --- |
| `id` | Optional stable ID; defaults to title or joined field names. |
| `title` | Optional section title. Section names are configurable. |
| `titleStyle` | Optional per-section `PayabliPayInTextStyle`, overriding the global section title style for that section. |
| `fields` | Ordered fields in the section. Required fields and payment summary fields are appended if missing. |
| `inputVerticalSpacing` | Vertical spacing between fields in this section. Overrides global layout spacing. |
| `inputHorizontalSpacing` | Horizontal spacing for paired fields in this section. Overrides global paired spacing. |
| `fieldVerticalSpacings` | Per-field spacing after a field. Use for tight card rows or extra breathing room. |
| `style` | `.inputs` by default. `.summary` marks where the operation's amounts are drawn, and under what title. Of several, the last listed is drawn. |

Example section setup:

```swift
let configuration = PayabliPayInFormConfiguration(
    cardSections: [
        PayabliPayInFieldSection(
            title: "Card Information",
            fields: [.cardholderName, .cardNumber, .cardExpiration, .cardSecurityCode, .cardPostalCode],
            inputVerticalSpacing: 4,
            inputHorizontalSpacing: 8,
            fieldVerticalSpacings: [.cardNumber: 2]
        ),
        PayabliPayInFieldSection(
            title: "Customer Information",
            fields: [.firstName, .lastName, .billingEmail, .billingPostalCode]
        )
    ]
)
```

## Labels And Placeholders

`PayabliPayInFormLabels`:

| Field | Default | Purpose |
| --- | --- | --- |
| `title` | `nil` | Form header title. `nil` or blank draws none. |
| `subtitle` | nil | Optional form header subtitle. |
| `submitButton` | `nil` | Submit button text. `nil` or blank names the operation: "Pay", "Authorize" or "Save". While a submission runs it reads "Paying…", "Authorizing…" or "Saving…" whatever this holds. |
| `fieldLabels` | `defaultFieldLabels` | Visible and accessibility labels per field. |
| `fieldPlaceholders` | empty | Placeholder text per field. |
| `total` | nil (`Total`) | Label on the payment summary's Total row. |
| `declinedMessage` | `nil` | The payer's message for a declined submission; `nil` or blank reads the SDK's own. |
| `retryLaterMessage` | `nil` | The payer's message when the same submission may work later; `nil` or blank reads the SDK's own. |
| `outcomeUnknownMessage` | `nil` | The payer's message when a submission may have gone through; `nil` or blank reads the SDK's own. |
| `otherMessage` | `nil` | The payer's message for every failure category but the three named ones; `nil` or blank reads the SDK's own. |

Visual labels can be hidden globally or per field. Accessibility labels are
still derived from `fieldLabels`.

Placeholder-only example:

```swift
let placeholderFields: [PayabliPayInField] = [
    .cardholderName, .cardNumber, .cardExpiration, .cardSecurityCode, .cardPostalCode,
    .firstName, .lastName, .billingEmail, .billingPostalCode
]

let labels = PayabliPayInFormLabels(
    title: "Payment",
    submitButton: "Submit Payment",
    fieldPlaceholders: Dictionary(uniqueKeysWithValues: placeholderFields.map {
        ($0, PayabliPayInFormLabels.defaultFieldLabels[$0] ?? $0.rawValue)
    })
)

let configuration = PayabliPayInFormConfiguration(
    labelLayout: .placeholder,
    showsFieldLabels: false,
    hiddenFieldLabels: Set(placeholderFields)
)
```

Use `Postal code` for postal-code user-facing copy unless an integrator
intentionally overrides the label.

## Formatting And Sizing

`PayabliPayInFormatting`:

| Field | Default | Purpose |
| --- | --- | --- |
| `insertsCardNumberSpaces` | true | Formats card number groups visually. |
| `expirationSeparator` | `/` | Separator used in expiration entry. Empty strings resolve to `/`. |
| `masksAccountNumber` | true | Masks account number entry in the hosted field. |

`PayabliPayInInputSizing`:

| Field | Purpose |
| --- | --- |
| `defaultSize` | Default `PayabliPayInInputSize`. |
| `fieldSizes` | Per-field sizing overrides. |

`PayabliPayInInputSize`:

| Field | Default | Purpose |
| --- | --- | --- |
| `width` | nil | Optional fixed width. |
| `height` | 52 | Input height, clamped to the accessibility minimum touch target. |
| `horizontalPadding` | 14 | Horizontal text padding, clamped to zero or greater. |

## Payment Summary

Capture and authorize hosted forms display read-only payment summary rows before
submit: Fee and Surcharge when sent as something other than zero, and Total
whenever it is not zero, each the figure supplied. The last `.summary` section listed places and titles them;
without one, a summary is added after the inputs. Rows are vertical. Labels are left aligned; values are right aligned.
Relabel a money row through `PayabliPayInFormLabels.fieldLabels`, and the Total label
through `PayabliPayInFormLabels.total`.
A host that draws its own summary reads each row from `PayabliPayInSummaryRows`. `labelText(for:labels:)` and `totalLabelText(labels:)` give the labels.
`rowAmount(for:paymentDetails:)` and `totalRowAmount(paymentDetails:)` give the figures as
`Decimal?`, where nil means the form draws no row. When submit would refuse the payment details,
every figure is nil and the form draws no summary. A card or bank account submit refuses does not
empty the summary. The fee and surcharge figures are the ones supplied, `.amount` has none, and
Total is the total amount, which includes any surcharge sent.
`formattedAmount(_:currency:)` writes a
figure the way the form does. Pass the payment details' `PayabliCurrency?`; nil is drawn as USD, the currency an omitted one is sent in.

`PayabliPayInPaymentSummaryConfiguration`:

| Field | Default | Purpose |
| --- | --- | --- |
| `labelStyle` | subheadline secondary | Font and color for summary labels. |
| `valueStyle` | semibold subheadline primary | Font and color for summary values. |
| `rowSpacing` | 8 | Vertical spacing between summary rows. |

Example:

```swift
PayabliPayInPaymentSummaryConfiguration(
    labelStyle: PayabliPayInPaymentSummaryTextStyle(
        font: .footnote,
        color: .secondary
    ),
    valueStyle: PayabliPayInPaymentSummaryTextStyle(
        font: .footnote.weight(.semibold),
        color: .primary
    ),
    rowSpacing: 6
)
```

## Style Reference

Use `PayabliPayInFormStyle` for visual customization. The style can be
passed directly to the view/sheet or injected with
`.payabliPayInStyle(style)`.

`PayabliPayInFormStyle`:

| Field | Purpose |
| --- | --- |
| `accentColor` | Focus color and default submit button background. |
| `title` | Form title font/color. |
| `subtitle` | Form subtitle font/color. |
| `sectionTitle` | Default section title font/color. |
| `label` | Field label font/color. |
| `input` | Input font, colors, border, and shape. |
| `submitButton` | Submit button font, colors, height, and shape. |
| `error` | Error message font/color. |
| `layout` | Global spacing. |

`PayabliPayInTextStyle`:

| Field | Purpose |
| --- | --- |
| `font` | SwiftUI `Font`. |
| `color` | SwiftUI `Color`. |

`PayabliPayInInputStyle`:

| Field | Default | Purpose |
| --- | --- | --- |
| `font` | `.body` | SwiftUI font for labels around input surfaces. |
| `uiFont` | nil | UIKit font used by text fields; use for custom input fonts. |
| `textColor` | `.primary` | Input text color. |
| `placeholderColor` | system placeholder | Placeholder text color. |
| `backgroundColor` | secondary system background | Normal input background. |
| `focusedBackgroundColor` | nil | Focused input background override. |
| `borderColor` | separator opacity | Normal border color. |
| `focusedBorderColor` | nil | Focused border color; falls back to accent where applicable. |
| `borderWidth` | 1 | Normal border width. |
| `focusedBorderWidth` | 1.5 | Focused border width. |
| `cornerRadius` | 8 | Input corner radius. |
| `pickerIconColor` | `.secondary` | Picker chevron/icon color. |

`PayabliPayInSubmitButtonStyle`:

| Field | Default | Purpose |
| --- | --- | --- |
| `font` | semibold body | Button text font. |
| `backgroundColor` | nil | Normal background; nil uses accent color. |
| `foregroundColor` | white | Normal text color. |
| `disabledBackgroundColor` | system gray 5 | Disabled background. |
| `disabledForegroundColor` | secondary label | Disabled text color. |
| `cornerRadius` | 8 | Button corner radius. |
| `height` | 52 | Button height; clamped to accessibility minimum. |
| `horizontalPadding` | 16 | Horizontal padding. |

`PayabliPayInLayoutStyle`:

| Field | Default | Purpose |
| --- | --- | --- |
| `contentSpacing` | 20 | Vertical spacing between major form areas. |
| `headerSpacing` | 4 | Title/subtitle spacing. |
| `fieldGroupSpacing` | 12 | Default vertical spacing between fields. |
| `pairedFieldSpacing` | 12 | Default horizontal spacing for paired fields. |
| `labelSpacing` | 7 | Label-to-input spacing. |
| `sectionSpacing` | 18 | Spacing between sections. |
| `sectionTitleSpacing` | 10 | Section title-to-content spacing. |
| `inputVerticalSpacing` | alias for `fieldGroupSpacing` | Integrator-friendly vertical input spacing setter. |
| `inputHorizontalSpacing` | alias for `pairedFieldSpacing` | Integrator-friendly horizontal input spacing setter. |

Custom fonts:

1. Add font files to the host app target.
2. Add font filenames to `UIAppFonts` in the host app `Info.plist`.
3. Use `Font.custom(_:size:)` for SwiftUI text.
4. Use `UIFont(name:size:)` through `PayabliPayInInputStyle.uiFont`
   for UIKit-backed text fields.

## Sheet Configuration

`PayabliPayInSheetConfiguration`:

| Field | Default | Purpose |
| --- | --- | --- |
| `title` | nil | Sheet header title. If nil and `movesFormHeaderToSheetHeader` is true, uses form title. |
| `subtitle` | nil | Sheet header subtitle. |
| `dismissButton` | `.close` | `.close`, `.back`, or `.hidden`. |
| `dismissesOnSuccess` | true | Automatically dismiss after successful submit. |
| `detents` | `[.medium, .large]` | Presentation detents. Empty set resolves to `.large`. |
| `dragIndicatorVisibility` | `.visible` | SwiftUI sheet drag indicator visibility. |
| `contentInsets` | top 20, leading 20, bottom 24, trailing 20 | Sheet content padding. |
| `movesFormHeaderToSheetHeader` | true | Moves form labels title/subtitle into sheet header. |
| `sizesToContentWhenPossible` | true | Prefer content-sized sheet when possible. |
| `expandsToLargeWhenContentDoesNotFit` | true | Expand when content would not fit in smaller detent. |

## Customer And Vendor Data

`PayabliPayInCustomerData` fields:

- `additionalData`
- `billingAddress1`
- `billingAddress2`
- `billingCity`
- `billingCountry`
- `billingEmail`
- `billingPhone`
- `billingState`
- `billingZip`
- `company`
- `customerId`
- `customerNumber`
- `firstName`
- `identifierFields`
- `lastName`
- `shippingAddress1`
- `shippingAddress2`
- `shippingCity`
- `shippingCountry`
- `shippingState`
- `shippingZip`

`PayabliPayInVendorData` fields:

- `vendorId`
- `vendorNumber`

## Results

`PayabliPayInResult`:

| Field | Meaning |
| --- | --- |
| `kind` | `.storedPaymentMethod` or `.transaction`. |
| `code` | `1` for a stored method, or the MoneyIn response code. |
| `reason` | The payment's reason; `nil` for a stored method. |
| `explanation` | API explanation where present. |
| `action` | API action/todo where present. |
| `transaction` | Present for capture/authorize/capture-authorized responses. |
| `storedPaymentMethod` | Present for token-storage responses. |

Stored-method result fields:

- `storedMethodId`
- `method`, the `PayabliPayInStoredMethodType` to charge it as
- `methodReferenceId`
- `customerId`

Transaction result fields:

- `paymentTransId`
- `gatewayTransId`
- `orderId`
- `method`
- `transStatus`
- `paypointId`
- `totalAmount`
- `netAmount`
- `feeAmount`
- `surchargeFee`
- `settlementStatus`
- `operation`
- `responseData`
- `source`
- `isValidatedACH`
- `transactionTime`
- `achSecCode`
- `achHolderType`
- `ipAddress`
- `walletType`

## Accessibility

Generated code must preserve:

- minimum touch target size from
  `PayabliPayInAccessibility.minimumTouchTarget`
- visible or accessibility-only labels for every field, even when labels are
  hidden visually
- Dynamic Type behavior and vertical stacking at accessibility sizes
- decorative card brand icons unless a useful hint is needed
- no clear PAN, CVV, account number, routing number, access token, or customer
  contact details in accessibility values

## Validation

`PayabliPayInValidation`:

| Field | Default | Purpose |
| --- | --- | --- |
| `requiresLuhnCheck` | true | Client-side card Luhn validation. |
| `validatesRoutingNumberChecksum` | true | Client-side routing number checksum validation. |

## Testing

Run component tests:

```bash
xcodebuild test -scheme PayabliSDK-Package \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro,OS=26.4.1' \
  -only-testing:PayabliSDKPayInTests
```

Run coverage:

```bash
xcodebuild test -scheme PayabliSDK-Package \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro,OS=26.4.1' \
  -only-testing:PayabliSDKPayInTests \
  -enableCodeCoverage YES \
  -resultBundlePath build/TestResults/PayInCoverage.xcresult

xcrun xccov view --report build/TestResults/PayInCoverage.xcresult
```

## Other Technologies

An app written in another technology, such as React Native, Flutter or .NET MAUI,
reaches `PayabliSDKPayIn` through `PayabliPayInObjC`, its Objective-C surface. The
root README's "Other technologies" section shows how to write the native module.

## File Map

- `PayabliPayIn.swift`: component facade and public operations.
- `PayabliPayInForm.swift`: hosted SwiftUI form.
- `PayabliPayInSheet.swift`: SwiftUI sheet modifier and sheet chrome.
- `PayabliPayInFormLabels.swift`: the wording the form draws.
- `PayabliPayInFailureMessage.swift`: the payer's message for a failure the form marks no field for.
- `PayabliPayInFormConfiguration.swift`: field, section, label,
  placeholder, sizing, payment summary, and hosted form configuration.
- `PayabliPayInFormStyle.swift`: fonts, colors, input, button, and layout
  style model.
- `PayabliPayInTypes.swift`: operation, transaction, request, result,
  and payment-method models.
- `PayabliPayInMethodModels.swift`: stored-method card/bank account/customer
  models and token-storage response models.
- `PayInPaymentFlowClient.swift`: MoneyIn v2 capture/authorize HTTP client.
- `PayInPaymentFlowTokenStorageClient.swift`: token-storage HTTP client.
