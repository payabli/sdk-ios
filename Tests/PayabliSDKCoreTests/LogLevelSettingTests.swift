@testable import PayabliSDKCore
import XCTest

/// The setting keeps the host's level apart from the automatic one, so an explicit `none` is silence and an
/// unset level falls back.
final class LogLevelSettingTests: XCTestCase {
    private let explicitLevels: [LogLevel] = [.debug, .info, .warn, .error, .fault, LogLevel.none]
    private let automaticLevels: [LogLevel] = [LogLevel.none, .debug]

    func testUnsetReadsTheAutomaticLevel() {
        for automatic in automaticLevels {
            XCTAssertEqual(LogLevelSetting(automatic: automatic).effective, automatic)
        }
    }

    func testAnExplicitLevelWinsOverEveryAutomaticLevel() {
        for automatic in automaticLevels {
            for explicit in explicitLevels {
                let setting = LogLevelSetting(automatic: automatic)
                setting.setExplicit(explicit)
                XCTAssertEqual(setting.effective, explicit, "explicit \(explicit) over automatic \(automatic)")
            }
        }
    }

    func testAnExplicitNoneStaysSilenceOverAnAutomaticDebug() {
        let setting = LogLevelSetting(automatic: .debug)
        setting.setExplicit(LogLevel.none)

        XCTAssertEqual(setting.effective, LogLevel.none)
    }

    func testOnOffOnEndsOnTheLastLevelSet() {
        let setting = LogLevelSetting(automatic: LogLevel.none)

        setting.setExplicit(.debug)
        XCTAssertEqual(setting.effective, .debug)
        setting.setExplicit(LogLevel.none)
        XCTAssertEqual(setting.effective, LogLevel.none)
        setting.setExplicit(.debug)
        XCTAssertEqual(setting.effective, .debug)
    }

    func testClearingTheExplicitLevelFallsBackToTheAutomaticOne() {
        for automatic in automaticLevels {
            let setting = LogLevelSetting(automatic: automatic)
            setting.setExplicit(.fault)
            setting.clearExplicit()

            XCTAssertEqual(setting.effective, automatic)
        }
    }

    func testTheSharedSettingDerivesNothingFromTheBuild() {
        let setting = LogLevelSetting.shared
        setting.clearExplicit()
        defer { setting.clearExplicit() }

        XCTAssertEqual(setting.effective, LogLevel.none)
    }

    func testNoneIsTheOnlyLevelNoRecordCarries() {
        XCTAssertEqual(explicitLevels.filter { !$0.isRecordLevel }, [LogLevel.none])
    }
}
