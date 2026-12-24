# Reviewing this repository

A multi-module Swift SDK for accepting card-present and card-not-present payments, plus a sample app that
demonstrates it. The package builds for iOS only.

## What each module is

| Module | What it is | Shipped |
|---|---|---|
| `PayabliSDKCore` | Session, token and transport foundation. Depends on nothing. | yes |
| `PayabliSDKPayIn` | Card-not-present: the clients and the card and bank account form. | yes |
| `PayabliSDKTapToPay` | Card-present: attestation, the reader session and the charge. | yes |
| `PayabliSDKTelemetry` | The telemetry module's version marker. The telemetry client is in Core. | yes |
| `PayabliCardReaderCore` | Vendored card reader source, under `ThirdParty/`. Only Tap to Pay reaches it. | inside Tap to Pay |
| `PayabliSDKTestUtils` | Test doubles. A target with no product, so no app can link it. | **no** |
| `Example/PayabliDemo` | The sample app. Not depended on by anything. | **no** |

`PayabliSDK` is the umbrella product. An app links either the umbrella alone, or `PayabliSDKTapToPay`,
`PayabliSDKPayIn` or both of those. Linking the umbrella together with a capability product is the mistake.

## `Example/` is sample code, and its job is to be read

Everything under `Example/` exists to show an integrator how to call the SDK and to give us something to run
the SDK against on a real device. It is not a product, it has no users, and no one depends on it.

**Held exactly as high as the SDK:** correctness, and anything touching payment data. A sample is copied, so
a mistake in it propagates. Logging a PAN, mishandling an idempotency key, or a state machine that can
strand a payment are all real findings here.

**Not what it is for:** breadth of abstraction, extensibility, configurability, production hardening for
conditions a demo cannot meet, or defences against inputs only its own code produces. A demo screen that
does the one thing it demonstrates, directly, is finished.

**Already treated as a sample by the analysis:** `sonar-project.properties` measures `Sources` and `Tests`
only, so the sample app has no Sonar issues or coverage. SwiftLint does read it.

## Conventions that are deliberate

These are settled decisions. A finding that amounts to reversing one is not a finding.

- **Platform-native only.** `URLSession`, CryptoKit, the Secure Enclave and the Keychain, `Codable`, Swift
  concurrency, SwiftUI. `Package.swift` declares no external dependency. Proposals to add an HTTP client,
  crypto engine, DI framework, JSON mapper or logging framework are out of scope by policy, not by oversight.
- **A capability module never depends on a sibling capability.** Tap to Pay and PayIn each depend on Core and
  never on each other.
- **The package's minimum is iOS 16, and Tap to Pay's is iOS 18.** The card reader needs 18, so the
  `PayabliTTP` facade and the code that reaches the reader carry `@available(iOS 18.0, *)`. Tap to Pay's data
  and error types don't reach the reader and need no annotation. Raising the package's minimum to match is not
  an improvement.
- **`package` access is chosen.** It is for what a capability module needs and an app must not have. A
  suggestion to make such a declaration `public` widens the contract.
- **The public interface is recorded in `API/`.** A change to a public declaration regenerates it in the same
  pull request, and CI fails when the two differ.
- **`ThirdParty/` is vendored source.** Its style and structure stay as upstream has them. The permitted edits
  are listed in `CLAUDE.md`, under "Module Structure".
- **Large facades are split across `+Extension.swift` files.** Consolidating them is not an improvement.
- **In the package's test targets, a test that needs hardware is excluded, not skipped.** Those cases are listed
  in `.github/hardware-only-tests.txt`, so a skip in an automated package run still means something. A whole
  suite that needs hardware belongs in the sample app's `DeviceTests` or `UITests` bundle instead. It is not in
  that list, and its tests may use `XCTSkip` when a device, token server or setting they need is missing.
- **A request holds its card number, security code or account number in `SensitiveDigits`**, a buffer the SDK
  overwrites after use, because a `String` can't be overwritten. The form's fields are `String`s while the payer
  types, and submitting copies them into those buffers. A new long-lived `String` copy anywhere else is a defect.
  The app's own `String` is outside the SDK's control.
- **Nothing logs a PAN, token, CVV, expiry, cardholder name or account number**, at any level, in the SDK or
  the sample app. The SDK's sources log through `PayabliLogger`, whose messages accept numbers, flags,
  `PayabliLoggable` values, and strings only through the `safe:`, `identifier:` and `transactionId:` labels.
  The sample app can't reach that logger and uses the platform's `Logger`.
- **Comments state what is hard to change safely** — a security boundary, a wire contract, a concurrency
  rule, a platform quirk that fails without naming its cause — and the line that says what a declaration is.
  Most code carries none, deliberately. A request for more prose is usually a request for something that
  will drift out of step with the code.

## What is most useful in a review

- A claim in a comment or doc comment that the code under it no longer supports.
- A public API whose stated contract does not hold on some path, especially one that returns nil or throws
  where the documentation promises otherwise.
- A state machine that can reach a state nothing recovers from.
- Anything that widens what a shipped module exposes.
- A test that would still pass with the behaviour it names removed.
