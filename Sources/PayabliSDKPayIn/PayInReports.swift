import Foundation
import PayabliSDKCore

/// What the card-not-present flow reports about each operation it runs, as belonging to the session it runs on.
///
/// Reports run in order off the caller's path, each stamped with the time it is made. No instrument or payer data.
@MainActor
final class PayInReports {
    enum Operation {
        case capture
        case authorize
        case storeMethod
        case void
        case read

        var event: String {
            switch self {
            case .capture: TelemetryEventName.payinCaptureCompleted
            case .authorize: TelemetryEventName.payinAuthorizeCompleted
            case .storeMethod: TelemetryEventName.payinStoreMethodCompleted
            case .void: TelemetryEventName.payinVoidCompleted
            case .read: TelemetryEventName.payinReadCompleted
            }
        }
    }

    /// Whether the SDK-drawn form submitted the operation or the host called the member.
    enum Origin: String {
        case form
        case direct
    }

    private let session: TelemetrySessionContext?

    /// - Parameter session: the session the flow runs on, which every report carries; `nil` for a flow built on a
    ///   bare transport, whose reports belong to whichever session is installed.
    init(session: TelemetrySessionContext?) {
        self.session = session
    }

    /// Reports an operation that ran, by how it ended.
    ///
    /// - Parameter operation: what ran.
    /// - Parameter origin: who started it.
    /// - Parameter method: the kind of payment method, or nil when the operation names none.
    /// - Parameter duration: how long it took; a refusal before anything was sent carries none.
    /// - Parameter error: what it threw, or nil when it succeeded.
    /// - Parameter refusedLocally: whether the operation refused its request before anything was sent, which the
    ///   error alone does not show when it reports the payment as still open.
    /// - Parameter reserved: the attempt number and correlator of the key the operation took, or nil when it took
    ///   none.
    func completed(
        _ operation: Operation,
        origin: Origin,
        method: String?,
        after duration: Duration?,
        error: (any Error)?,
        refusedLocally: Bool = false,
        reserved: PayInAttemptRecord.Reserved? = nil
    ) {
        let now = Date()
        let outcome = error.map { refusedLocally ? "refused_locally" : Self.outcome(of: $0) } ?? "approved"
        var properties = [TelemetryProperty.outcome.rawValue: outcome, TelemetryProperty.origin.rawValue: origin.rawValue]
        if let method {
            properties[TelemetryProperty.method.rawValue] = method
        }
        // A second submission refused while one runs is counted by its outcome alone.
        if let error, !Self.isSingleFlightRefusal(error) {
            let told = (error as? any PayabliError)
                ?? PayabliGenericError(type: Self.isCancellation(error) ? .userCancelled : .unknown, reason: "")
            properties[TelemetryProperty.code.rawValue] = told.type.rawValue
            properties[TelemetryProperty.errorNumber.rawValue] = String(told.code)
            properties[TelemetryProperty.failureType.rawValue] = Self.failureType(of: error)
        }
        if outcome != "refused_locally", let duration {
            properties[TelemetryProperty.durationMs.rawValue] = Self.milliseconds(duration)
        }
        if let reserved {
            properties[TelemetryProperty.attempt.rawValue] = String(reserved.attempt)
        }
        let correlator = reserved?.correlator
        if let session {
            TelemetryRecorders.recordFor(
                session, operation.event, properties: properties, occurredAt: now, paymentCorrelator: correlator
            )
        } else {
            TelemetryRecorders.record(operation.event, properties: properties, occurredAt: now, paymentCorrelator: correlator)
        }
    }

    /// The `method` a payment reports: a channel such as cash or a cloud device names no instrument, so reports none.
    ///
    /// - Parameter method: the payment's method.
    /// - Returns: `card`, `bank` or `check`, or nil.
    static func method(of method: PayabliPayInPaymentMethod) -> String? {
        switch method {
        case .card: "card"
        case .bankAccount: "bank"
        case let .stored(stored): self.method(of: stored.method)
        case .check: "check"
        case .cash, .cloudDevice: nil
        }
    }

    /// The `method` a stored method reports.
    ///
    /// - Parameter type: the method's kind.
    /// - Returns: `card` or `bank`.
    static func method(of type: PayabliPayInStoredMethodType) -> String {
        switch type {
        case .card: "card"
        case .bankAccount: "bank"
        }
    }

    /// The `method` a method being stored reports.
    ///
    /// - Parameter type: the method's kind.
    /// - Returns: `card` or `bank`.
    static func method(of type: PayabliPayInMethodType) -> String {
        switch type {
        case .card: "card"
        case .bankAccount: "bank"
        }
    }

    /// The operation a form submission is counted under.
    ///
    /// - Parameter kind: the operation the form submits.
    /// - Returns: the reported operation.
    static func operation(of kind: PayabliPayInOperation.Kind) -> Operation {
        switch kind {
        case .storePaymentMethod: .storeMethod
        case .capture: .capture
        case .authorize: .authorize
        }
    }

    /// How an operation that threw ended, keyed on what the caller was told.
    ///
    /// - Parameter error: what the operation threw.
    /// - Returns: `refused_locally`, `refused`, `declined`, `interrupted` or `failed`.
    static func outcome(of error: any Error) -> String {
        if isCancellation(error) {
            return "interrupted"
        }
        if isRefusedBeforeSending(error) {
            return "refused_locally"
        }
        switch (error as? any PayabliError)?.type {
        // Checked after the local refusals, which share this type: here it is the service refusing a field.
        case .validation: return "refused"
        case .paymentDeclined: return "declined"
        case .userCancelled: return "interrupted"
        case .invalidConfiguration, .retryNotSamePayment, .paymentReferenceOpen: return "refused_locally"
        default: return "failed"
        }
    }

    /// Whether an error is the SDK refusing a request before sending it.
    ///
    /// - Parameter error: what the attempt threw, before anything wrapped it.
    /// - Returns: whether nothing was sent because the SDK refused it.
    static func isRefusedBeforeSending(_ error: any Error) -> Bool {
        switch error {
        case is PayabliPayInError.InvalidInput, is PayabliPayInError.AlreadySubmitting:
            true
        default:
            false
        }
    }

    private static func isSingleFlightRefusal(_ error: any Error) -> Bool {
        error is PayabliPayInError.AlreadySubmitting
    }

    private static func isCancellation(_ error: any Error) -> Bool {
        if PayInInterruption.isCancellation(error) {
            return true
        }
        guard let unsettled = error as? PayabliPayInError.Unsettled else { return false }
        return unsettled.redactedCause.simpleTypeName == "CancellationError"
    }

    /// The simple name of the type the SDK converted or redacted, never a message or a cause chain.
    ///
    /// - Parameter error: what the operation threw.
    /// - Returns: the converted or redacted type's name, or the thrown type's otherwise, a platform error by its Swift
    ///   type.
    static func failureType(of error: any Error) -> String {
        if let unsettled = error as? PayabliPayInError.Unsettled {
            return unsettled.redactedCause.simpleTypeName
        }
        if let redacted = (error as? PayabliGenericError)?.underlying as? RedactedCause {
            return redacted.simpleTypeName
        }
        return RedactedCause(error).simpleTypeName
    }

    private static func milliseconds(_ duration: Duration) -> String {
        let (seconds, attoseconds) = duration.components
        return String(seconds * 1000 + attoseconds / 1_000_000_000_000_000)
    }
}

/// What the attempt under an operation did with its key, for the report around it.
///
/// Bound as a task-local by the report around each operation. The error a retry under a held key throws reports
/// the payment as still open, so it cannot carry whether the attempt was refused before anything was sent.
final class PayInAttemptRecord: @unchecked Sendable {
    /// What the report keeps of the key an attempt took: never the key, only which time it was taken and its
    /// correlator.
    struct Reserved: Equatable {
        /// The n-th time the key was taken, from 1. A send refused on the device after it took the key counts, and
        /// so does a retry that never left the device, so the next send that leaves counts on from it.
        let attempt: Int
        /// The digest every event of the key's attempts carries.
        let correlator: TelemetryPaymentCorrelator
    }

    /// The record of the operation running in this task, or nil outside a reported operation.
    @TaskLocal static var current: PayInAttemptRecord?

    private let lock = NSLock()
    private var isRefused = false
    private var taken: Reserved?

    /// Whether an attempt under this record was refused before anything was sent.
    var wasRefused: Bool {
        lock.withLock { isRefused }
    }

    /// The attempt number and correlator of the last key taken under this record, or nil when none was taken.
    var reserved: Reserved? {
        lock.withLock { taken }
    }

    /// Marks the attempt as refused on the device before anything was sent, so it reports `refused_locally`.
    func refuse() {
        lock.withLock { isRefused = true }
    }

    /// Records the attempt number and correlator of the key an attempt took.
    ///
    /// - Parameter reserved: the reservation's attempt and correlator.
    func take(_ reserved: Reserved) {
        lock.withLock { taken = reserved }
    }
}

extension PayInAttemptRecord: CustomStringConvertible, CustomReflectable {
    /// Whether the attempt was refused and which attempt it took, never the correlator.
    var description: String {
        "PayInAttemptRecord(refused: \(wasRefused), attempt: \(reserved.map { String($0.attempt) } ?? "nil"))"
    }

    /// What `dump` and `po` show: the same two values.
    var customMirror: Mirror {
        Mirror(self, children: ["refused": wasRefused, "attempt": reserved?.attempt as Any], displayStyle: .class)
    }
}

extension PayInAttemptRecord.Reserved: CustomStringConvertible, CustomReflectable {
    /// The attempt number alone: the correlator is left out.
    var description: String {
        "Reserved(attempt: \(attempt))"
    }

    /// What `dump` and `po` show: the attempt number.
    var customMirror: Mirror {
        Mirror(self, children: ["attempt": attempt], displayStyle: .struct)
    }
}
