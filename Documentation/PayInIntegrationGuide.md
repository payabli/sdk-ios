# PayabliSDKPayIn Integration Guide

This guide shows how to integrate `PayabliSDKPayIn` in a native iOS
application, how to configure each operation, and how to customize the hosted
form.

For a complete field-level reference aimed at code generation, see
`Sources/PayabliSDKPayIn/LLM.md`.

## 1. Add The Product

Add the Swift package product to the host app target:

```swift
.product(name: "PayabliSDKPayIn", package: "sdk-ios")
```

Import it where the form or direct API is used:

```swift
import PayabliSDKCore
import PayabliSDKPayIn
```

## 2. Provide A Mobile Access Token

Start the session once, with an async token provider. Every component below runs on it:

```swift
let session = try await PayabliSession.initialize(config: try PayabliConfig(
    entryPoint: entryPoint,
    environment: .sandbox,
    tokenProvider: { try await backend.fetchPayInAccessToken() }
))
```

Recommended production pattern:

1. The iOS app asks your backend for a short-lived Payabli mobile access token.
2. Your backend holds the private Payabli credentials.
3. The session calls `tokenProvider` before its first request and again whenever a token is
   rejected, and holds the result in memory in between.

Do not embed Payabli `clientSecret` values in the app. Do not manually attach a
`requestToken` header for capture or authorize; these operations use the same
access-token provider model as token storage.

## 3. Choose Hosted UI Or Direct API

Use hosted UI when the app should not collect card or bank details itself:

```swift
PayabliPayInForm(
    payIn: paymentFlow,
    operation: .capture(payment),
    configuration: configuration,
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

Use direct API only when the app is intentionally collecting raw card or bank
data:

```swift
let stored = try await paymentFlow.storeMethod(PayabliPayInStoreRequest(
    instrument: .card(PayabliPayInCardData(
        cardNumber: "4111111111111111",
        expiryMonth: 2,
        expiryYear: 2028,
        securityCode: "123",
        holderName: "Jane Doe",
        postalCode: "33139"
    )),
    options: PayabliPayInStoreOptions()
))
```

Direct card/bank account calls are PCI-sensitive because the host app supplies the data.

The SDK copies the card number, security code and bank account number into buffers it overwrites once each request is written. They can be set, and never read back from the value.

## 4. Store A Payment Method

Create a component; the form names the operation:

```swift
@MainActor
final class StorePaymentMethodViewModel: ObservableObject {
    @Published var isPresented = false

    let paymentFlow: PayabliPayIn

    // The caller passes the session `initialize` returned, which is where a refused configuration is handled.
    init(session: PayabliSession) {
        paymentFlow = PayabliPayIn(session: session)
    }
}
```

The operation carries what the stored method is sent with besides the payer's details:

```swift
let storeOptions = PayabliPayInStoreOptions(
    forceCustomerCreation: true,
    source: "ios-sdk"
)
```

Render inline:

```swift
PayabliPayInForm(
    payIn: viewModel.paymentFlow,
    operation: .storePaymentMethod(storeOptions),
    configuration: storeConfiguration,
    style: payabliStyle,
    onCompleted: { success in
        guard case let .method(stored) = success else { return }
        // A stored-method id is a token: keep it, do not log it.
        storedMethodId = stored.storedMethodId
        storedMethodType = stored.method
    },
    onFailed: { _ in },
    onMethodChanged: { _ in }
)
```

Render as a sheet:

```swift
Button("Add Payment Method") {
    viewModel.isPresented = true
}
.payabliPayInSheet(
    isPresented: $viewModel.isPresented,
    payIn: viewModel.paymentFlow,
    operation: .storePaymentMethod(storeOptions),
    configuration: storeConfiguration,
    sheetConfiguration: PayabliPayInSheetConfiguration(
        title: "Add Payment Method",
        subtitle: "Card or bank account",
        dismissButton: .close
    ),
    style: payabliStyle,
    onCompleted: { success in
        // A stored-method id is a token: keep it, do not log it.
        guard case let .method(stored) = success else { return }
        storedMethodId = stored.storedMethodId
        storedMethodType = stored.method
    },
    onFailed: { _ in },
    onMethodChanged: { _ in }
)
```

One form draws a component at a time. The form that appears first keeps it until it leaves the screen, after a success
too, and takes the next payment itself. A second form that appears on the same component while the first is on screen
draws nothing and sends nothing while it is in your UI, covered by another screen or not, and a debug build stops with
an assertion. A release build lays the second form out for one frame before it draws nothing, and the form sends nothing
in that frame. A form you remove and show again is a new form. A form that replaces another on the same component in one
SwiftUI update, by a new `id` or an `if`/`else`, takes the component from it. The update must not be animated: SwiftUI
keeps the old form on screen until its transition ends, so the new one is a second form. Inside `withAnimation`, or
under an `.animation(_:value:)`, put `.transaction { $0.animation = nil }` on the view around the form. A form shown
from `onCompleted` while the first is still on screen is a second form. To show two forms at once, or one on each of two
screens of a navigation stack, give each its own `PayabliPayIn`: a form pushed without animation takes the component
from the form under it, which can then be the second form when the payer goes back. The sheet's form leaves as the sheet
starts closing, so an inline form the host shows in the same update draws the component.

Direct stored card:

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
        customerData: PayabliPayInCustomerData(
            firstName: "Jane",
            lastName: "Doe",
            billingEmail: "jane@example.com"
        ),
        source: "ios-sdk"
    )
))
```

Direct stored bank account:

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
    options: PayabliPayInStoreOptions(
        achValidation: true,
        source: "ios-sdk"
    )
))
```

## 5. Capture A Transaction

Describe the payment the form sends:

```swift
let paymentFlow = PayabliPayIn(session: session)
let payment = PayabliPayInRequestConfiguration(
    paymentDetails: PayabliPayInPaymentDetails(
        totalAmount: 1.00,
        serviceFee: 0.10,
        currency: .usd
    ),
    orderDescription: "iOS checkout",
    source: "ios-sdk",
    achValidation: true,
    forceCustomerCreation: true
)
```

Render the hosted form with the payment as its operation:

```swift
PayabliPayInForm(
    payIn: paymentFlow,
    operation: .capture(payment),
    configuration: captureConfiguration,
    style: payabliStyle,
    onCompleted: { success in
        guard case let .payment(result) = success else { return }
        print("Payment transaction:", result.transaction?.paymentTransId ?? "")
    },
    onFailed: { _ in },
    onMethodChanged: { _ in }
)
```

The hosted capture form can collect card or bank account. The read-only payment summary
is displayed before the submit button and is derived from the operation's
`paymentDetails`.

Direct capture with card:

```swift
let cardData = PayabliPayInCardData(
    cardNumber: "4111111111111111",
    expiryMonth: 2,
    expiryYear: 2028,
    securityCode: "123",
    holderName: "Jane Doe",
    postalCode: "33139"
)

let result = try await paymentFlow.capture(PayabliPayInRequest(
    paymentMethod: .card(PayabliPayInPaymentMethod.Card(
        data: cardData,
        initiator: "payor",
        saveIfSuccess: false
    )),
    options: PayabliPayInRequestConfiguration(
        paymentDetails: PayabliPayInPaymentDetails(
            totalAmount: 1.00,
            serviceFee: 0.10,
            currency: .usd
        ),
        orderDescription: "iOS checkout",
        source: "ios-sdk"
    )
))
```

Direct capture with a stored method, charged as the method and identifier the store returned:

```swift
let stored = try await paymentFlow.storeMethod(PayabliPayInStoreRequest(
    instrument: .card(cardData),
    options: PayabliPayInStoreOptions()
))
guard let storedMethodId = stored.storedMethodId else { return }

let result = try await paymentFlow.capture(PayabliPayInRequest(
    paymentMethod: .stored(PayabliPayInPaymentMethod.Stored(
        method: stored.method,
        storedMethodId: storedMethodId
    )),
    options: PayabliPayInRequestConfiguration(
        paymentDetails: PayabliPayInPaymentDetails(totalAmount: 25.00),
        orderId: "ORDER-1001",
        source: "ios-sdk"
    )
))
```

Direct capture also supports `.bankAccount`, `.cloudDevice`, `.check`, and `.cash`.

## 6. Authorize A Transaction

Describe the hold and hand it to the form as `.authorize`:

```swift
let hold = PayabliPayInRequestConfiguration(
    paymentDetails: PayabliPayInPaymentDetails(
        totalAmount: 1.00,
        serviceFee: 0.10,
        currency: .usd
    ),
    orderDescription: "iOS authorization",
    source: "ios-sdk"
)
// PayabliPayInForm(payIn: paymentFlow, operation: .authorize(hold), ...)
```

The direct `authorize(_:)` API accepts a card, a stored card, or a cloud device,
and refuses any other payment method before anything is sent. The hosted
authorize form collects a card only.

Hosted authorize forms should use card-only configuration:

```swift
let authorizeConfiguration = PayabliPayInFormConfiguration(
    allowedMethods: [.card],
    defaultMethod: .card
)
```

Direct authorize:

```swift
let result = try await paymentFlow.authorize(PayabliPayInRequest(
    paymentMethod: .card(PayabliPayInPaymentMethod.Card(data: cardData)),
    options: PayabliPayInRequestConfiguration(
        paymentDetails: PayabliPayInPaymentDetails(
            totalAmount: 1.00,
            serviceFee: 0.10,
            currency: .usd
        ),
        orderDescription: "iOS authorization",
        source: "ios-sdk"
    )
))
```

## 7. Capture A Prior Authorization

Capture an existing authorization by transaction ID:

```swift
let result = try await paymentFlow.captureAuthorizedTransaction(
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

`captureAuthorizedTransaction(_:)` is a direct API. It is not a hosted form
mode.

## 8. Reverse A Transaction

Release an authorization's hold, or undo a capture that has not settled:

```swift
let result = try await paymentFlow.voidTransaction("authorized-transaction-id")
```

`voidTransaction(_:)` is a direct API. It takes the transaction and nothing else,
because the route carries the identifier in its path and there is no partial void.

The result is returned and not published. `lastResult` keeps whatever the last
submission left there, so read the returned value rather than waiting on the
published one: a screen showing what a payment did does not start showing what was
done to it afterwards.

Which transactions can still be reversed is the service's to decide, and the SDK
mirrors no rule of its own. A refused request arrives as
`PayabliPaymentError.validation`, whose `errors` names each parameter it refused,
as it does for a capture or an authorization; the service's own text and code are
on its `detail` and `rawCode`. A reversal that is declined arrives as
`PayabliPayInError.Refused`, which carries the service's own
code and reason. A reversal answers `A0003` and calls itself canceled, where a capture
answers `A0000`, so read the code rather than comparing against one literal.

## 9. Complete Form Configuration Example

This configuration creates:

- placeholder-only card and customer inputs
- tight vertical spacing in `Card Information`
- separate `Customer Information` and `Payment Information` sections
- read-only fee, surcharge and total rows
- visible card brand icons
- a holder type sent without showing the field

```swift
let placeholderFields: [PayabliPayInField] = [
    .cardholderName,
    .cardNumber,
    .cardExpiration,
    .cardSecurityCode,
    .cardPostalCode,
    .firstName,
    .lastName,
    .billingEmail,
    .billingPostalCode
]

let labels = PayabliPayInFormLabels(
    title: "Payment",
    subtitle: "Enter your payment details",
    submitButton: "Submit Payment",
    fieldLabels: PayabliPayInFormLabels.defaultFieldLabels.merging([
        .cardPostalCode: "Postal code",
        .billingPostalCode: "Billing postal code"
    ]) { _, new in new },
    fieldPlaceholders: Dictionary(uniqueKeysWithValues: placeholderFields.map {
        ($0, PayabliPayInFormLabels.defaultFieldLabels[$0] ?? $0.rawValue)
    })
)

let configuration = PayabliPayInFormConfiguration(
    allowedMethods: [.card, .bankAccount],
    defaultMethod: .card,
    cardSections: [
        PayabliPayInFieldSection(
            title: "Card Information",
            fields: [.cardholderName, .cardNumber, .cardExpiration, .cardSecurityCode, .cardPostalCode],
            inputVerticalSpacing: 4,
            inputHorizontalSpacing: 8,
            fieldVerticalSpacings: [
                .cardNumber: 2,
                .cardExpiration: 2
            ]
        ),
        PayabliPayInFieldSection(
            title: "Customer Information",
            fields: [.firstName, .lastName, .billingEmail, .billingPostalCode],
            inputVerticalSpacing: 8
        ),
        PayabliPayInFieldSection(
            title: "Payment Information",
            fields: [.serviceFee],
            inputVerticalSpacing: 6,
            style: .summary
        )
    ],
    bankSections: [
        PayabliPayInFieldSection(
            title: "Bank Information",
            fields: [.accountHolder, .routingNumber, .accountNumber, .accountType],
            inputVerticalSpacing: 8,
            inputHorizontalSpacing: 8
        ),
        PayabliPayInFieldSection(
            title: "Customer Information",
            fields: [.firstName, .lastName, .billingEmail, .billingPostalCode]
        ),
        PayabliPayInFieldSection(
            title: "Payment Information",
            fields: [.serviceFee],
            style: .summary
        )
    ],
    labelLayout: .placeholder,
    showsFieldLabels: false,
    hiddenFieldLabels: Set(placeholderFields),
    formatting: PayabliPayInFormatting(
        insertsCardNumberSpaces: true,
        expirationSeparator: "/"
    ),
    inputSizing: PayabliPayInInputSizing(
        defaultSize: PayabliPayInInputSize(height: 52, horizontalPadding: 14),
        fieldSizes: [
            .cardSecurityCode: PayabliPayInInputSize(width: 120, height: 52)
        ]
    ),
    cardBrandIconPlacement: .trailing,
    failureMessagePlacement: .aboveSubmitButton,
    requiredFields: [.firstName, .lastName, .billingEmail],
    paymentSummary: PayabliPayInPaymentSummaryConfiguration(rowSpacing: 6),
    accountHolderType: .personal
)
```

The wording is not part of the configuration: pass `labels` to `PayabliPayInForm` or
`.payabliPayInSheet` beside the configuration.

## 10. Configuration Field Reference

### `PayabliPayInFormConfiguration`

| Field | Default | Description |
| --- | --- | --- |
| `allowedMethods` | `[.card, .bankAccount]` | Methods available in the hosted method selector. |
| `defaultMethod` | `.card` | Initial selected method. If not allowed, the first allowed method is used. |
| `cardFieldOrder` | cardholder, number, expiration, CVV, postal code | Flat card order used when `cardSections` is nil. |
| `bankFieldOrder` | holder, routing, account, account type, holder type | Flat bank account order used when `bankSections` is nil. |
| `cardSections` | nil | Custom card sections. Required and payment summary fields are appended if missing. |
| `bankSections` | nil | Custom bank account sections. Required and payment summary fields are appended if missing. |
| `accountHolderType` | nil | The holder type sent when the form doesn't show `.accountHolderType`. When it does, the payer's choice is sent. |
| `labelLayout` | `.external` | `.external` for visible labels, `.placeholder` for placeholder-first UI. |
| `showsFieldLabels` | nil | Optional global visible-label override. Nil follows `labelLayout`. |
| `hiddenFieldLabels` | `[]` | Hide visible labels for specific fields. Accessibility labels remain. |
| `formatting` | default formatting | Card spacing and expiration separator. |
| `inputSizing` | default input sizing | Default and per-field input sizes. |
| `cardBrandIconPlacement` | `.trailing` | `.leading`, `.trailing`, or `.hidden`. |
| `failureMessagePlacement` | `.aboveSubmitButton` | `.top` or `.aboveSubmitButton`. |
| `showsFailureMessage` | `true` | Whether the form draws its failure message. The marks a failure puts on fields stay, and the failure still reaches the host. |
| `requiredFields` | `[]` | Optional visible fields to require. Amount is always required. |
| `paymentSummary` | default summary | Read-only fee, surcharge and total text/styles. |

### `PayabliPayInFieldSection`

| Field | Description |
| --- | --- |
| `id` | Optional stable identifier. Defaults to title or joined field names. |
| `title` | Optional section title. This is how section names are configured. |
| `titleStyle` | Optional style override for that section title. |
| `fields` | Ordered fields in the section. |
| `inputVerticalSpacing` | Section-level vertical spacing between inputs. |
| `inputHorizontalSpacing` | Section-level horizontal spacing for paired inputs. |
| `fieldVerticalSpacings` | Per-field vertical spacing after specific fields. |
| `style` | `.inputs` by default. `.summary` marks where the payment amounts are drawn, and under what title. |

### `PayabliPayInFormLabels`

| Field | Default | Description |
| --- | --- | --- |
| `title` | `nil` | Form header title. `nil` or blank draws none. |
| `subtitle` | nil | Optional form header subtitle. |
| `submitButton` | `nil` | Submit button label. `nil` or blank names the operation: "Pay", "Authorize" or "Save". While a submission runs it reads "Paying…", "Authorizing…" or "Saving…" whatever this holds. |
| `fieldLabels` | default labels | Visible and accessibility labels by field. |
| `fieldPlaceholders` | empty | Placeholder text by field. |
| `total` | nil (`Total`) | Label on the payment summary's Total row. |
| `declinedMessage` | `nil` | The payer's message for a declined submission; `nil` or blank reads the SDK's own. |
| `retryLaterMessage` | `nil` | The payer's message when the same submission may work later; `nil` or blank reads the SDK's own. |
| `outcomeUnknownMessage` | `nil` | The payer's message when a submission may have gone through; `nil` or blank reads the SDK's own. |
| `otherMessage` | `nil` | The payer's message for every failure category but the three named ones; `nil` or blank reads the SDK's own. |

Default field labels:

| Field | Label |
| --- | --- |
| `.cardholderName` | Name on card |
| `.cardNumber` | Card number |
| `.cardExpiration` | Expiration |
| `.cardSecurityCode` | CVV |
| `.cardPostalCode` | Postal code |
| `.accountHolder` | Account holder |
| `.routingNumber` | Routing number |
| `.accountNumber` | Account number |
| `.accountType` | Account type |
| `.accountHolderType` | Holder type |
| `.firstName` | First name |
| `.lastName` | Last name |
| `.customerNumber` | Customer number |
| `.billingEmail` | Billing email |
| `.billingPostalCode` | Billing postal code |
| `.amount` | Amount |
| `.serviceFee` | Fee |
| `.surchargeFee` | Surcharge |

### `PayabliPayInFormatting`

| Field | Default | Description |
| --- | --- | --- |
| `insertsCardNumberSpaces` | true | Adds visual card number grouping. |
| `expirationSeparator` | `/` | Expiration separator. Empty resolves to `/`. |

**Upgrading to 0.3.0:** `masksAccountNumber` is removed. Delete the argument from
`PayabliPayInFormatting(...)` and any code that reads the property. The form now draws what the payer types in
every field, the card number, CVV and account number included, and VoiceOver reads it out.

Before 0.3.0 the CVV and account number were secure text fields, and the card number field showed at most the last
four digits. From 0.3.0 screenshots, screen recordings, screen mirroring and the app switcher show all three in full. If
your app uses a tool that records its views, such as session replay or heatmaps, set it to exclude the form. A tool
that skipped these fields because they were secure or masked can now record the full values.

### `PayabliPayInInputSizing`

| Field | Description |
| --- | --- |
| `defaultSize` | Default `PayabliPayInInputSize`. |
| `fieldSizes` | Per-field size overrides. |

`PayabliPayInInputSize` fields:

| Field | Default | Description |
| --- | --- | --- |
| `width` | nil | Optional fixed width. |
| `height` | 52 | Input height, clamped to the minimum touch target. |
| `horizontalPadding` | 14 | Text padding inside the input. |

### `PayabliPayInPaymentSummaryConfiguration`

| Field | Default | Description |
| --- | --- | --- |
| `labelStyle` | subheadline secondary | Label font/color. |
| `valueStyle` | semibold subheadline primary | Value font/color. |
| `rowSpacing` | 8 | Vertical spacing between rows. |

## 11. Styling Reference

```swift
let payabliStyle = PayabliPayInFormStyle(
    accentColor: .blue,
    title: PayabliPayInTextStyle(
        font: .title3.weight(.semibold),
        color: .primary
    ),
    subtitle: PayabliPayInTextStyle(
        font: .subheadline,
        color: .secondary
    ),
    sectionTitle: PayabliPayInTextStyle(
        font: .subheadline.weight(.semibold),
        color: .primary
    ),
    label: PayabliPayInTextStyle(
        font: .footnote.weight(.medium),
        color: Color(uiColor: .secondaryLabel)
    ),
    input: PayabliPayInInputStyle(
        font: .body,
        uiFont: UIFont(name: "Inter-Regular", size: 16),
        textColor: .primary,
        placeholderColor: Color(uiColor: .placeholderText),
        backgroundColor: Color(uiColor: .secondarySystemBackground),
        focusedBackgroundColor: Color(uiColor: .systemBackground),
        borderColor: Color(uiColor: .separator).opacity(0.45),
        focusedBorderColor: .blue,
        borderWidth: 1,
        focusedBorderWidth: 1.5,
        cornerRadius: 8,
        pickerIconColor: .secondary
    ),
    submitButton: PayabliPayInSubmitButtonStyle(
        font: .body.weight(.semibold),
        backgroundColor: .blue,
        foregroundColor: .white,
        disabledBackgroundColor: Color(uiColor: .systemGray5),
        disabledForegroundColor: Color(uiColor: .secondaryLabel),
        cornerRadius: 8,
        height: 52,
        horizontalPadding: 16
    ),
    error: PayabliPayInTextStyle(
        font: .footnote,
        color: .red
    ),
    layout: PayabliPayInLayoutStyle(
        contentSpacing: 20,
        headerSpacing: 4,
        fieldGroupSpacing: 12,
        pairedFieldSpacing: 12,
        labelSpacing: 7,
        sectionSpacing: 18,
        sectionTitleSpacing: 10
    )
)
```

Style fields:

| Type | Fields |
| --- | --- |
| `PayabliPayInTextStyle` | `font`, `color` |
| `PayabliPayInFormStyle` | `accentColor`, `title`, `subtitle`, `sectionTitle`, `label`, `input`, `submitButton`, `error`, `layout` |
| `PayabliPayInInputStyle` | `font`, `uiFont`, `textColor`, `placeholderColor`, `backgroundColor`, `focusedBackgroundColor`, `borderColor`, `focusedBorderColor`, `borderWidth`, `focusedBorderWidth`, `cornerRadius`, `pickerIconColor` |
| `PayabliPayInSubmitButtonStyle` | `font`, `backgroundColor`, `foregroundColor`, `disabledBackgroundColor`, `disabledForegroundColor`, `cornerRadius`, `height`, `horizontalPadding` |
| `PayabliPayInLayoutStyle` | `contentSpacing`, `headerSpacing`, `fieldGroupSpacing`, `pairedFieldSpacing`, `labelSpacing`, `sectionSpacing`, `sectionTitleSpacing`, `inputVerticalSpacing`, `inputHorizontalSpacing` |

Apply style inline:

```swift
PayabliPayInForm(
    payIn: paymentFlow,
    operation: .capture(payment),
    configuration: configuration,
    style: payabliStyle,
    onCompleted: { _ in },
    onFailed: { _ in },
    onMethodChanged: { _ in }
)
```

Apply style through environment:

```swift
PayabliPayInForm(
    payIn: paymentFlow,
    operation: .capture(payment),
    configuration: configuration,
    onCompleted: { _ in },
    onFailed: { _ in },
    onMethodChanged: { _ in }
)
.payabliPayInStyle(payabliStyle)
```

### Custom Fonts

The SDK can use any font available to the host app.

1. Add `.ttf` or `.otf` files to the app target.
2. Add the filenames to `UIAppFonts` in `Info.plist`.
3. Use `Font.custom(_:size:)` for SwiftUI text styles.
4. Use `UIFont(name:size:)` in `PayabliPayInInputStyle.uiFont` for
   UIKit-backed input fields.

Example:

```swift
let style = PayabliPayInFormStyle(
    title: PayabliPayInTextStyle(
        font: .custom("Inter-SemiBold", size: 20),
        color: .primary
    ),
    input: PayabliPayInInputStyle(
        font: .custom("Inter-Regular", size: 16),
        uiFont: UIFont(name: "Inter-Regular", size: 16)
    )
)
```

If `UIFont(name:size:)` returns nil, verify the font's PostScript name and
`UIAppFonts` entry.

## 12. Sheet Configuration Reference

```swift
let sheetConfiguration = PayabliPayInSheetConfiguration(
    title: "Payment",
    subtitle: "Review and submit",
    dismissButton: .close,
    dismissesOnSuccess: true,
    detents: [.medium, .large],
    dragIndicatorVisibility: .visible,
    contentInsets: EdgeInsets(top: 20, leading: 20, bottom: 24, trailing: 20),
    movesFormHeaderToSheetHeader: true,
    sizesToContentWhenPossible: true,
    expandsToLargeWhenContentDoesNotFit: true
)
```

| Field | Description |
| --- | --- |
| `title` | Sheet title. If nil and `movesFormHeaderToSheetHeader` is true, the form title is used. |
| `subtitle` | Sheet subtitle. If nil and `movesFormHeaderToSheetHeader` is true, the form subtitle is used. |
| `dismissButton` | `.close`, `.back`, or `.hidden`. |
| `dismissesOnSuccess` | Dismiss the sheet after successful completion. |
| `detents` | SwiftUI presentation detents. Empty set resolves to `.large`. |
| `dragIndicatorVisibility` | SwiftUI drag indicator visibility. |
| `contentInsets` | Sheet content padding. |
| `movesFormHeaderToSheetHeader` | Moves form title/subtitle into the sheet header. |
| `sizesToContentWhenPossible` | Uses content-sized sheet behavior when possible. |
| `expandsToLargeWhenContentDoesNotFit` | Expands when smaller detents cannot fit content. |

## 13. Request Configuration Reference

### `PayabliPayInPaymentDetails`

| Field | Description |
| --- | --- |
| `totalAmount` | Required amount charged, including any surcharge sent. Must be greater than 0. |
| `serviceFee` | Optional service fee. Must not be negative. Serialized as currency, for example `0.10`. |
| `surchargeFee` | Optional surcharge, already included in `totalAmount`. Must not be negative. Serialized as currency, for example `0.30`. |
| `currency` | Optional `PayabliCurrency`, for example `.usd`. When omitted, the payment is sent in USD. |
| `checkNumber` | Optional check number for check workflows. |
| `checkUniqueId` | Optional check unique ID for check workflows. |

### `PayabliPayInRequestConfiguration`

| Field | Description |
| --- | --- |
| `paymentDetails` | Required payment details used by hosted capture/authorize. |
| `accountId` | Optional account identifier. |
| `customerData` | Customer defaults merged with form-entered customer data. |
| `ipAddress` | Optional IP address. |
| `orderDescription` | Optional order description. |
| `orderId` | Optional order ID. |
| `source` | Optional source string. |
| `subdomain` | Optional subdomain. |
| `subscriptionId` | Optional subscription ID. |
| `paymentReference` | Optional. Your app's name for the payment, never sent; the SDK names a new payment when unset. A retry must set it. |
| `achValidation` | Verifies a bank account before it is debited. `true` adds the check to any the merchant's account already applies, and never turns one off. A failed check is a decline. |
| `forceCustomerCreation` | Applies only when the payer can't be matched to an existing customer: `true` creates a new customer record each time. No effect when the payer is identified. |
| `validation` | Client-side validation options. |

### `PayabliPayInCustomerData`

Fields:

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

### `PayabliPayInValidation`

| Field | Default | Description |
| --- | --- | --- |
| `requiresLuhnCheck` | true | Runs client-side Luhn validation for cards. |
| `validatesRoutingNumberChecksum` | true | Runs client-side routing number checksum validation. |

## 14. Result Handling

```swift
func handle(_ result: PayabliPayInResult) {
    switch result.kind {
    case .storedPaymentMethod:
        // A stored-method id is a token: keep it, do not log it.
        storedMethodId = result.storedPaymentMethod?.storedMethodId
        storedMethodType = result.storedPaymentMethod?.method

    case .transaction:
        paymentTransId = result.transaction?.paymentTransId
    }
}
```

`PayabliPayInResult` fields:

- `kind`
- `code`
- `reason`
- `explanation`
- `action`
- `transaction`
- `storedPaymentMethod`

Stored-method fields:

- `storedMethodId`
- `method`, the `PayabliPayInStoredMethodType` to charge it as
- `methodReferenceId`
- `customerId`

Transaction fields include:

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

## 15. Accessibility Checklist

When customizing:

- Keep input and submit heights at or above the SDK minimum touch target.
- If visual labels are hidden, keep `fieldLabels` meaningful for accessibility.
- Do not put clear PAN, CVV, account number, routing number, tokens, or customer
  contact values in custom labels, placeholders, or result UI.
- Keep section titles concise and meaningful.
- Test Dynamic Type, especially accessibility sizes.
- Ensure custom colors have sufficient contrast.

## 16. Other Technologies

An app written in another technology, such as React Native, Flutter or .NET MAUI, reaches the SDK through its
Objective-C surface. [Language support](../README.md#language-support) lists the Objective-C types, and
[Other technologies](OtherTechnologies.md) shows how to write the native module.

## 17. Testing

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

Run the native sample app:

```bash
xcodebuild build -project Example/PayabliDemo/PayabliDemo.xcodeproj \
  -scheme PayabliDemo \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro,OS=26.4.1'
```
