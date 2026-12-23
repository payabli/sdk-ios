import Foundation
import os
import PayabliSDKCore
import SwiftUI

@main
struct PayabliDemoQAApp: App {
    var body: some Scene {
        WindowGroup {
            WithDemoSession { session, terminal in
                DemoTabs(session: session, terminal: terminal)
            }
        }
    }
}

/// The app's tabs, built once the session has started.
struct DemoTabs: View {
    private let session: PayabliSession

    @StateObject private var paymentMethod: PayInFlowHandle

    @StateObject private var paymentCapture: PayInFlowHandle

    @StateObject private var terminal: TapToPayTerminal

    @StateObject private var simpleCapture: PayInFlowHandle

    @StateObject private var simpleSave: PayInFlowHandle

    @StateObject private var simpleAuthorize: PayInFlowHandle

    @AppStorage(ConfigurationQAView.showsSimpleCaptureKey) private var showsSimpleCapture = false

    /// One owner for the token probes, so a tab that has finished its backend
    /// step still reflects an answer another tab has since had. One entry per
    /// token function, because a backend may scope them separately.
    @StateObject private var tokenProbes = TokenProbeResults(
        fetchCardPresent: { try await Secrets.fetchAccessToken() },
        fetchStoredMethod: { try await Secrets.fetchPaymentMethodAccessToken() },
        fetchCapture: { try await Secrets.fetchPaymentCaptureAccessToken() }
    )

    /// Shared so the Configuration tab can set it and the payment tabs can
    /// read it. In memory only.
    @StateObject private var demoCustomer = DemoCustomerSetting()

    init(session: PayabliSession, terminal: TapToPayTerminal) {
        self.session = session
        _terminal = StateObject(wrappedValue: terminal)
        _paymentMethod = StateObject(wrappedValue: PayInSessions.storedMethod(session: session))
        _paymentCapture = StateObject(wrappedValue: PayInSessions.capture(session: session))
        _simpleCapture = StateObject(wrappedValue: PayInSessions.capture(session: session))
        _simpleSave = StateObject(wrappedValue: PayInSessions.storedMethod(session: session))
        _simpleAuthorize = StateObject(wrappedValue: PayInSessions.authorize(session: session))
    }

    var body: some View {
        TabView {
            PaymentMethodQAView(paymentFlow: paymentMethod)
                .tabItem {
                    Label("Save", systemImage: "creditcard")
                }

            PaymentCaptureQAView(paymentFlow: paymentCapture)
                .tabItem {
                    Label("Capture", systemImage: "dollarsign.circle")
                }

            if showsSimpleCapture {
                SimpleCaptureView(captureFlow: simpleCapture, authorizeFlow: simpleAuthorize, saveFlow: simpleSave)
                    .tabItem {
                        Label("S-Capture", systemImage: "dollarsign.circle")
                    }
            }

            PaymentTapToPayQAView(terminal: terminal)
                .tabItem {
                    Label("TapToPay", systemImage: "wave.3.right")
                }

            ConfigurationQAView(readDeviceId: { await SessionDeviceId.read(session) })
                .tabItem {
                    Label("Config", systemImage: "gearshape")
                }
        }
        // The app-wide tint. The palette lives in one Swift file rather than an
        // asset catalogue, so it is set here instead of by an AccentColor asset.
        .tint(.payabliPrimary)
        .environmentObject(tokenProbes)
        .environmentObject(demoCustomer)
    }
}

#Preview {
    WithDemoSession { session, terminal in
        TabView {
            PaymentMethodQAView(paymentFlow: PayInSessions.preview(session: session))
                .tabItem {
                    Label("Save", systemImage: "creditcard")
                }

            PaymentCaptureQAView(paymentFlow: PayInSessions.preview(session: session))
                .tabItem {
                    Label("Capture", systemImage: "dollarsign.circle")
                }

            SimpleCaptureView(
                captureFlow: PayInSessions.preview(session: session),
                authorizeFlow: PayInSessions.preview(session: session),
                saveFlow: PayInSessions.preview(session: session)
            )
            .tabItem {
                Label("S-Capture", systemImage: "dollarsign.circle")
            }

            // The terminal is constructed but never initialized here, so the preview
            // makes no network call and touches neither App Attest nor the reader.
            // Pre-flight still renders, and reports the Simulator honestly.
            PaymentTapToPayQAView(terminal: terminal)
                .tabItem {
                    Label("TapToPay", systemImage: "wave.3.right")
                }

            ConfigurationQAView(readDeviceId: { await SessionDeviceId.read(session) })
                .tabItem {
                    Label("Config", systemImage: "gearshape")
                }
        }
        .environmentObject(TokenProbeResults.inert())
        .environmentObject(DemoCustomerSetting())
    }
}

/// The one session this app runs on, started before any flow or terminal is built.
///
/// Each token function in `Secrets` stays its own setting for the probes on the Config tab. The
/// session takes one provider, because the process has one session for every capability.
enum DemoSession {
    /// Idempotent: a second call with the same values returns the session already started.
    ///
    /// The entry point is a constant here, so this app treats a rejection as a build it should not
    /// ship. A host reading one from its own backend catches instead, and shows the payer something.
    ///
    /// A canvas preview gets a session no merchant answers to, so a preview cannot reach a backend.
    static func start() async -> PayabliSession {
        let isPreview = ProcessInfo.processInfo.environment["XCODE_RUNNING_FOR_PREVIEWS"] == "1"
        // The SDK writes no logs until the host sets a level. This app turns them on in its own debug build only,
        // so a release build of it stays silent.
        #if DEBUG
            PayabliSession.setLogLevel(.debug)
        #endif
        do {
            return try await PayabliSession.initialize(config: PayabliConfig(
                entryPoint: isPreview ? "preview-entry" : DemoConfiguration.entryPoint,
                environment: DemoConfiguration.environment.sdkEnvironment,
                tokenProvider: isPreview ? { "preview-token" } : { try await Secrets.fetchAccessToken() }
            ))
        } catch {
            preconditionFailure("The session could not start: \(error)")
        }
    }
}

/// Shows `content` once the session has started and the terminal is built on it, and a
/// spinner until then.
struct WithDemoSession<Content: View>: View {
    @ViewBuilder let content: (PayabliSession, TapToPayTerminal) -> Content
    @State private var started: (session: PayabliSession, terminal: TapToPayTerminal)?

    var body: some View {
        if let started {
            content(started.session, started.terminal)
        } else {
            ProgressView()
                .task {
                    let session = await DemoSession.start()
                    started = (session, await TapToPaySessions.terminal())
                }
        }
    }
}
