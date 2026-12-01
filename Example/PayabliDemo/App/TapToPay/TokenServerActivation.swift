import Foundation

/// The demo's local token server's two activation routes, a QA shortcut.
///
/// This is not a pattern for a production app. A production app never fetches its own activation code: the
/// merchant's backend decides who may request one and how it reaches the merchant, who types it in.
enum TokenServerActivation {
    /// Asks the token server for a pending device's activation code.
    ///
    /// - Parameter activationId: The device's `activationId`.
    /// - Returns: The code the token server issued.
    /// - Throws: A transport error, or ``Refusal`` carrying the status line when the answer holds no code.
    static func issueCode(for activationId: String) async throws -> String {
        let (status, body) = try await post(
            to: DemoConfiguration.TokenServer.activationCodeURL,
            deviceId: activationId,
            timeout: 60
        )
        switch TokenServerCodeAnswer(status: status, body: body) {
        case let .code(code): return code
        case let .noCode(line): throw Refusal(message: line)
        }
    }

    /// Tells the token server this device's activation ID, so a code requested without one is issued for this
    /// device.
    ///
    /// - Parameter activationId: The device's `activationId`.
    /// - Throws: A transport error, or ``Refusal`` carrying the status line when the server did not take it.
    static func reportId(_ activationId: String) async throws {
        let (status, body) = try await post(
            to: DemoConfiguration.TokenServer.activationIdURL,
            deviceId: activationId,
            timeout: 15
        )
        guard (200 ..< 300).contains(status) else {
            throw Refusal(message: TokenServerCodeAnswer.statusLine(status: status, body: body))
        }
    }

    /// The token server's answer when it did not do what was asked.
    struct Refusal: LocalizedError {
        let message: String
        var errorDescription: String? {
            message
        }
    }

    private static func post(to url: URL, deviceId: String, timeout: TimeInterval) async throws -> (Int, Data) {
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(
            withJSONObject: ["entry": DemoConfiguration.entryPoint, "deviceId": deviceId]
        )
        let (data, response) = try await URLSession.shared.data(for: request)
        return ((response as? HTTPURLResponse)?.statusCode ?? 0, data)
    }
}
