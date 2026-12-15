import PayabliSDKCore

// The vocabularies Tap to Pay logs. Each is a closed set the SDK declares, so every value may be written.

extension DeviceRoute: PayabliLoggable {
    package var logDescription: String {
        switch self {
        case .challenge: "challenge"
        case .register: "register"
        case .attest: "attest"
        case .activate: "activate"
        case .config: "config"
        }
    }
}

extension PayabliTTPSessionState: PayabliLoggable {
    package var logDescription: String {
        switch self {
        case .idle: "idle"
        case .attestingDevice: "attesting_device"
        case .fetchingConfig: "fetching_config"
        case .initializingReader: "initializing_reader"
        case .ready: "ready"
        case .charging: "charging"
        case .sessionExpired: "session_expired"
        case .reinitializing: "reinitializing"
        case .pendingActivation: "pending_activation"
        case .pendingTerms: "pending_terms"
        case .failed: "failed"
        }
    }
}
