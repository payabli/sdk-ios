# PayabliSDKPayIn Overview

`PayabliSDKPayIn` is the unified iOS PayIn component for native
Payabli payment flows. It replaces the older separate payment-method and
payment-capture components with one Swift package product that can store payment
methods, submit MoneyIn transactions, and render an SDK-owned SwiftUI form.

Add the product:

```swift
.product(name: "PayabliSDKPayIn", package: "sdk-ios")
```

Import:

```swift
import PayabliSDKPayIn
```

## Why We Built This

PayIn integrations often need more than one payment path: saving a card or bank
account, charging immediately, authorizing a card for later capture, or
capturing a prior authorization. Before this component, those jobs were split
across separate payment-method and payment-capture surfaces, which made native
iOS integrations harder to configure, secure, test, and document consistently.

`PayabliSDKPayIn` provides one native SwiftUI and async API surface
for the common PayIn lifecycle. It centralizes mobile access-token usage,
SDK-owned sensitive-field collection, MoneyIn request construction, result
handling, accessibility behavior, and visual
customization so host apps can choose between a low-PCI hosted form and direct
PCI-sensitive APIs without switching components.

## Overall Capabilities

At a high level, the component provides:

- hosted SwiftUI payment forms that can render inline or in a sheet
- direct async APIs for advanced or server-controlled workflows
- card and bank account payment-method storage through Token Storage
- MoneyIn capture for SDK-collected card or bank account details in the hosted form
- MoneyIn capture for card, bank account, stored method, cloud device, check, and cash
  through the direct API
- authorization of a card, stored card, or cloud device, and follow-up capture
  of a prior authorization
- configurable fields, field order, sections, labels, placeholders, hidden
  values, validation, payment summary rows, and visual styling
- stable accessibility identifiers, Dynamic Type support,
  and unified stored-method or transaction results

## What The Component Does

The component supports four PayIn workflows:

| Workflow | API surface | Endpoint family | Notes |
| --- | --- | --- | --- |
| Store card or bank account payment method | Hosted form and direct async API | `/api/TokenStorage/add` | Use hosted form when the host app must not access clear PAN. |
| Capture transaction | Hosted form and direct async API | `/api/v2/MoneyIn/getpaid` | Hosted form collects card or bank account; direct API also supports stored, cloud, check, and cash methods. |
| Authorize transaction | Hosted form and direct async API | `/api/v2/MoneyIn/authorize` | The hosted form collects a card only. The direct API accepts a card, a stored card, or a cloud device. |
| Capture prior authorization | Direct async API | `/api/v2/MoneyIn/capture/{transId}` | Uses a prior authorization transaction ID. |

`PayabliPayInOperation` selects the hosted form behavior. The form takes it as `operation:`, and a payment carries
the `PayabliPayInRequestConfiguration` it sends:

- `.storePaymentMethod(options)`, carrying the `PayabliPayInStoreOptions` the stored method is sent with
- `.capture(configuration)`
- `.authorize(configuration)`

## Authentication Model

Every operation runs on the one session the app starts, which holds the credential and asks for one
when it needs it:

```swift
let session = try await PayabliSession.initialize(config: try PayabliConfig(
    entryPoint: entryPoint,
    environment: .sandbox,
    tokenProvider: { try await backend.fetchPayInAccessToken() }
))
let paymentFlow = PayabliPayIn(session: session)
```

The host app should fetch short-lived Payabli access tokens from its own
backend. Do not embed `clientSecret` values in the app. Capture and authorize
use the same provider approach as stored-method requests; they do not require
integrators to manually supply a `requestToken` header.

## Hosted Form Versus Direct API

The hosted SwiftUI form and sheet are recommended for integrations where the
host app must avoid direct access to clear card data. In hosted form mode:

- the SDK owns card and bank account field state
- clear PAN is not written into host-visible `UITextField.text`
- accessibility values do not expose sensitive values
- completion callbacks return stored-method or transaction results, not raw
  card or bank data

Direct APIs are available for advanced or server-controlled workflows, but they
are PCI-sensitive because the host app constructs and passes card or bank account data.

## Hosted UI Capabilities

`PayabliPayInForm` can be embedded inline. The sheet modifier
`.payabliPayInSheet(...)` presents the same form in SwiftUI
sheet form.

The hosted form supports:

- card and bank account method selection for store and capture flows
- card-only method selection for authorize flows
- inline form or sheet presentation
- configurable form title, subtitle, submit button text, labels, and
  placeholders
- global label layout: visible external labels or placeholder-first input text
- per-field label hiding while preserving accessibility labels
- configurable field order
- configurable sections such as `Card Information`, `Customer Information`, and
  `Payment Information`
- configurable section names
- per-section section title style
- global vertical and horizontal input spacing
- per-section vertical and horizontal input spacing
- per-field vertical spacing after specific inputs
- required optional customer fields
- an account holder type sent without showing the field
- card brand detection with leading, trailing, or hidden brand icons
- read-only fee, surcharge and total summary rows for capture and authorize
- configurable fonts, colors, borders, input sizing, button styling, and layout
- Dynamic Type and accessibility-size layout behavior

## Field And Section Model

Fields are represented by `PayabliPayInField`. They can be ordered
flatly with `cardFieldOrder` and `bankFieldOrder`, or grouped into sections with
`cardSections` and `bankSections`.

Supported fields:

| Field | Default label | Use |
| --- | --- | --- |
| `.cardholderName` | Name on card | Card input |
| `.cardNumber` | Card number | Card input |
| `.cardExpiration` | Expiration | Card input |
| `.cardSecurityCode` | CVV | Card input |
| `.cardPostalCode` | Postal code | Card input |
| `.accountHolder` | Account holder | bank account input |
| `.routingNumber` | Routing number | bank account input |
| `.accountNumber` | Account number | bank account input |
| `.accountType` | Account type | bank account input |
| `.accountHolderType` | Holder type | bank account input, or `accountHolderType` on the configuration |
| `.firstName` | First name | Customer information |
| `.lastName` | Last name | Customer information |
| `.customerNumber` | Customer number | Customer information |
| `.billingEmail` | Billing email | Customer information |
| `.billingPostalCode` | Billing postal code | Customer information |
| `.amount` | Amount | None: the summary draws no row for it |
| `.serviceFee` | Fee | Read-only payment summary |
| `.surchargeFee` | Surcharge | Read-only payment summary |

Section names are fully configurable:

```swift
PayabliPayInFieldSection(
    title: "Customer Information",
    fields: [.firstName, .lastName, .billingEmail, .billingPostalCode]
)
```

Each section can also configure:

- `titleStyle`
- `inputVerticalSpacing`
- `inputHorizontalSpacing`
- `fieldVerticalSpacings`

## Labels And Placeholders

`PayabliPayInFormLabels` controls:

- `title`
- `subtitle`
- `submitButton`
- `fieldLabels`
- `fieldPlaceholders`

Labels and placeholders are independent. An integrator can hide visible labels
and use placeholder text while the component continues to use the label strings
for accessibility.

```swift
let labels = PayabliPayInFormLabels(
    title: "Payment",
    submitButton: "Submit Payment",
    fieldPlaceholders: [
        .cardholderName: "Name on card",
        .cardNumber: "Card number",
        .cardExpiration: "Expiration",
        .cardSecurityCode: "CVV",
        .cardPostalCode: "Postal code"
    ]
)

let configuration = PayabliPayInFormConfiguration(
    labelLayout: .placeholder,
    showsFieldLabels: false,
    hiddenFieldLabels: [.cardholderName, .cardNumber, .cardExpiration, .cardSecurityCode, .cardPostalCode]
)
```

The default card postal-code label is `Postal code`; customer billing postal
code is `Billing postal code`. Both take a US ZIP, five digits, 0-9, on a number pad, and keep only digits, up
to five. A field holding something other than five digits shows "Enter 5 digits" and keeps the submit button
disabled; a blank field shows no message. On a card the app supplies itself, the postal code is checked once
leading and trailing whitespace is removed, and one that is not a ZIP, a ZIP+4 included, is refused before sending
with `VALIDATION_ERROR` rather than cut. A `customerData.billingZip` the app supplies itself is sent as given and
is not checked, unless the payer types one into a shown billing postal code field, which replaces it and is
checked.

## Payment Summary

Capture and authorize forms include a non-editable payment summary section,
drawn from `PayabliPayInPaymentDetails`. Each row shows a figure as you supplied
it: a fee or surcharge sent as something other than zero gets its own row, and
Total, what the payment charges, ends the summary whenever it is not zero. With a
$1.00 total and a $0.10 fee it reads:

| Label | Figure |
| --- | --- |
| Fee | $0.10 |
| Total | $1.00 |

The device locale writes the number and `currency` supplies the symbol; an omitted
currency is drawn as USD, the currency it is sent in. Mark a
section `style: .summary` to place the rows and title them; without one, the
form adds a summary after the inputs.

The styling is configurable through `PayabliPayInPaymentSummaryConfiguration`:

- `labelStyle`
- `valueStyle`
- `rowSpacing`

Relabel a money row through `PayabliPayInFormLabels.fieldLabels`, and the Total label
through `PayabliPayInFormLabels.total`.

Rows are vertical. Labels are left aligned and values are right aligned.

## Styling Capabilities

Use `PayabliPayInFormStyle` to style the hosted form.

Configurable style areas:

| Style area | Fields |
| --- | --- |
| Form title | `font`, `color` |
| Subtitle | `font`, `color` |
| Section titles | `font`, `color`, plus per-section overrides |
| Labels | `font`, `color` |
| Inputs | SwiftUI font, UIKit input font, text color, placeholder color, background, focused background, border colors, border widths, corner radius, picker icon color |
| Submit button | font, background, foreground, disabled colors, corner radius, height, horizontal padding |
| Error message | `font`, `color` |
| Layout | content, header, field, paired-field, label, section, and section-title spacing |

Custom fonts are supplied by the host application. Add the font files to the
app target, list them in `UIAppFonts`, use `Font.custom(_:size:)` for SwiftUI
text, and set `PayabliPayInInputStyle.uiFont` for UIKit-backed input
text.

## Direct API Payment Methods

Direct capture supports these payment method cases:

- `.card(PayabliPayInPaymentMethod.Card)`
- `.bankAccount(PayabliPayInPaymentMethod.BankAccount)`
- `.stored(PayabliPayInPaymentMethod.Stored)`
- `.cloudDevice(PayabliPayInPaymentMethod.CloudDevice)`
- `.check(PayabliPayInPaymentMethod.Check)`
- `.cash`

Direct authorize accepts a card, a stored card (`method: .card`), or a cloud
device, and refuses any other payment method before anything is sent:

```swift
try await paymentFlow.authorize(PayabliPayInRequest(
    paymentMethod: .card(PayabliPayInPaymentMethod.Card(data: cardData)),
    options: PayabliPayInRequestConfiguration(
        paymentDetails: PayabliPayInPaymentDetails(totalAmount: 1.00)
    )
))
```

## Results

`PayabliPayInResult` is a unified result wrapper:

- `kind == .storedPaymentMethod` for token-storage success
- `storedPaymentMethod` contains stored-method identifiers and the `method` to charge
  it as
- `kind == .transaction` for capture, authorize, and capture-authorized success
- `transaction` contains transaction IDs, method, amount, status, response data,
  and other MoneyIn response fields

## Other Technologies

An app written in another technology, such as React Native, Flutter or .NET MAUI, reaches the SDK through its
Objective-C surface. [Language support](../README.md#language-support) lists the Objective-C types, and
[Other technologies](OtherTechnologies.md) shows how to write the native module.

## Reference Docs

- `Sources/PayabliSDKPayIn/LLM.md`: exhaustive local reference for
  code generation and field-level configuration.
- `Documentation/PayInIntegrationGuide.md`: step-by-step integration
  guide with detailed examples.
