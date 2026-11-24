import Foundation

/// The token server's answer to a request for an activation code.
///
/// Apart from `TokenServerActivation` because that type reads `DemoConfiguration`, which the demo's test target
/// cannot compile.
enum TokenServerCodeAnswer: Equatable, CustomStringConvertible {
    /// The code, kept as text so a leading zero survives.
    case code(String)
    /// No code, with the line that says why: `HTTP <status>`, then the server's detail when it gave one.
    case noCode(String)

    /// Reads an answer.
    ///
    /// - Parameter status: The HTTP status, or 0 when there was none.
    /// - Parameter body: The response body.
    init(status: Int, body: Data) {
        let fields = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
        if (200 ..< 300).contains(status), let code = fields?["code"] as? String, !code.isEmpty {
            self = .code(code)
        } else {
            self = .noCode(Self.statusLine(status: status, fields: fields))
        }
    }

    /// The code, or `nil` when the server issued none.
    var code: String? {
        if case let .code(code) = self { return code }
        return nil
    }

    var description: String {
        switch self {
        case .code: return "code(redacted)"
        case let .noCode(line): return "noCode(\(line))"
        }
    }

    /// `HTTP <status>`, then the server's `detail`, or its `error` when it gave no detail.
    ///
    /// - Parameter status: The HTTP status, or 0 when there was none.
    /// - Parameter body: The response body.
    /// - Returns: The line a refusal from the token server is shown as.
    static func statusLine(status: Int, body: Data) -> String {
        statusLine(status: status, fields: (try? JSONSerialization.jsonObject(with: body)) as? [String: Any])
    }

    private static func statusLine(status: Int, fields: [String: Any]?) -> String {
        let detail = (fields?["detail"] as? String) ?? (fields?["error"] as? String)
        return "HTTP \(status)" + (detail.map { ": \($0)" } ?? "")
    }
}
