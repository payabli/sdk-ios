@testable import PayabliSDKCore
@testable import PayabliSDKTapToPay
import XCTest

/// A session state is logged by its name alone. A state that carries a value, such as the activation id, logs the
/// name without it.
final class SessionStateLoggingTests: XCTestCase {
    func testEachStateIsLoggedByItsName() {
        let states: [(PayabliTTPSessionState, String)] = [
            (.idle, "idle"),
            (.attestingDevice, "attesting_device"),
            (.fetchingConfig, "fetching_config"),
            (.initializingReader(percent: 37), "initializing_reader"),
            (.ready, "ready"),
            (.charging(activity: .opening), "charging"),
            (.sessionExpired, "session_expired"),
            (.reinitializing, "reinitializing"),
            (.pendingActivation(activationId: "SENTINEL-ACTIVATION"), "pending_activation"),
            (.pendingTerms, "pending_terms"),
            (.failed(reason: PayabliTTPFailureReason.allCases[0]), "failed")
        ]

        for (state, name) in states {
            let message: PayabliLogMessage = "state=\(state)"

            XCTAssertEqual(message.rendered, "state=\(name)")
        }
    }

    func testEachDeviceRouteIsLoggedByItsName() {
        for route in DeviceRoute.allCases {
            let message: PayabliLogMessage = "route=\(route)"

            XCTAssertEqual(message.rendered, "route=\(route.rawValue)")
        }
    }

    func testEachReaderCredentialKeyIsLoggedByTheKeyItReads() {
        for key in ReaderCredentialKey.allCases {
            let message: PayabliLogMessage = "key=\(key)"

            XCTAssertEqual(message.rendered, "key=\(key.rawValue)")
        }
    }
}
