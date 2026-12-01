#if DEBUG
    import Foundation

    extension PayabliSession {
        /// A session not installed anywhere, writing its state to a sink of its own.
        ///
        /// - Parameter config: the configuration the session runs on.
        /// - Parameter urlSession: the URL session requests go through, or nil for the default.
        /// - Parameter deviceIdentity: stands in for this device's identity, or nil to read the platform's.
        /// - Parameter telemetryTransport: what the session reports through, or nil for the service.
        convenience init(
            config: PayabliConfig,
            urlSession: URLSession? = nil,
            deviceIdentity: DeviceIdentity? = nil,
            telemetryTransport: (any TelemetryTransport)? = nil
        ) {
            self.init(
                config: config,
                wiring: SessionWiring(
                    urlSession: urlSession,
                    deviceIdentity: deviceIdentity,
                    telemetryTransport: telemetryTransport
                ),
                sink: SdkStateSink(),
                predecessor: nil
            )
        }

        /// Installs a session as `initialize` does, without its reports.
        ///
        /// - Parameter config: the configuration to install.
        /// - Parameter urlSession: the URL session a new session's requests go through, or nil for the default.
        /// - Parameter telemetryTransport: what a new session reports through, or nil for the reset's choice.
        /// - Returns: the process's installed session.
        @discardableResult
        static func install(
            config: PayabliConfig,
            urlSession: URLSession? = nil,
            telemetryTransport: (any TelemetryTransport)? = nil
        ) throws -> PayabliSession {
            try install(
                config: config,
                wiring: SessionWiring(urlSession: urlSession, telemetryTransport: telemetryTransport)
            )
        }

        /// Initializes as ``initialize(config:)`` does, building any new session with `makeSession`, so a test can make
        /// the build fail.
        ///
        /// - Parameter config: the configuration to install.
        /// - Parameter makeSession: builds a session when none is installed for this configuration.
        /// - Returns: the process's installed session.
        static func initialize(config: PayabliConfig, makeSession: @escaping SessionBuilder) async throws -> PayabliSession {
            try await initialize(config: config, wiring: SessionWiring(makeSession: makeSession))
        }
    }
#endif
