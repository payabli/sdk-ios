import Foundation

/// Starts the session from Objective-C, which can hold neither `PayabliSession` nor `PayabliConfig`.
///
/// It installs the same session `PayabliSession.initialize(config:)` does, so a host bridging both
/// languages runs one session whichever starts it.
private let sessionErrorDomain = "com.payabli.session"

@objc(PayabliSessionObjC)
public final class PayabliSessionObjC: NSObject {
    @available(*, unavailable)
    override private init() {
        fatalError("unavailable")
    }

    /// The installed session's `deviceId`, and also `nil` before `initialize` has run.
    @objc public static var deviceId: String? {
        PayabliSession.current?.deviceId
    }

    /// The bridged form of `PayabliSession.initialize(config:)`.
    ///
    /// `tokenHandler` receives a `(token, error) -> Void` callback the host calls exactly once, with
    /// either an access token or an `NSError`.
    ///
    /// - Parameter tokenHandler: the host's block, called with a completion it answers exactly once
    ///   with an access token or an `NSError`.
    /// - Parameter entryPoint: the partner integration point, refused when blank.
    /// - Parameter environment: the API environment every base URL is taken from.
    @objc public static func initialize(
        tokenHandler: @escaping (@escaping (String?, NSError?) -> Void) -> Void,
        entryPoint: String,
        environment: PayabliEnvironment
    ) async throws {
        do {
            let config = try PayabliConfig(
                entryPoint: entryPoint,
                environment: environment,
                tokenProvider: bridgedTokenProvider(errorDomain: sessionErrorDomain, tokenHandler)
            )
            try await PayabliSession.initialize(config: config)
        } catch {
            throw error.payabliNSError(domain: sessionErrorDomain)
        }
    }

    /// The bridged form of `PayabliSession.setLogLevel(_:)`.
    ///
    /// Callable before `initialize`. A number that names no level is read as `PayabliLogLevelCodeNone`.
    ///
    /// An SDK built for release, as its XCFrameworks are, writes each record's text as private, which the log shows
    /// as `<private>`.
    ///
    /// - Parameter level: the lowest severity to write; `PayabliLogLevelCodeNone` writes nothing.
    @objc public static func setLogLevel(_ level: PayabliLogLevelCode) {
        PayabliSession.setLogLevel(PayabliLogLevelCode(rawValue: level.rawValue)?.logLevel ?? LogLevel.none)
    }
}

/// ``LogLevel`` for Objective-C. Raw values are public API: do not reorder or renumber.
///
/// `none` is 0, so an Objective-C variable nobody set holds the level that admits nothing.
@objc public enum PayabliLogLevelCode: Int, Sendable {
    case none = 0
    case debug = 1
    case info = 2
    case warn = 3
    case error = 4
    case fault = 5
}

extension PayabliLogLevelCode {
    /// The Swift level. Read only after `init(rawValue:)` has accepted the number, because a switch over a
    /// number no case names stops the process.
    var logLevel: LogLevel {
        switch self {
        case PayabliLogLevelCode.none: LogLevel.none
        case .debug: .debug
        case .info: .info
        case .warn: .warn
        case .error: .error
        case .fault: .fault
        }
    }
}
