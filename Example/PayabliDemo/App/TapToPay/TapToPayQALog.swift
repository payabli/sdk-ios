import Foundation
import PayabliSDKTapToPay

/// The Tap to Pay screen's log, newest line first and at most ``limit`` lines long.
struct TapToPayQALog: Equatable {
    struct Entry: Identifiable, Equatable {
        let id = UUID()
        let label: String
    }

    static let limit = 100

    private(set) var entries: [Entry] = []

    /// Puts `line` first and drops the oldest line past ``limit``.
    mutating func add(_ line: String) {
        entries.insert(Entry(label: line), at: 0)
        if entries.count > Self.limit {
            entries.removeLast(entries.count - Self.limit)
        }
    }

    mutating func clear() {
        entries.removeAll()
    }

    /// The name of `state`'s case in ``PayabliTTPSessionState``, without its payload.
    static func caseName(of state: PayabliTTPSessionState) -> String {
        switch state {
        case .idle: "idle"
        case .attestingDevice: "attestingDevice"
        case .fetchingConfig: "fetchingConfig"
        case .initializingReader: "initializingReader"
        case .ready: "ready"
        case .sessionExpired: "sessionExpired"
        case .reinitializing: "reinitializing"
        case .pendingActivation: "pendingActivation"
        case .failed: "failed"
        case .pendingTerms: "pendingTerms"
        case .charging: "charging"
        }
    }
}
