import Foundation
import PayabliSDKCore
import SwiftUI

@MainActor
final class PayabliPayInViewModel: ObservableObject {
    /// The method on screen. Written only through `show(_:)`.
    @Published private(set) var methodOnScreen: PayabliPayInMethodType

    /// The method the payer chose. While a submission is pending a switch is refused before anything is
    /// published: a disabled selector takes effect on the next draw, and a tap can land before then.
    var selectedMethod: PayabliPayInMethodType {
        get { methodOnScreen }
        set {
            guard !isSubmitting || newValue == methodOnScreen else {
                // The selector drew the tap already, so it has to read the method back.
                objectWillChange.send()
                return
            }
            show(newValue)
        }
    }

    /// Puts `method` on screen and drops what the previous method had marked, and what it had typed while the form
    /// holds the flow.
    ///
    /// - Parameter method: the method to draw.
    private func show(_ method: PayabliPayInMethodType) {
        let previous = methodOnScreen
        methodOnScreen = method
        if method != previous, seat.holdsFlow {
            dropValuesLeftBehind(by: previous)
        }
        dropMarksOffScreen()
    }

    @Published var cardholderNameStorage = "" {
        didSet { acceptEdit(of: .cardholderName) }
    }

    @Published var cardNumberStorage = "" {
        didSet { acceptEdit(of: .cardNumber) }
    }

    @Published var cardExpiration = ""

    @Published var cardExpirationMonth: Int?

    @Published var cardExpirationYear: Int?

    @Published var cardCvvStorage = "" {
        didSet { acceptEdit(of: .cardSecurityCode) }
    }

    @Published var cardZipStorage = "" {
        didSet { acceptEdit(of: .cardPostalCode) }
    }

    @Published var achHolderStorage = "" {
        didSet { acceptEdit(of: .accountHolder) }
    }

    @Published var achRoutingStorage = "" {
        didSet { acceptEdit(of: .routingNumber) }
    }

    @Published var achAccountStorage = "" {
        didSet { acceptEdit(of: .accountNumber) }
    }

    /// A pick clears its mark even when the value is unchanged: the menu reports every tap, the standing
    /// option's included.
    @Published var accountType: PayabliPayInAccountType = .checking {
        didSet { acceptEdit(of: .accountType) }
    }

    @Published var accountHolderType: PayabliPayInAccountHolderType = .personal {
        didSet { acceptEdit(of: .accountHolderType) }
    }

    @Published var firstName = "" {
        didSet { acceptEdit(of: .firstName) }
    }

    @Published var lastName = "" {
        didSet { acceptEdit(of: .lastName) }
    }

    @Published var customerNumber = "" {
        didSet { acceptEdit(of: .customerNumber) }
    }

    @Published var billingEmail = "" {
        didSet { acceptEdit(of: .billingEmail) }
    }

    @Published var billingZipStorage = "" {
        didSet { acceptEdit(of: .billingPostalCode) }
    }

    @Published private(set) var isSubmitting = false
    @Published private(set) var submittingOperation: PayabliPayInOperation.Kind?
    @Published private(set) var failureMessage: String?
    /// By the operation it sent, which the form may no longer hold.
    private var keptFailure: (category: PayabliErrorCategory, operation: PayabliPayInOperation.Kind)?
    /// The fields the last refusal named, until the payer edits one or its box leaves the screen.
    @Published var rejectedFields: Set<PayabliPayInField> = []
    /// While the form is skipped because another draws its flow: it draws nothing, takes no input and submits nothing.
    @Published private(set) var isInert = false
    /// While another form has the flow and the update that may free it is not applied yet: the form tells the host nothing.
    @Published private(set) var isUndecided = false
    /// Whether the expiry wheel is up. It closes when the form is skipped, which draws nothing.
    @Published var isExpirationPickerPresented = false
    /// Whether the form's sheet started closing since the form last appeared.
    @Published private(set) var isClosed = false
    private lazy var seat = makeSeat()
    /// The flow whose lease the seat is at, which `update` hands over before it swaps `component`.
    private lazy var seatFlow = component
    private var methodToldToHost: PayabliPayInMethodType

    private(set) var component: PayabliPayIn
    private(set) var operation: PayabliPayInOperation
    var configuration: PayabliPayInFormConfiguration
    var labels: PayabliPayInFormLabels
    private var lifecycleSignature: String

    init(
        component: PayabliPayIn,
        operation: PayabliPayInOperation,
        configuration: PayabliPayInFormConfiguration = PayabliPayInFormConfiguration(),
        labels: PayabliPayInFormLabels = PayabliPayInFormLabels()
    ) {
        self.component = component
        self.operation = operation
        self.configuration = configuration
        self.labels = labels
        lifecycleSignature = Self.lifecycleSignature(
            component: component,
            operation: operation,
            configuration: configuration,
            labels: labels
        )
        let availableMethods = Self.availableMethods(
            operation: operation,
            configuredMethods: configuration.allowedMethods
        )
        let opening = availableMethods.contains(configuration.defaultMethod)
            ? configuration.defaultMethod
            : availableMethods[0]
        methodOnScreen = opening
        methodToldToHost = opening
    }

    func update(
        component: PayabliPayIn,
        operation: PayabliPayInOperation,
        configuration: PayabliPayInFormConfiguration,
        labels: PayabliPayInFormLabels
    ) {
        let nextSignature = Self.lifecycleSignature(
            component: component,
            operation: operation,
            configuration: configuration,
            labels: labels
        )
        let previousStep = self.operation.kind.step
        // The operation is what a submission sends, so it is taken even when nothing drawn changes.
        self.operation = operation
        if component !== self.component {
            moveLease(to: component)
        } else if operation.kind.step != previousStep, holdsLease {
            component.formReports.presented(step: operation.kind.step)
        }
        guard nextSignature != lifecycleSignature else { return }

        objectWillChange.send()
        let replacesFlow = component !== self.component
        // Before the swap: a combining-mark separator cannot be stripped back to digits.
        let expiry = submittedExpiration
        // By scalar, as the expiry is read: two spellings of one separator compare equal as strings.
        let separatorChanges = !configuration.formatting.expirationSeparator.unicodeScalars
            .elementsEqual(self.configuration.formatting.expirationSeparator.unicodeScalars)
        self.component = component
        self.configuration = configuration
        self.labels = labels
        if separatorChanges, !cardExpiration.isEmpty {
            cardExpiration = formatExpiration(expiry)
        }
        lifecycleSignature = nextSignature
        if replacesFlow {
            clearMarks()
            keptFailure = nil
            dropEveryValue()
        }
        showKeptFailure()

        keepTheMethodOnScreenOffered()
        dropValuesWithoutAField()
        dropMarksOffScreen()
    }

    var cardholderName: String {
        get { cardholderNameStorage }
        set { cardholderNameStorage = limitCardholderName(newValue) }
    }

    var cardNumber: String {
        get { cardNumberStorage }
        set { cardNumberStorage = formatCardNumber(newValue) }
    }

    var cardCvv: String {
        get { cardCvvStorage }
        set { cardCvvStorage = limitCardCvv(newValue) }
    }

    var cardZip: String {
        get { cardZipStorage }
        set { cardZipStorage = limitPostalCode(newValue) }
    }

    var accountHolder: String {
        get { achHolderStorage }
        set { achHolderStorage = limitAccountHolderName(newValue) }
    }

    var routingNumber: String {
        get { achRoutingStorage }
        set { achRoutingStorage = limitRoutingNumber(newValue) }
    }

    var accountNumber: String {
        get { achAccountStorage }
        set { achAccountStorage = limitAccountNumber(newValue) }
    }

    var billingZip: String {
        get { billingZipStorage }
        set { billingZipStorage = limitPostalCode(newValue) }
    }

    var activeFields: [PayabliPayInField] {
        fields(for: effectiveSelectedMethod)
    }

    var detectedCardBrand: PayabliPayInCardBrand {
        PayabliPayInCardBrand.detect(cardNumber: cardNumber)
    }

    var availableMethods: [PayabliPayInMethodType] {
        Self.availableMethods(
            operation: operation,
            configuredMethods: configuration.allowedMethods
        )
    }

    var effectiveSelectedMethod: PayabliPayInMethodType {
        availableMethods.contains(selectedMethod) ? selectedMethod : availableMethods[0]
    }

    /// Moves off a method the configuration no longer offers, to its default where it offers that.
    ///
    /// Taken while a submission is pending too: the refusal is for the payer's switch, and the
    /// configuration is the host's.
    private func keepTheMethodOnScreenOffered() {
        let methods = availableMethods
        if !methods.contains(methodOnScreen) {
            show(methods.contains(configuration.defaultMethod) ? configuration.defaultMethod : methods[0])
        }
    }

    func normalizeSelectedMethodForAvailableMethods() {
        guard !availableMethods.contains(methodOnScreen) else { return }
        show(availableMethods[0])
    }

    var cardNumberValidationMessage: String? {
        let digits = cardNumber.payabliCaptureDigitsOnly
        guard validation.requiresLuhnCheck,
              digits.count >= PayabliPayInInputLimits.minimumCardNumberDigits,
              !Self.passesLuhn(digits)
        else {
            return nil
        }

        return "Invalid Card Number"
    }

    var expirationDisplayText: String {
        switch (selectedExpirationMonth, selectedExpirationYear) {
        case let (.some(month), .some(year)):
            return String(format: "%02d/%02d", month, year % 100)
        case let (.some(month), .none):
            return String(format: "%02d/YY", month)
        case let (.none, .some(year)):
            return String(format: "MM/%02d", year % 100)
        case (.none, .none):
            return "MM/YY"
        }
    }

    var hasSelectedExpiration: Bool {
        selectedExpirationMonth != nil || selectedExpirationYear != nil
    }

    var hasMarkedFieldOnScreen: Bool {
        !rejectedFields.isDisjoint(with: activeFields)
    }

    var canSubmit: Bool {
        guard !hasMarkedFieldOnScreen else { return false }
        switch effectiveSelectedMethod {
        case .card:
            return fieldHasRequiredValue(.cardholderName)
                && fieldHasRequiredValue(.cardNumber)
                && cardNumberValidationMessage == nil
                && submittedExpiration.payabliCaptureDigitsOnly.count >= 4
                && fieldHasRequiredValue(.cardSecurityCode)
                && fieldHasRequiredValue(.cardPostalCode)
                && requiredFieldsAreSatisfied
        case .bankAccount:
            return fieldHasRequiredValue(.accountHolder)
                && fieldHasRequiredValue(.routingNumber)
                && fieldHasRequiredValue(.accountNumber)
                && requiredFieldsAreSatisfied
        }
    }

    func submit() async throws -> PayabliPayInResult {
        failureMessage = nil
        keptFailure = nil
        clearMarks()
        guard !isSubmitting else {
            let error = PayabliPayInError.AlreadySubmitting()
            component.reportFormRefusal(error, method: effectiveSelectedMethod, operation: operation.kind)
            keepFailure(for: error, operation: operation.kind)
            throw error
        }
        component.formReports.submitted(step: operation.kind.step)
        isSubmitting = true
        // The operation and method sent, which a configuration given while it runs does not change.
        let operation = self.operation
        let method = effectiveSelectedMethod
        submittingOperation = operation.kind
        defer {
            isSubmitting = false
            submittingOperation = nil
        }
        let submittedFlow = component

        // A missing field never becomes a submission, so nothing the payer typed is cleared.
        do {
            try validateRequiredFields()
        } catch {
            component.formReports.refused(PayabliPayInRejectedFields.fields(in: error))
            component.reportFormRefusal(error, method: method, operation: operation.kind)
            keepFailure(for: error, operation: operation.kind)
            throw error
        }

        let sendMark = PayabliSendMark()
        do {
            let result = try await PayabliSendMark.$current.withValue(sendMark) { try await submitToFlow(operation, method: method) }
            // What the payer entered for a flow the form was handed since belongs to that flow's payment.
            if component === submittedFlow {
                clearTypedValues()
            }
            return result
        } catch {
            // The card and bank fields go only once the service may have acted on them, whatever the error. A 401
            // that is not resent left nothing the service acted on, so the payer's entry stays. What the payer entered
            // for a flow the form was handed since was never sent.
            if sendMark.mayHaveLeft, component === submittedFlow {
                clearSensitiveFieldsAfterFailure()
            }
            // After the clear, because its edits take a mark off.
            // Reported to the flow that was sent, even when the form has been handed another since.
            submittedFlow.formReports.refused(PayabliPayInRejectedFields.fields(in: error))
            if component === submittedFlow {
                rejectedFields = PayabliPayInRejectedFields.fields(in: error).intersection(fields(for: method))
                keepFailure(for: error, operation: operation.kind)
            }
            throw error
        }
    }

    /// Keeps the failure the form shows a message for, or none when a mark on screen answers it.
    ///
    /// - Parameter error: the submission's failure.
    /// - Parameter operation: the operation the submission sent.
    private func keepFailure(for error: any Error, operation: PayabliPayInOperation.Kind) {
        // A mark can't say the payment may have gone through, so an unknown outcome draws its message beside it.
        let marksAnswerIt = hasMarkedFieldOnScreen && !(error is PayabliPayInError.Unsettled)
        keptFailure = marksAnswerIt
            ? nil
            : (PayabliPayInFailureMessage.messageCategory(for: error), operation)
        showKeptFailure()
    }

    /// Shows the kept failure's message in the form's current wording, or none while the opt-out is on
    /// or the form saves a method where the failure paid, or the reverse.
    private func showKeptFailure() {
        var shown: String?
        if let failure = keptFailure,
           (failure.operation == .storePaymentMethod) == (operation.kind == .storePaymentMethod),
           configuration.showsFailureMessage
        {
            shown = PayabliPayInFailureMessage.text(for: failure.category, operation: failure.operation, labels: labels)
        }
        // A published property republishes on every set, and a host re-renders on each publish.
        if failureMessage != shown {
            failureMessage = shown
        }
    }

    /// Hands the form's submission to the flow, which reports it. A refusal before the flow has it is reported here.
    ///
    /// The submission runs inside `withFormBuffers`, so the buffers it built are closed once it ends,
    /// whatever it ends in.
    ///
    /// - Parameter operation: the operation the submission sends.
    /// - Parameter method: the method the submission sends.
    /// - Returns: what the flow returned.
    private func submitToFlow(
        _ operation: PayabliPayInOperation,
        method: PayabliPayInMethodType
    ) async throws -> PayabliPayInResult {
        try await withFormBuffers { buffers in
            let request: PayabliPayInRequest?
            do {
                request = try configuredRequest(for: operation, method: method, with: buffers)
            } catch {
                component.reportFormRefusal(error, method: method, operation: operation.kind)
                throw error
            }
            if let request {
                return try await component.submitConfigured(request, for: operation, origin: .form)
            }
            return try await component.submitConfigured(
                PayabliPayInStoreRequest(instrument: methodInput(method, with: buffers), options: mergedStoreOptions()),
                for: operation,
                origin: .form
            )
        }
    }

    /// The payment the form submits, or nil when the operation stores a method instead.
    ///
    /// - Parameter operation: the operation whose configuration the request is built from.
    /// - Parameter method: the method whose fields the request carries.
    /// - Parameter buffers: the registry the submission's sensitive buffers are built through.
    /// - Returns: the request built from the configuration and the fields.
    private func configuredRequest(
        for operation: PayabliPayInOperation,
        method: PayabliPayInMethodType,
        with buffers: FormBufferRegistry
    ) throws -> PayabliPayInRequest? {
        guard let requestConfiguration = operation.requestConfiguration else { return nil }
        return requestConfiguration.request(
            paymentMethod: paymentMethod(method, with: buffers),
            customerData: mergedCustomerData()
        )
    }

    func formatCardNumber(_ value: String) -> String {
        let digits = String(value.payabliCaptureDigitsOnly.prefix(PayabliPayInInputLimits.maximumCardNumberDigits))
        guard configuration.formatting.insertsCardNumberSpaces else { return digits }

        var groups: [String] = []
        var current = digits.startIndex
        while current < digits.endIndex {
            let next = digits.index(current, offsetBy: 4, limitedBy: digits.endIndex) ?? digits.endIndex
            groups.append(String(digits[current ..< next]))
            current = next
        }
        return groups.joined(separator: " ")
    }

    func limitCardholderName(_ value: String) -> String {
        String(value.prefix(PayabliPayInInputLimits.maximumCardholderNameCharacters))
    }

    func limitCardCvv(_ value: String) -> String {
        String(value.payabliCaptureDigitsOnly.prefix(PayabliPayInInputLimits.maximumCardCvvDigits))
    }

    func limitPostalCode(_ value: String) -> String {
        String(value.prefix(PayabliPayInInputLimits.maximumPostalCodeCharacters))
    }

    func limitAccountHolderName(_ value: String) -> String {
        String(value.prefix(PayabliPayInInputLimits.maximumAccountHolderNameCharacters))
    }

    func limitRoutingNumber(_ value: String) -> String {
        String(value.payabliCaptureDigitsOnly.prefix(PayabliPayInInputLimits.routingNumberDigits))
    }

    func limitAccountNumber(_ value: String) -> String {
        String(value.payabliCaptureDigitsOnly.prefix(PayabliPayInInputLimits.maximumAccountNumberDigits))
    }

    func formatExpiration(_ value: String) -> String {
        let digits = String(value.payabliCaptureDigitsOnly.prefix(4))
        guard digits.count > 2 else { return digits }
        let month = digits.prefix(2)
        let year = digits.dropFirst(2)
        return "\(month)\(configuration.formatting.expirationSeparator)\(year)"
    }

    func selectExpirationMonth(_ month: Int) {
        cardExpirationMonth = min(max(month, 1), 12)
        synchronizeExpirationText()
        // The wheel is the payer's pick, so an assignment here answers a mark. The pre-fill
        // that opens the wheel assigns too, and answers nothing.
        acceptEdit(of: .cardExpiration)
    }

    func selectExpirationYear(_ year: Int) {
        cardExpirationYear = year
        synchronizeExpirationText()
        acceptEdit(of: .cardExpiration)
    }

    /// The years the expiry picker offers: the current year, held to 2000 to 2099, and the 20 after it, up to 2099.
    ///
    /// - Parameter now: the moment read as the current year.
    /// - Returns: the years, earliest first.
    func expirationYearChoices(now: Date = Date()) -> [Int] {
        let first = PayabliPayInCardData.currentExpiryMonth(at: now).year
        return Array(first ... min(first + 20, PayabliPayInCardData.expiryYears.upperBound))
    }

    func ensureExpirationSelection(defaultDate: Date = Date()) {
        let current = PayabliPayInCardData.currentExpiryMonth(at: defaultDate)
        if cardExpirationMonth == nil {
            cardExpirationMonth = selectedExpirationMonth ?? current.month
        }
        if cardExpirationYear == nil {
            cardExpirationYear = selectedExpirationYear ?? current.year
        }
        synchronizeExpirationText()
    }

    func paymentSummaryLabelText(for field: PayabliPayInField) -> String {
        PayabliPayInSummaryRows.labelText(
            for: field,
            labels: labels
        )
    }

    private var validation: PayabliPayInValidation {
        operation.requestConfiguration?.validation ?? operation.storeOptions?.validation ?? .default
    }

    private static func availableMethods(
        operation: PayabliPayInOperation,
        configuredMethods: [PayabliPayInMethodType]
    ) -> [PayabliPayInMethodType] {
        let methods = configuredMethods.filter { method in
            switch operation.kind {
            case .storePaymentMethod, .capture:
                return true
            case .authorize:
                return method.authorizationMethod != nil
            }
        }
        return methods.isEmpty ? [.card] : methods
    }

    private static func lifecycleSignature(
        component: PayabliPayIn,
        operation: PayabliPayInOperation,
        configuration: PayabliPayInFormConfiguration,
        labels: PayabliPayInFormLabels
    ) -> String {
        payabliFramedSignature([
            "component:\(ObjectIdentifier(component))",
            "operation:\(operation.payabliViewModelSignature)",
            "configuration:\(configuration.payabliViewModelSignature)",
            "labels:\(labels.payabliViewModelSignature)"
        ])
    }

    private var selectedExpirationMonth: Int? {
        if let cardExpirationMonth {
            return cardExpirationMonth
        }
        let digits = submittedExpiration.payabliCaptureDigitsOnly
        guard digits.count >= 2 else { return nil }
        let monthText = String(digits.prefix(2))
        guard let month = Int(monthText), (1 ... 12).contains(month) else { return nil }
        return month
    }

    private var selectedExpirationYear: Int? {
        if let cardExpirationYear {
            return cardExpirationYear
        }
        let digits = submittedExpiration.payabliCaptureDigitsOnly
        guard digits.count >= 4 else { return nil }
        let yearSuffix = String(digits.suffix(2))
        guard let year = Int(yearSuffix) else { return nil }
        return 2000 + year
    }

    private func synchronizeExpirationText() {
        guard let month = cardExpirationMonth, let year = cardExpirationYear else { return }
        cardExpiration = String(format: "%02d%@%02d", month, configuration.formatting.expirationSeparator, year % 100)
    }

    /// Clears every value the payer typed or picked: a success ends the payment they were entered for.
    private func clearTypedValues() {
        clearSensitiveFieldsAfterFailure()
        cardholderNameStorage = ""
        cardZipStorage = ""
        achHolderStorage = ""
        firstName = ""
        lastName = ""
        customerNumber = ""
        billingEmail = ""
        billingZipStorage = ""
        accountType = .checking
        accountHolderType = .personal
    }

    /// Clears the card and bank numbers and keeps the rest, which the payer retries the same payment with.
    private func clearSensitiveFieldsAfterFailure() {
        cardNumberStorage = ""
        cardExpiration = ""
        cardExpirationMonth = nil
        cardExpirationYear = nil
        cardCvvStorage = ""
        achRoutingStorage = ""
        achAccountStorage = ""
    }
}

extension PayabliPayInViewModel {
    private static func passesLuhn(_ digits: String) -> Bool {
        var sum = 0
        var shouldDouble = false
        for character in digits.reversed() {
            guard var value = Int(String(character)) else { return false }
            if shouldDouble {
                value *= 2
                if value > 9 {
                    value -= 9
                }
            }
            sum += value
            shouldDouble.toggle()
        }
        return sum % 10 == 0
    }
}

extension PayabliPayInViewModel {
    private var holdsLease: Bool {
        seat.holdsFlow
    }

    /// Takes the flow when the form appears and reports it presented, or puts the decision off while another draws it.
    func appeared() {
        isClosed = false
        seat.appear()
        showSeat()
    }

    /// The method to tell the host: the drawn one when it differs from the one the host was last told.
    ///
    /// - Returns: the method to report, or nil when the host already has it or the form is skipped or undecided.
    func methodToTell() -> PayabliPayInMethodType? {
        guard !isInert, !isUndecided, methodOnScreen != methodToldToHost else { return nil }
        methodToldToHost = methodOnScreen
        return methodOnScreen
    }

    /// Whether the form may send; one that may drops what the method on screen has no box for first.
    ///
    /// - Returns: whether the form may send.
    func readyToSubmit() -> Bool {
        let maySend = seat.maySubmit
        if maySend {
            dropValuesHiddenByMethod()
        }
        return maySend
    }

    /// Gives the flow back as the form's sheet starts closing, before the form leaves, and keeps what it draws until it
    /// does.
    func closing() {
        isClosed = true
        seat.leave()
    }

    /// Gives the flow back when the form leaves.
    func disappeared() {
        seat.leave()
        showSeat()
    }

    /// Gives the old flow back and, on screen, decides on the new one.
    ///
    /// - Parameter flow: the flow the form is handed.
    private func moveLease(to flow: PayabliPayIn) {
        seatFlow = flow
        seat.move(to: flow.formLease)
        showSeat()
    }

    /// The seat's state for the form to draw: inert while it is skipped, with its expiry wheel closed.
    private func showSeat() {
        let inert = seat.isSkipped
        if isInert != inert {
            isInert = inert
        }
        if isUndecided != seat.isUndecided {
            isUndecided = seat.isUndecided
        }
        if inert, isExpirationPickerPresented {
            isExpirationPickerPresented = false
        }
    }

    /// The form's place at its flow's lease, reporting the flow presented when the form takes it as it appears or is
    /// handed it.
    private func makeSeat() -> PayInFormSeat {
        let seat = PayInFormSeat(form: self, lease: component.formLease)
        seat.tookFlow = { [unowned self] in
            seatFlow.formReports.presented(step: operation.kind.step)
        }
        seat.decided = { [unowned self] in showSeat() }
        return seat
    }
}
