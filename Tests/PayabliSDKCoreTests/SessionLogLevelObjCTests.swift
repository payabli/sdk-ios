@testable import PayabliSDKCore
import XCTest

/// The Objective-C setter reaches the same setting, and a number that names no level turns logging off
/// without stopping the process.
final class SessionLogLevelObjCTests: XCTestCase {
    override func tearDown() {
        LogLevelSetting.shared.clearExplicit()
        super.tearDown()
    }

    func testEachCodeSetsItsLevel() {
        let pairs: [(PayabliLogLevelCode, LogLevel)] = [
            (PayabliLogLevelCode.none, LogLevel.none),
            (.debug, .debug),
            (.info, .info),
            (.warn, .warn),
            (.error, .error),
            (.fault, .fault)
        ]
        for (code, level) in pairs {
            LogLevelSetting.shared.setExplicit(level == .debug ? .fault : .debug)
            PayabliSessionObjC.setLogLevel(code)
            XCTAssertEqual(LogLevelSetting.shared.effective, level, "code \(code.rawValue)")
        }
    }

    func testANumberThatNamesNoLevelTurnsLoggingOff() {
        for number in [6, 9, -1, Int.max, Int.min] {
            LogLevelSetting.shared.setExplicit(.debug)
            PayabliSessionObjC.setLogLevel(unsafeBitCast(number, to: PayabliLogLevelCode.self))
            XCTAssertEqual(LogLevelSetting.shared.effective, LogLevel.none, "number \(number)")
        }
    }
}
