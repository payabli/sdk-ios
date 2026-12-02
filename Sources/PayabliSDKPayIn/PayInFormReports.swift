import Foundation
import PayabliSDKCore

/// What the drawn form reports, as belonging to the session its flow runs on.
///
/// Built once by the flow, so a form reports under the flow it draws. No property carries a value the payer typed.
@MainActor
final class PayInFormReports {
    private let session: TelemetrySessionContext?

    /// - Parameter session: the session the flow runs on, which every report carries; `nil` for a flow built on a
    ///   bare transport, whose reports belong to whichever session is installed.
    init(session: TelemetrySessionContext?) {
        self.session = session
    }

    /// Reports that the form appeared.
    ///
    /// - Parameter step: the operation the form was drawn for.
    func presented(step: String) {
        record(TelemetryEventName.formPresented, [TelemetryProperty.step.rawValue: step])
    }

    /// Reports that the payer submitted the form, before anything is sent.
    ///
    /// - Parameter step: the operation the form submits.
    func submitted(step: String) {
        record(TelemetryEventName.formSubmitted, [TelemetryProperty.step.rawValue: step])
    }

    /// Reports each refused field the payer types, one event per field, whether the service refused it or the SDK
    /// did before sending. A refused amount or fee is not a field here; the operation's own event reports it.
    ///
    /// - Parameter fields: the fields the refusal named.
    func refused(_ fields: Set<PayabliPayInField>) {
        for field in fields {
            record(TelemetryEventName.formValidationError, [
                TelemetryProperty.field.rawValue: field.telemetryName,
                TelemetryProperty.reason.rawValue: "notAccepted"
            ])
        }
    }

    private func record(_ event: String, _ properties: [String: String]) {
        let now = Date()
        if let session {
            TelemetryRecorders.recordFor(session, event, properties: properties, occurredAt: now)
        } else {
            TelemetryRecorders.record(event, properties: properties, occurredAt: now)
        }
    }
}
