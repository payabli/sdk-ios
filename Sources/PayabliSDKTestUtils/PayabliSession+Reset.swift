#if DEBUG
    @testable import PayabliSDKCore

    package extension PayabliSession {
        /// Drops the installed session and puts the state back, so one test cannot decide the outcome of the next.
        static func resetForTesting() {
            lock.withLock {
                installed?.machine.finish()
                installed = nil
                TelemetryRecorders.clear()
                sink.value = .uninitialized
            }
        }
    }
#endif
