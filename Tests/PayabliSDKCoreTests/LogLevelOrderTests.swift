import PayabliSDKCore
import XCTest

/// The ladder's order is what a cutoff compares, so these pin it as a host sees it.
final class LogLevelOrderTests: XCTestCase {
    private let ladder: [LogLevel] = [.debug, .info, .warn, .error, .fault, LogLevel.none]

    func testEachLevelIsLessSevereThanEveryLevelAfterIt() {
        for (lowerIndex, lower) in ladder.enumerated() {
            for higher in ladder[(lowerIndex + 1)...] {
                XCTAssertLessThan(lower, higher, "\(lower) should sort before \(higher)")
            }
        }
    }

    func testNoneSortsAboveEveryRecordLevel() {
        for level in ladder.dropLast() {
            XCTAssertLessThan(level, LogLevel.none)
        }
    }

    func testTheLadderHasExactlyTheseSixCases() {
        // A case added to the enum fails to compile here, so the ladder above is reviewed with it.
        for level in ladder {
            switch level {
            case .debug, .info, .warn, .error, .fault, LogLevel.none: break
            }
        }
        XCTAssertEqual(Set(ladder).count, 6)
    }
}
