import Foundation
@testable import PayabliSDKCore
import XCTest

/// Records every line written, so a test can assert what a log never carries.
final class LogLineSink: LogSink, @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [String] = []

    var lines: [String] {
        lock.withLock { recorded }
    }

    var logger: PayabliLogger {
        PayabliLogger(category: .taptopay, sink: self)
    }

    func isLoggable(level _: LogLevel, category _: PayabliLogger.Category) -> Bool {
        true
    }

    func write(level _: LogLevel, category _: PayabliLogger.Category, message: PayabliLogMessage) {
        lock.withLock { recorded.append(message.rendered) }
    }
}

/// Answers every request the same way, and keeps what it was sent.
final class RecordingRouteTransport: PayabliTransport, @unchecked Sendable {
    enum Answer: Sendable {
        case status(Int, body: Data)
        case error(any Error)
    }

    private let answer: Answer
    private let lock = NSLock()
    private var requests: [PayabliRequest] = []

    init(answer: Answer) {
        self.answer = answer
    }

    var sent: [PayabliRequest] {
        lock.withLock { requests }
    }

    func perform(_ request: PayabliRequest) async throws -> PayabliResponse {
        lock.withLock { requests.append(request) }
        switch answer {
        case let .status(code, body): return PayabliResponse(statusCode: code, headers: [:], body: body)
        case let .error(error): throw error
        }
    }

    func performV2<T: Decodable & Sendable>(_: PayabliRequest, decoding _: T.Type) async throws -> PayabliV2Envelope<T> {
        throw URLError(.unsupportedURL)
    }
}

/// Asserts a line containing `needle` was written. Run it before ``assertNoneLogged(_:in:file:line:)``, which passes on a
/// path that went silent.
func assertLineLogged(_ needle: String, in sink: LogLineSink, file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertTrue(
        sink.lines.contains { $0.contains(needle) },
        "no record matching \"\(needle)\" — wrote: \(sink.lines)",
        file: file,
        line: line
    )
}

/// Asserts that something was written and that none of `values` appears in any line, whole or as its last four
/// characters.
///
/// - Parameter values: the values that must not appear.
/// - Parameter sink: the lines the run logged.
/// - Parameter file: the file a failure is reported against.
/// - Parameter line: the line a failure is reported against.
func assertNoneLogged(_ values: [String], in sink: LogLineSink, file: StaticString = #filePath, line: UInt = #line) {
    let lines = sink.lines
    XCTAssertFalse(lines.isEmpty, "nothing was logged, so absence proves nothing", file: file, line: line)
    for value in values {
        for needle in [value, String(value.suffix(4))] {
            XCTAssertFalse(lines.contains { $0.contains(needle) }, "\"\(needle)\" reached the log: \(lines)", file: file, line: line)
        }
    }
}

extension PayabliLogger {
    /// A logger whose cutoff lets every record through, so a test reads what each path writes whatever the
    /// host's level. Production has no such initializer: a shipping logger reads the host's level.
    ///
    /// - Parameter category: the diagnostics category records are written under.
    /// - Parameter sink: where the records go.
    init(category: Category, sink: any LogSink) {
        self.init(category: category, cutoff: { .debug }, sink: sink)
    }
}
