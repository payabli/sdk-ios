import Foundation

/// A value behind an `NSLock`, read and written only inside ``withLock(_:)``.
///
/// A reference type, so a closure that captures it changes the one shared value. `withLock` returns a copy of
/// what its body derives, so the lock is released before the caller acts on it.
final class Locked<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value

    /// - Parameter value: the value to protect.
    init(_ value: Value) {
        self.value = value
    }

    /// Runs `body` on the protected value while holding the lock.
    ///
    /// - Parameter body: what to do to the protected value, reading and writing it through the inout argument.
    /// - Returns: what `body` derived from the protected value.
    func withLock<R>(_ body: (inout Value) -> R) -> R {
        lock.lock()
        defer { lock.unlock() }
        return body(&value)
    }
}
