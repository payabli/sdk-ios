import PayabliSDKCore

// The vocabularies Tap to Pay logs. Each is a closed set the SDK declares, so every value may be written.

extension DeviceRoute: PayabliLoggable {}

extension PayabliTTPSessionState: PayabliLoggable {
    package var logDescription: String {
        diagnosticName
    }
}
