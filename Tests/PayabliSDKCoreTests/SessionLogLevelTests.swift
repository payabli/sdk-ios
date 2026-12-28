import PayabliSDKCore
import XCTest

/// The Swift setter as a host calls it. Nothing reads the level yet, so this pins the call's shape.
final class SessionLogLevelTests: XCTestCase {
    func testTheSetterTakesEveryLevel() {
        for level in [LogLevel.debug, .info, .warn, .error, .fault, LogLevel.none] {
            PayabliSession.setLogLevel(level)
        }
    }
}
