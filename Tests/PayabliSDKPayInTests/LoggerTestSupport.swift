@testable import PayabliSDKCore

extension PayabliLogger {
    /// A logger whose cutoff lets every record through, so a test reads what each path writes whatever the
    /// host's level. Production has no such initializer: a shipping logger reads the host's level.
    ///
    /// - Parameter category: the diagnostics category records are written under.
    /// - Parameter sink: where the records go.
    init(category: Category, sink: any LogSink) {
        self.init(category: category, cutoff: { .debug }, sink: sink)
    }
}
