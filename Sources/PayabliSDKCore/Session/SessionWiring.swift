import Foundation

#if DEBUG
    /// How a session is built, in a debug build, where the SDK's own tests can replace part of it. A member left nil
    /// takes the production choice, and `production` leaves all of them nil.
    struct SessionWiring {
        var urlSession: URLSession?
        var deviceIdentity: DeviceIdentity?
        var telemetryTransport: (any TelemetryTransport)?
        var makeSession: PayabliSession.SessionBuilder?

        static let production = SessionWiring()
    }
#else
    /// How a session is built, in a release build: nothing is replaced. No member is stored and `production` is the
    /// only instance, so this copy cannot hold anything but the production choice.
    struct SessionWiring {
        var urlSession: URLSession? {
            nil
        }

        var deviceIdentity: DeviceIdentity? {
            nil
        }

        var telemetryTransport: (any TelemetryTransport)? {
            nil
        }

        var makeSession: PayabliSession.SessionBuilder? {
            nil
        }

        static let production = SessionWiring()

        private init() {}
    }
#endif
