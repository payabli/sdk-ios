import Foundation

/// Envelope for a single telemetry event.
///
/// Schema-versioned for forward compatibility. **Contains no PII**.
package struct TelemetryEvent: Encodable, Sendable {
    package static let schemaVersion = 1

    package let schemaVersion: Int
    package let sdkVersion: String
    package let timestamp: Date
    package let sessionId: String
    package let deviceIdHash: String?
    package let entry: String
    package let environment: String
    package let event: String
    package let properties: [String: String]
    /// The payment the event belongs to, for an event the catalog lets carry one.
    package let idempotencyKeyHash: String?

    package init(
        sdkVersion: String,
        sessionId: String,
        deviceIdHash: String?,
        entry: String,
        environment: String,
        event: String,
        properties: [String: String],
        timestamp: Date = Date(),
        idempotencyKeyHash: String? = nil
    ) {
        self.schemaVersion = Self.schemaVersion
        self.sdkVersion = sdkVersion
        self.timestamp = timestamp
        self.sessionId = sessionId
        self.deviceIdHash = deviceIdHash
        self.entry = entry
        self.environment = environment
        self.event = event
        self.properties = properties
        self.idempotencyKeyHash = idempotencyKeyHash
    }

    /// The same event with the device's identifier set.
    ///
    /// - Parameter deviceIdHash: the identifier, or `nil` when the device cannot be identified.
    /// - Returns: the event carrying it.
    package func carrying(deviceIdHash: String?) -> TelemetryEvent {
        TelemetryEvent(
            sdkVersion: sdkVersion,
            sessionId: sessionId,
            deviceIdHash: deviceIdHash,
            entry: entry,
            environment: environment,
            event: event,
            properties: properties,
            timestamp: timestamp,
            idempotencyKeyHash: idempotencyKeyHash
        )
    }
}

/// An event, as the client records it or as it goes on the wire, that prints its name, its properties' keys and
/// whether it carries a correlator. A property's value may be an error's reason or a service's code, so it is left out,
/// and so is the correlator.
package protocol TelemetryEventRedacting: CustomStringConvertible, CustomReflectable {
    var event: String { get }
    var properties: [String: String] { get }
    var idempotencyKeyHash: String? { get }
}

package extension TelemetryEventRedacting {
    var description: String {
        let keys = properties.keys.sorted().joined(separator: ", ")
        let correlator = idempotencyKeyHash == nil ? "nil" : "<redacted>"
        return "\(Self.self)(event: \(event), properties: [\(keys)], idempotencyKeyHash: \(correlator))"
    }

    var customMirror: Mirror {
        Mirror(
            self,
            children: [
                "event": event,
                "propertyKeys": properties.keys.sorted(),
                "hasIdempotencyKeyHash": idempotencyKeyHash != nil
            ],
            displayStyle: .struct
        )
    }
}

extension TelemetryEvent: TelemetryEventRedacting {}

/// Catalog of event names emitted by the SDK.
package enum TelemetryEventName {
    // Card-not-present operations
    package static let payinCaptureCompleted = "payin.capture.completed"
    package static let payinAuthorizeCompleted = "payin.authorize.completed"
    package static let payinStoreMethodCompleted = "payin.storeMethod.completed"
    package static let payinVoidCompleted = "payin.void.completed"
    package static let payinReadCompleted = "payin.read.completed"

    // Form
    package static let formPresented = "form.presented"
    package static let formSubmitted = "form.submitted"
    package static let formValidationError = "form.validationError"

    // TTP lifecycle
    package static let ttpInitializeStarted = "ttp.initialize.started"
    package static let ttpInitializeSucceeded = "ttp.initialize.succeeded"
    package static let ttpInitializeFailed = "ttp.initialize.failed"
    package static let ttpAttestationStarted = "ttp.attestation.started"
    package static let ttpAttestationSucceeded = "ttp.attestation.succeeded"
    package static let ttpAttestationFailed = "ttp.attestation.failed"
    package static let ttpChargeStarted = "ttp.charge.started"
    package static let ttpChargeSucceeded = "ttp.charge.succeeded"
    package static let ttpChargeFailed = "ttp.charge.failed"
    package static let ttpNfcStarted = "ttp.nfc.started"
    package static let ttpNfcSucceeded = "ttp.nfc.succeeded"
    package static let ttpNfcFailed = "ttp.nfc.failed"
    package static let ttpCloseStarted = "ttp.close.started"
    package static let ttpCloseSucceeded = "ttp.close.succeeded"
    package static let ttpCloseFailed = "ttp.close.failed"
    package static let ttpReinitializeStarted = "ttp.reinitialize.started"
    package static let ttpReinitializeSucceeded = "ttp.reinitialize.succeeded"
    package static let ttpStateChanged = "ttp.session.stateChanged"
    package static let ttpDeviceChallengeCompleted = "ttp.device.challenge.completed"
    package static let ttpDeviceRegisterCompleted = "ttp.device.register.completed"
    package static let ttpDeviceAttestCompleted = "ttp.device.attest.completed"
    package static let ttpDeviceActivateCompleted = "ttp.device.activate.completed"
    package static let ttpDeviceConfigCompleted = "ttp.device.config.completed"

    // System
    package static let sdkInitialized = "sdk.initialized"
    package static let sdkInitializeFailed = "sdk.initialize.failed"
    /// Carries `dropped`: how many events the queue evicted since the last accepted batch, as text.
    package static let sdkTelemetryOverflow = "sdk.telemetryOverflow"
    package static let authTokenAcquired = "auth.tokenAcquired"
    package static let authTokenFailed = "auth.tokenFailed"
    package static let authTokenRefreshed = "auth.tokenRefreshed"
}

package extension TelemetryEventName {
    static let ttpInitializeCancelled = "ttp.initialize.cancelled"
    static let ttpInitializePending = "ttp.initialize.pending"
}
