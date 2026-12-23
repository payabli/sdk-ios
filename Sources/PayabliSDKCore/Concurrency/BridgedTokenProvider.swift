import Foundation

/// Wraps an ObjC completion-block token source in a `PayabliTokenRefresh` continuation.
/// Whichever of the host's completion block or a cancellation resumes it first swaps the stored
/// continuation away, so a second completion call is a no-op rather than a double resume.
///
/// - Parameter errorDomain: the `NSError` domain for an answer of nil token and nil error.
/// - Parameter tokenHandler: the host's block, answered once with the token or an `NSError`; a second answer is a no-op.
/// - Returns: the wrapped source `PayabliAuth` calls; it throws `CancellationError` when given up on first.
package func bridgedTokenProvider(
    errorDomain: String,
    _ tokenHandler: @escaping (@escaping (String?, NSError?) -> Void) -> Void
) -> PayabliTokenRefresh {
    let sendable = UncheckedSendableBox(tokenHandler)
    return {
        let pending = Locked<CheckedContinuation<String, Error>?>(nil)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<String, Error>) in
                pending.withLock { $0 = continuation }
                // A cancellation that raced this setup found nothing to resume yet; caught here
                // instead, so a task already cancelled when this call started does not wait on a
                // host that will never call back.
                guard !Task.isCancelled else {
                    let toResume = pending.withLock { stored -> CheckedContinuation<String, Error>? in
                        defer { stored = nil }
                        return stored
                    }
                    toResume?.resume(throwing: CancellationError())
                    return
                }
                sendable.value { token, error in
                    let toResume = pending.withLock { stored -> CheckedContinuation<String, Error>? in
                        defer { stored = nil }
                        return stored
                    }
                    guard let toResume else { return }
                    if let error {
                        toResume.resume(throwing: error)
                    } else if let token {
                        toResume.resume(returning: token)
                    } else {
                        toResume.resume(throwing: NSError(
                            domain: errorDomain,
                            code: -1,
                            userInfo: [NSLocalizedDescriptionKey:
                                "tokenHandler returned nil token and nil error"]
                        ))
                    }
                }
            }
        } onCancel: {
            let toResume = pending.withLock { stored -> CheckedContinuation<String, Error>? in
                defer { stored = nil }
                return stored
            }
            toResume?.resume(throwing: CancellationError())
        }
    }
}

/// Threads an ObjC block through a Swift `@Sendable` closure. ObjC blocks are heap-allocated and
/// copy-on-capture, but Swift does not infer `@Sendable` for the input function type; this opts out
/// of that check explicitly at the boundary.
///
/// Not `package`: only `bridgedTokenProvider` above needs to be reachable from the other targets,
/// and this stays an implementation detail of it.
private struct UncheckedSendableBox<Value>: @unchecked Sendable {
    let value: Value
    init(_ value: Value) {
        self.value = value
    }
}
