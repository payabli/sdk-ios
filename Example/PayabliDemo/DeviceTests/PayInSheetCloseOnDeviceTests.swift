@testable import PayabliSDKCore
@testable import PayabliSDKPayIn
import SwiftUI
import XCTest

/// The SDK's sheet closed through its binding, in the app's own window, where the sheet plays its close animation.
@MainActor
final class PayInSheetCloseOnDeviceTests: XCTestCase {
    func testAnInlineFormShownAsTheHostClosesTheSheetDrawsTheFlowWhileTheSheetCloses() throws {
        let payIn = try PayabliPayIn(session: PayabliSession(
            config: PayabliConfig(entryPoint: "devicetests", environment: .sandbox, tokenProvider: { "t" }),
            wiring: .production,
            sink: SdkStateSink(),
            predecessor: nil
        ))
        var secondForms = 0
        payIn.formLease.secondFormFound = { secondForms += 1 }
        let presentation = Presentation()
        let inline = PayabliPayInViewModel(
            component: payIn,
            operation: .capture(PayabliPayInRequestConfiguration(paymentDetails: PayabliPayInPaymentDetails(totalAmount: 1))),
            configuration: PayabliPayInFormConfiguration(allowedMethods: [.card])
        )
        let host = UIHostingController(rootView: SheetOrInline(
            payIn: payIn,
            presentation: presentation,
            inline: PayabliPayInForm(viewModel: inline, onCompleted: { _ in }, onFailed: { _ in }, onMethodChanged: { _ in })
        ))
        let window = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first?.keyWindow)
        let previousRoot = window.rootViewController
        window.rootViewController = host
        addTeardownBlock { window.rootViewController = previousRoot }

        run(until: { payIn.formLease.isHeld(by: inline) })
        presentation.isSheetPresented = true
        run(until: { host.presentedViewController != nil && !payIn.formLease.isHeld(by: inline) })
        XCTAssertNotNil(host.presentedViewController, "the sheet is up and its form draws the flow")
        run(until: { host.presentedViewController?.isBeingPresented == false })

        presentation.isSheetPresented = false
        run(until: { payIn.formLease.isHeld(by: inline) })

        XCTAssertTrue(payIn.formLease.isHeld(by: inline), "the form shown in the same update as the close draws the flow")
        XCTAssertNotNil(host.presentedViewController, "while the sheet is still closing")
        XCTAssertEqual(secondForms, 0)
        run(until: { host.presentedViewController == nil })
    }

    private func run(until condition: () -> Bool, timeout: TimeInterval = 5) {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.005))
        }
    }
}

private final class Presentation: ObservableObject {
    @Published var isSheetPresented = false
}

/// The host's screen: an inline form over the flow, replaced by the SDK's sheet while the sheet is up.
private struct SheetOrInline: View {
    let payIn: PayabliPayIn
    @ObservedObject var presentation: Presentation
    let inline: PayabliPayInForm

    var body: some View {
        VStack {
            if !presentation.isSheetPresented {
                inline
            }
        }
        .payabliPayInSheet(
            isPresented: $presentation.isSheetPresented,
            payIn: payIn,
            operation: .capture(PayabliPayInRequestConfiguration(paymentDetails: PayabliPayInPaymentDetails(totalAmount: 1))),
            configuration: PayabliPayInFormConfiguration(allowedMethods: [.card]),
            onCompleted: { _ in },
            onFailed: { _ in },
            onMethodChanged: { _ in }
        )
    }
}
