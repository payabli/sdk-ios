import Combine
import Foundation
import PayabliSDKTapToPay

/// The Tap to Pay screen's log, newest line first and at most ``limit`` lines long.
struct TapToPayQALog {
    struct Entry: Identifiable {
        let id = UUID()
        let label: String
    }

    static let limit = 100

    private(set) var entries: [Entry] = []

    /// The case name of the last session state recorded, so a state that changes only
    /// its payload, such as the reader's progress, adds no line.
    private var lastStateName: String?

    /// Puts `line` first and drops the oldest line past ``limit``.
    mutating func add(_ line: String) {
        entries.insert(Entry(label: line), at: 0)
        if entries.count > Self.limit {
            entries.removeLast(entries.count - Self.limit)
        }
    }

    /// Takes `state` as the one the session is already in, adding no line for it.
    mutating func start(at state: PayabliTTPSessionState) {
        lastStateName = TapToPaySessionStatus.caseName(of: state)
    }

    /// Adds `state`'s case name, unless it is the same case as the last state recorded.
    mutating func record(_ state: PayabliTTPSessionState) {
        let name = TapToPaySessionStatus.caseName(of: state)
        guard name != lastStateName else { return }
        lastStateName = name
        add(name)
    }

    /// Empties the log. The last state recorded is kept, so clearing during a state
    /// does not bring that state back on its next progress update.
    mutating func clear() {
        entries.removeAll()
    }
}

/// The screen's ``TapToPayQALog``, fed by the SDK's session states.
///
/// The first state `states` delivers is the one the session is already in, as a
/// `@Published` property delivers it, and adds no line; each later one is recorded.
/// Every value is taken as it is published, so two states published before the
/// screen next renders each get their line.
@MainActor
final class TapToPayQALogRecorder: ObservableObject {
    @Published private(set) var log = TapToPayQALog()

    private var subscription: AnyCancellable?
    private var hasCurrentState = false

    init(states: some Publisher<PayabliTTPSessionState, Never>) {
        // This object holds the subscription, so it holds the object weakly.
        subscription = states.sink { [weak self] state in
            self?.receive(state)
        }
    }

    var entries: [TapToPayQALog.Entry] {
        log.entries
    }

    func add(_ line: String) {
        log.add(line)
    }

    func clear() {
        log.clear()
    }

    private func receive(_ state: PayabliTTPSessionState) {
        if hasCurrentState {
            log.record(state)
        } else {
            hasCurrentState = true
            log.start(at: state)
        }
    }
}
