import Foundation

/// Non-secret demo settings, in one place.
///
/// `Secrets` is gitignored and holds credentials, so ordinary settings cannot
/// live there. Anything here is safe to commit and safe to show on the
/// Configuration screen.
enum DemoConfiguration {
    /// Which Payabli backend every SDK facade in this app talks to. A scheme picks it, the plain scheme
    /// runs what was last chosen, and an argument naming no offered environment is refused at launch.
    static let environment: DemoEnvironment = resolvedEnvironment()

    /// The paypoint for whichever environment is running, from
    /// `Secrets.entryPoints`.
    ///
    /// Derived rather than declared alongside the environment, so choosing a
    /// scheme cannot leave one paypoint's identifier pointed at another
    /// environment's host — a pairing that fails as `401 "The signature key was
    /// not found"` and reads like a bad credential.
    static var entryPoint: String {
        EntryPointLookup.entryPoint(from: Secrets.entryPoints, for: environment) ?? ""
    }

    /// Set when the running environment has no paypoint configured, so the
    /// Config screen can say which one is missing instead of showing a blank.
    static var entryPointProblem: String? {
        EntryPointLookup.problem(from: Secrets.entryPoints, for: environment)
    }

    static let environmentSource: String = {
        if launchArgumentName() != nil {
            return "launch argument"
        }
        if rememberedEnvironment() != nil {
            return "remembered from a launch argument"
        }
        return "default"
    }()

    private static let environmentDefaultsKey = "PayabliEnvironment"

    private static func resolvedEnvironment() -> DemoEnvironment {
        if let name = launchArgumentName() {
            guard let environment = DemoEnvironment.named(name, in: OfferedEnvironments.demo) else {
                let offered = DemoEnvironment.labels(of: OfferedEnvironments.demo)
                fatalError("-PayabliEnvironment \(name) names no environment this build offers: \(offered)")
            }
            UserDefaults.standard.set(environment.label, forKey: environmentDefaultsKey)
            return environment
        }
        return rememberedEnvironment() ?? .fallback
    }

    /// The value the `-PayabliEnvironment` argument carries, or nil when the
    /// process was launched without one.
    private static func launchArgumentName() -> String? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "-PayabliEnvironment"),
              index + 1 < arguments.count else { return nil }
        return arguments[index + 1]
    }

    private static func rememberedEnvironment() -> DemoEnvironment? {
        UserDefaults.standard.string(forKey: environmentDefaultsKey)
            .flatMap { DemoEnvironment.named($0, in: OfferedEnvironments.demo) }
    }

    /// Resolves the bundled `LocalTokenServer` base URL at runtime.
    ///
    /// `127.0.0.1` means the Mac in the Simulator and the phone on a device, so
    /// the host is resolved per run. First match wins:
    ///
    /// 1. `-PayabliTokenHost <host>`, or the same `UserDefaults` key. Takes a
    ///    bare host, a `host:port`, or a full URL.
    /// 2. Simulator: `127.0.0.1`.
    /// 3. Device: `Secrets.localNetworkHost`, the Mac's Bonjour name, which
    ///    survives a DHCP lease change. Where mDNS is blocked, use (1).
    ///
    /// Running against a device needs the server bound past loopback and the
    /// Local Network permission; see `LocalTokenServer/README.md`.
    enum TokenServer {
        static let defaultPort = 8787
        static let accessTokenPath = "/payabli/access-token"

        /// Mints a token on every call.
        ///
        /// `accessTokenPath` honours a static token the server may have been started with, so a refresh
        /// there hands back the credential that was just refused and the SDK's recovery path is a no-op
        /// from the app's side. Point a `tokenProvider` here instead: a rejection then leads to a
        /// genuinely different token, which is the only way the app exercises recovery at all.
        static let exchangeTokenPath = "/payabli/exchange-token"

        /// Launch argument / `UserDefaults` key for the override.
        static let overrideKey = "PayabliTokenHost"

        enum Source {
            case override(String)
            case simulatorLoopback
            case deviceLocalNetwork
        }

        static var source: Source {
            if let raw = UserDefaults.standard.string(forKey: overrideKey),
               !raw.trimmingCharacters(in: .whitespaces).isEmpty
            {
                return .override(raw.trimmingCharacters(in: .whitespaces))
            }
            return TapToPayPreflight.runtimeEnvironment == .simulator
                ? .simulatorLoopback
                : .deviceLocalNetwork
        }

        /// Base URL, e.g. `http://127.0.0.1:8787`.
        static var baseURL: URL {
            switch source {
            case let .override(raw):
                return TokenHostOverride.baseURL(from: raw, defaultPort: defaultPort) ?? loopback
            case .simulatorLoopback:
                return url(host: "127.0.0.1", port: defaultPort)
            case .deviceLocalNetwork:
                return url(host: Secrets.localNetworkHost, port: defaultPort)
            }
        }

        static var accessTokenURL: URL {
            baseURL.appendingPathComponent(
                accessTokenPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            )
        }

        static var exchangeTokenURL: URL {
            baseURL.appendingPathComponent(
                exchangeTokenPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            )
        }

        static var healthURL: URL {
            baseURL.appendingPathComponent("health")
        }

        /// Issues an activation code for a pending device, as the paypoint's backend would.
        static var activationCodeURL: URL {
            baseURL.appendingPathComponent("payabli/activation-code")
        }

        /// Takes this device's activation ID, so a code requested without one is issued for this device.
        static var activationIdURL: URL {
            baseURL.appendingPathComponent("payabli/activation-id")
        }

        /// One line for the Configuration screen, so the resolved host is never
        /// a guess.
        static var explanation: String {
            switch source {
            case let .override(raw):
                guard TokenHostOverride.baseURL(from: raw, defaultPort: defaultPort) != nil else {
                    return "-\(overrideKey) \(raw) names no host, so the app uses \(loopback.absoluteString)"
                }
                return "overridden by -\(overrideKey)"
            case .simulatorLoopback:
                return "Simulator, loopback to this Mac"
            case .deviceLocalNetwork:
                return "device, Secrets.localNetworkHost over the local network"
            }
        }

        // MARK: - Helpers

        private static var loopback: URL {
            url(host: "127.0.0.1", port: defaultPort)
        }

        private static func url(host: String, port: Int) -> URL {
            var components = URLComponents()
            components.scheme = "http"
            components.host = host
            components.port = port
            guard let built = components.url else {
                // Only a malformed host fails here, and the demo then uses loopback.
                return URL(string: "http://127.0.0.1:\(defaultPort)")!
            }
            return built
        }
    }

    /// How the SDK reached this build, read from the build configuration via
    /// `Info.plist`. See `Config/*.xcconfig` and the `Payabli SDK linkage`
    /// build phase — the configuration is the source of truth, this is a readout.
    enum Linkage {
        static var current: String {
            let raw = Bundle.main.object(forInfoDictionaryKey: "PayabliSDKLinkage") as? String
            guard let raw, !raw.isEmpty, !raw.hasPrefix("$(") else { return "unknown" }
            return raw
        }

        static var explanation: String {
            switch current {
            case "source": return "built from Package.swift on every build"
            case "xcframework": return "linked from prebuilt XCFrameworks"
            default: return "no PAYABLI_SDK_LINKAGE in the build configuration"
            }
        }
    }
}
