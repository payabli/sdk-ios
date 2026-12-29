@testable import PayabliSDKCore
import PayabliSDKTestUtils
import XCTest

/// What a host's `setLogLevel` does to loggers built with the production initializer. Only `.error` and `.fault`
/// are probed: the unified log always keeps them, while `.debug` and `.info` depend on the system's configuration.
final class SessionLogLevelTests: XCTestCase {
    override func setUp() {
        super.setUp()
        PayabliSession.resetForTesting()
        XCTAssertFalse(PayabliLogger(category: .core).isLoggable(.fault), "the reset kept a level")
    }

    override func tearDown() {
        PayabliSession.resetForTesting()
        super.tearDown()
    }

    func testNothingIsWrittenUntilTheHostSetsALevel() {
        for category in PayabliLogger.Category.allCases {
            XCTAssertFalse(PayabliLogger(category: category).isLoggable(.fault), "\(category)")
            XCTAssertFalse(PayabliLogger(category: category).isLoggable(.error), "\(category)")
        }
    }

    func testTheLevelTheHostSetsIsTheCutoff() {
        let logger = PayabliLogger(category: .network)

        PayabliSession.setLogLevel(.debug)
        XCTAssertTrue(logger.isLoggable(.error))
        XCTAssertTrue(logger.isLoggable(.fault))

        PayabliSession.setLogLevel(.fault)
        XCTAssertFalse(logger.isLoggable(.error))
        XCTAssertTrue(logger.isLoggable(.fault))

        PayabliSession.setLogLevel(LogLevel.none)
        XCTAssertFalse(logger.isLoggable(.fault))
    }

    func testALevelSetBeforeInitializeHoldsAfterIt() throws {
        PayabliSession.setLogLevel(.error)

        _ = try PayabliSession.install(config: makeConfig(), wiring: testWiring())

        XCTAssertTrue(PayabliLogger(category: .core).isLoggable(.error))
    }

    func testALevelSetAfterInitializeReachesALoggerBuiltBeforeIt() throws {
        let builtFirst = PayabliLogger(category: .auth)
        _ = try PayabliSession.install(config: makeConfig(), wiring: testWiring())

        PayabliSession.setLogLevel(.error)

        XCTAssertTrue(builtFirst.isLoggable(.error))
    }

    func testTheLevelSurvivesAReinitializeAndAReplacedSession() throws {
        PayabliSession.setLogLevel(.error)
        let first = try PayabliSession.install(config: makeConfig(), wiring: testWiring())
        _ = try PayabliSession.install(config: makeConfig(), wiring: testWiring())
        XCTAssertTrue(PayabliLogger(category: .core).isLoggable(.error), "after a second initialize")

        first.machine.finish()
        let replacement = try PayabliSession.install(config: makeConfig(), wiring: testWiring())

        XCTAssertFalse(replacement === first)
        XCTAssertTrue(PayabliLogger(category: .core).isLoggable(.error), "after the session was replaced")
    }

    func testOneLoggerFollowsOnOffOn() {
        let logger = PayabliLogger(category: .tokenization)

        PayabliSession.setLogLevel(.debug)
        XCTAssertTrue(logger.isLoggable(.error))
        PayabliSession.setLogLevel(LogLevel.none)
        XCTAssertFalse(logger.isLoggable(.error))
        PayabliSession.setLogLevel(.debug)
        XCTAssertTrue(logger.isLoggable(.error))
    }

    private func makeConfig() throws -> PayabliConfig {
        try PayabliConfig(entryPoint: "demo", environment: .sandbox, tokenProvider: { "tok" })
    }

    private func testWiring() -> SessionWiring {
        SessionWiring(telemetryTransport: InMemoryTelemetryTransport())
    }
}
