#if canImport(PayabliCardReaderCore)
    import Network
    @testable import PayabliCardReaderCore
    import XCTest

    /// The network monitor a reader starts does not outlive the reader.
    final class FiservTTPCardReaderMonitorTests: XCTestCase {
        func testAReaderReleasedWithoutFinalizeStopsItsMonitor() {
            weak var monitor: NWPathMonitor?
            autoreleasepool {
                let reader = Self.makeReader()
                monitor = Self.pathMonitor(of: reader)
                XCTAssertNotNil(monitor)
            }

            waitUntilReleased { monitor == nil }
        }

        private func waitUntilReleased(_ released: @escaping () -> Bool) {
            let gone = expectation(for: NSPredicate { _, _ in released() }, evaluatedWith: nil)
            wait(for: [gone], timeout: 5)
        }

        private static func makeReader() -> FiservTTPCardReader {
            FiservTTPCardReader(configuration: FiservTTPConfig(
                secretKey: "s", apiKey: "a", environment: .Sandbox, currencyCode: "USD", merchantId: "m",
                merchantName: "n", merchantCategoryCode: "5999", terminalId: "t", terminalProfileId: "p"
            ))
        }

        /// The monitor is private to the vendored reader, so it is read by reflection.
        private static func pathMonitor(of reader: FiservTTPCardReader) -> NWPathMonitor? {
            Mirror(reflecting: reader).children.first { $0.label == "pathMonitor" }?.value as? NWPathMonitor
        }
    }
#endif
