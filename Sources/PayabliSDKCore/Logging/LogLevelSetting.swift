/// The cutoff every `PayabliLogger` reads: the host's explicit level once it has set one, else the automatic one.
///
/// The two are kept apart, so an explicit ``LogLevel/none`` stays silence and is never read as "not set".
final class LogLevelSetting: Sendable {
    /// The setting `PayabliSession.setLogLevel(_:)` writes and every shipping logger reads.
    ///
    /// The SDK derives no level from the host's build, so the automatic level is ``LogLevel/none``.
    static let shared = LogLevelSetting(automatic: LogLevel.none)

    private enum Explicit: Sendable {
        case unset
        case set(LogLevel)
    }

    private let automatic: LogLevel
    private let explicit = Locked(Explicit.unset)

    /// - Parameter automatic: the level in force while the host has set none.
    init(automatic: LogLevel) {
        self.automatic = automatic
    }

    var effective: LogLevel {
        let current = explicit.withLock { $0 }
        switch current {
        case .unset:
            return automatic
        case let .set(level):
            return level
        }
    }

    /// Records the host's level, which wins over the automatic one from then on.
    ///
    /// - Parameter level: the level the host chose; ``LogLevel/none`` writes nothing.
    func setExplicit(_ level: LogLevel) {
        explicit.withLock { $0 = .set(level) }
    }

    /// Forgets the host's level, so the automatic one is in force again.
    func clearExplicit() {
        explicit.withLock { $0 = .unset }
    }
}

extension LogLevel {
    var isRecordLevel: Bool {
        self != LogLevel.none
    }
}
