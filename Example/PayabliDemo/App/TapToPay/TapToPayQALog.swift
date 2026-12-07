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
