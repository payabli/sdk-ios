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

    /// The bridged form of `PayabliSession.setLogLevel(_:)`. No record is held back by it yet.
    ///
    /// Callable before `initialize`.
    ///
    /// - Parameter level: the lowest severity asked for.
    @objc public static func setLogLevel(_ level: PayabliLogLevelCode) {
        // Nothing reads the level yet, so it is dropped here.
        _ = level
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
