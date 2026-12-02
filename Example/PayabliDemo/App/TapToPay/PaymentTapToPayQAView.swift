import SwiftUI

/// Tap to Pay QA screen: shows the inputs the reader needs, flags placeholders, and drives `initialize()`,
/// `charge(paymentDetails:customer:)` and `activateDevice(activationCode:)`. The values come from `Secrets.swift`,
/// read-only because the terminal is built once at launch.
struct PaymentTapToPayQAView: View {
    @ObservedObject var terminal: TapToPayTerminal

    @EnvironmentObject private var tokenProbes: TokenProbeResults
    @EnvironmentObject private var demoCustomer: DemoCustomerSetting
    @State private var amountText = "1.00"
    @AppStorage(ConfigurationQAView.activatesAutomaticallyKey) private var activatesAutomatically = true
    @State private var codeEntry = ActivationCodeEntry()
    @State private var enableMessage = ""
    @State private var termsMessage = ""
    @State private var activationMessage = ""
    @State private var activationPath = ""
    @State private var sheetMessage = ""
    @State private var activationPlan = PendingActivationPlan()
    @State private var chargeMessage = ""
    @State private var closeTransId = ""
    @State private var stateLog: [TapToPayQAStateEntry] = []
    @State private var isActivationPresented = false
    @State private var isActivationHelpPresented = false
    @State private var activationOutcome = TapToPayActivationOutcome.none
    @State private var isWorking = false
    @FocusState private var focusedField: Field?

    /// The two numeric-keypad fields. A decimal or number pad has no return key,
    /// so the screen has to offer the dismissal itself; without one the keyboard
    /// covers the tab bar and the state log, and nothing on screen gets it back.
    private enum Field: Hashable {
        case amount
        case activationCode
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    QAContextLine()
                    TerminalReadinessView()
                    stepsSection
                    TapToPayCloseSection(terminal: terminal, paymentTransId: $closeTransId, log: logEntry)
                    recoverySection
                    stateLogSection
                }
                .padding(16)
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("Tap to Pay")
            .toolbar { sessionBadge }
            // Not `ToolbarItemGroup(placement: .keyboard)`, which was declared
            // here and never appeared, leaving the number pad with no way out.
            .safeAreaInset(edge: .bottom) { keyboardDismissBar }
            .sheet(isPresented: $isActivationPresented, onDismiss: clearActivationSheet) { activationSheet }
            .onChange(of: terminal.status) { status in
                logState(status)
                actOnPendingActivation(.sessionChanged)
            }
            // A session that reached pending activation during another operation is acted on once that ends.
            .onChange(of: isWorking) { _ in actOnPendingActivation(.operationEnded) }
            .onChange(of: activatesAutomatically) { _ in actOnPendingActivation(.switchChanged) }
            .onAppear { actOnPendingActivation(.appeared) }
        }
    }

    // MARK: - The sequence

    /// The order the SDK enforces, made visible. Derived in one place, so no two
    /// steps can disagree about which is next.
    private var steps: TapToPayFlowSteps {
        TapToPaySteps.forCharging(
            tokenCheck: tokenProbes.check(.cardPresent),
            session: terminal.status,
            activation: activationOutcome
        )
    }

    private var stepsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Steps")
                .font(.headline)

            StepRow(index: 1, step: steps.token) {
                VStack(alignment: .leading, spacing: 6) {
                    Button { runTokenCheck() } label: {
                        Label("Check token endpoint", systemImage: "key.horizontal")
                    }
                    .buttonStyle(.bordered)
                    // `isWorking` covers this screen's own operations. The probe
                    // is shared, so a run started on another tab is this step's
                    // `.inProgress` and only the derived step knows it.
                    .disabled(isWorking || tokenProbes.isRunning(.cardPresent))
                    if !tokenProbes.display(for: .cardPresent).isEmpty {
                        Text(tokenProbes.display(for: .cardPresent))
                            .font(.caption)
                            .foregroundColor(.payabliOnSurfaceVariant)
                    }
                }
            }

            StepRow(index: 2, step: steps.enable) {
                VStack(alignment: .leading, spacing: 6) {
                    if steps.nextAction == .enableTerminal {
                        Button { runEnableTerminal() } label: { enableTerminalLabel }
                            .buttonStyle(.borderedProminent)
                            .disabled(isWorking)
                    }
                    if steps.nextAction == .presentTerms {
                        Button { runPresentTerms() } label: {
                            Label("Present terms", systemImage: "hand.tap")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(isWorking)
                        // Accepting does not move the session on its own. Presenting the sheet and
                        // running the setup again are two calls a host makes, and only the second
                        // reaches `.ready`, so both belong here: offering the first alone leaves
                        // this screen with nothing to press once the merchant has accepted.
                        Button { runEnableTerminal() } label: { enableTerminalLabel }
                            .buttonStyle(.bordered)
                            .disabled(isWorking)
                    }
                    stepOutcome(enableMessage)
                }
            }

            // Outside `StepRow`: that view only renders content while the step is current, failed or
            // in progress, so a ready session would hide a question that is never gated on a state.
            Button { runTermsCheck() } label: {
                Label("Ask about terms", systemImage: "doc.text.magnifyingglass")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .disabled(isWorking)
            stepOutcome(termsMessage)

            StepRow(index: 3, step: steps.activation) {
                VStack(alignment: .leading, spacing: 6) {
                    if steps.nextAction == .enterActivationCode {
                        Button {
                            isActivationPresented = true
                            actOnPendingActivation(.codeRequested)
                        } label: {
                            Label("Enter activation code", systemImage: "checkmark.shield")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(isWorking)
                    }
                    stepOutcome(activationMessage)
                }
            }
            // Outside `StepRow`, so the path stays named once the step is done.
            stepOutcome(activationPath)

            configurationProgressSection

            StepRow(index: 4, step: steps.charge) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("$")
                        TextField("Amount", text: $amountText)
                            .keyboardType(.decimalPad)
                            .focused($focusedField, equals: .amount)
                            .textFieldStyle(.roundedBorder)
                    }
                    if steps.nextAction == .charge {
                        Button { runCharge() } label: {
                            Label("Charge (tap card)", systemImage: "creditcard.and.123")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(isWorking)
                    }
                    stepOutcome(chargeMessage)
                }
            }
        }
    }

    private func recoveryDetail(_ recovery: TapToPayRecovery) -> String {
        switch recovery {
        case .sessionExpired:
            "The session expired. This runs the full setup, attesting again only if the attested identity is gone."
        case .sessionErrored:
            "The session errored. This runs the full setup, re-using the attested identity when it is still held and attesting again when it is not."
        }
    }

    /// Recovery is not part of the sequence, so it only appears when the session
    /// is in a state it can actually repair.
    private var enableTerminalLabel: some View {
        Label("Enable Terminal", systemImage: "wave.3.right")
            .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private var recoverySection: some View {
        if let recovery = steps.recovery {
            VStack(alignment: .leading, spacing: 8) {
                Text("Recovery")
                    .font(.headline)
                Text(recoveryDetail(recovery))
                    .font(.caption)
                    .foregroundColor(.payabliOnSurfaceVariant)
                Button {
                    runEnableTerminal()
                } label: {
                    Label("Run full setup", systemImage: "arrow.clockwise")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .disabled(isWorking)
            }
            .padding(12)
            .background(Color.payabliSurfaceContainer)
            .clipShape(RoundedRectangle(cornerRadius: 10))
        }
    }

    private var activationSheet: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    ActivationIdSection(activationId: terminal.activationId)

                    ActivationCodeBoxes(entry: $codeEntry, focusedField: $focusedField, focusValue: .activationCode)
                    stepOutcome(sheetMessage)

                    if codeEntry.digits.isEmpty, let activationId = terminal.activationId {
                        Button { runGetActivationCode(activationId) } label: {
                            Text("Get activation code").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(isWorking)
                    } else {
                        Button { runActivate() } label: {
                            Text("Activate").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(!codeEntry.isComplete || isWorking)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text("Provided by the Paypoint Device Management dashboard.")
                            .font(.caption)
                            .foregroundColor(.payabliOnSurfaceVariant)
                        Button("Where do I get a code?") { isActivationHelpPresented = true }
                            .font(.caption)
                    }
                }
                .padding(16)
            }
            .navigationTitle("Activate device")
            .navigationBarTitleDisplayMode(.inline)
            .onAppear { focusedField = .activationCode }
            .sheet(isPresented: $isActivationHelpPresented) { activationHelpSheet }
            // A sheet is its own hierarchy, so the bar on the screen behind it does
            // not reach the number pad this field raises.
            .safeAreaInset(edge: .bottom) { keyboardDismissBar }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { isActivationPresented = false }
                }
            }
        }
        .presentationDetents([.medium])
    }

    /// A step's own result, rendered in the step, so a failure states its reason
    /// where it happened rather than in a shared box elsewhere.
    @ViewBuilder
    private func stepOutcome(_ message: String) -> some View {
        if !message.isEmpty {
            Text(message)
                .font(.caption)
                .foregroundColor(message.hasPrefix("✗") ? .payabliError : .payabliOnSurfaceVariant)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
        }
    }

    /// Longer than a caption, so it gets its own sheet rather than crowding the
    /// form. The self-service route is a pointer rather than a recipe: the
    /// commands live with the server they belong to.
    ///
    /// Each paragraph is a single-line literal. A multi-line literal with `\`
    /// continuations keeps the indentation of every continued line as real
    /// spaces, which renders as gaps in the middle of sentences.
    private var activationHelpSheet: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    helpSection(
                        "From the dashboard",
                        [
                            "Payabli paypoint portal → **Device Management** → find this device → options → **Activate device**.",
                            "The code is issued server-side against this device id, and is never generated on the phone."
                        ]
                    )

                    Divider()

                    helpSection(
                        "Self-service, for local testing",
                        [
                            "The bundled token server can list devices and request a code for one.",
                            "See `LocalTokenServer/README.md`, section “Tap to Pay Device Activation”, for the endpoints and what they return."
                        ]
                    )

                    Divider()

                    helpSection(
                        "Additional constraints",
                        [
                            "Six digits, zero-padded. A leading zero matters, so keep it as text.",
                            "Valid for 30 minutes. Five wrong attempts discard it and a new one must be issued.",
                            "Requesting again inside the window returns the same code rather than a new one."
                        ]
                    )
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .navigationTitle("Getting a code")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { isActivationHelpPresented = false }
                }
            }
        }
    }

    private func helpSection(_ title: String, _ paragraphs: [LocalizedStringKey]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.headline)
            ForEach(Array(paragraphs.enumerated()), id: \.offset) { _, paragraph in
                Text(paragraph)
                    .font(.callout)
                    .foregroundColor(.payabliOnSurface)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    // MARK: - Output

    private var stateLogSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("State log")
                    .font(.headline)
                Spacer()
                Button("Clear", role: .destructive) { stateLog.removeAll() }
                    .font(.footnote)
                    .frame(minWidth: 44, minHeight: 44)
                    .disabled(stateLog.isEmpty)
            }

            if stateLog.isEmpty {
                Text("No state changes yet")
                    .font(.footnote)
                    .foregroundColor(.payabliOnSurfaceVariant)
            } else {
                ForEach(stateLog) { entry in
                    Text(entry.label)
                        .font(.caption.monospaced().bold())
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                        .background(Color.payabliSurfaceContainerHigh)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                }
            }
        }
    }

    /// Shown only while a field is being edited, so it takes no height from the
    /// form the rest of the time.
    @ViewBuilder
    private var keyboardDismissBar: some View {
        if focusedField != nil {
            HStack {
                Spacer()
                // A checkmark, matching the accessory the SDK's own fields carry,
                // and it needs no translation. The frame is on the button rather
                // than the row: padding around it leaves its own target smaller
                // than the 44 points a finger is measured against.
                Button {
                    focusedField = nil
                } label: {
                    Image(systemName: "checkmark")
                        .font(.body.weight(.semibold))
                }
                .accessibilityLabel("Done")
                .frame(minWidth: 44, minHeight: 44)
            }
            .padding(.horizontal, 16)
            .background(.bar)
        }
    }

    /// Shown only while the reader is reporting, which is what a host does with
    /// it: arming a device for the first time runs for minutes, and every later
    /// one is over in seconds.
    @ViewBuilder
    private var configurationProgressSection: some View {
        if let percent = terminal.configurationProgress {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Configuring the reader")
                        .font(.subheadline.bold())
                    Spacer()
                    Text("\(percent)%")
                        .font(.subheadline.monospacedDigit())
                        .foregroundColor(.payabliOnSurfaceVariant)
                }
                ProgressView(value: Double(percent), total: 100)
                    .accessibilityLabel("Reader configuration progress")
                    .accessibilityValue("\(percent) percent")
            }
            .padding(12)
            .background(Color.payabliSurfaceContainer)
            .clipShape(RoundedRectangle(cornerRadius: 8))
        }
    }

    private var sessionBadge: some ToolbarContent {
        ToolbarItem(placement: .navigationBarTrailing) {
            Text(terminal.status.label)
                .font(.caption.bold())
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(color(for: terminal.status.severity).opacity(0.2))
                .foregroundColor(color(for: terminal.status.severity))
                .clipShape(Capsule())
        }
    }

    // MARK: - Actions

    /// Clears what the previous session said about itself. Each message
    /// describes one attempt, so a failure that has since been repaired must not
    /// sit under a step that is ready to run again.
    private func clearOutcomesForNewSession() {
        enableMessage = ""
        termsMessage = ""
        chargeMessage = ""
        activationMessage = ""
        activationPath = ""
        activationOutcome = .none
    }

    /// Asks the platform whether this merchant has accepted.
    ///
    /// A failure shows the SDK's own words rather than a category of this screen's invention. The two
    /// worth telling apart already read differently: a reader that does not exist yet says so, and a
    /// platform that refused carries what it said.
    private func runTermsCheck() {
        isWorking = true
        Task { @MainActor in
            defer { isWorking = false }
            do {
                let accepted = try await terminal.termsAccepted()
                termsMessage = accepted ? "✓ Accepted" : "✗ Not accepted"
            } catch {
                termsMessage = "? Could not ask: \(ActionLine.message(for: error))"
            }
        }
    }

    /// Asks the SDK to present the terms, then asks again what the answer is now.
    ///
    /// **It does not say a sheet appeared, because nothing here can know that.** The call returns on a
    /// merchant who has already accepted without presenting anything, and that is the documented
    /// contract rather than a fault. So this reports what it observed — the call returned — and lets
    /// the answer beside it carry the meaning.
    private func runPresentTerms() {
        isWorking = true
        Task { @MainActor in
            defer { isWorking = false }
            do {
                try await terminal.presentTerms()
            } catch {
                termsMessage = TermsPresentation.failed(error).line
                return
            }
            // Asked in its own scope: presenting has already returned by here, so a failure to
            // ask afterwards must not be reported as the presentation having failed.
            let accepted: Result<Bool, Error>
            do {
                accepted = try await .success(terminal.termsAccepted())
            } catch {
                accepted = .failure(error)
            }
            termsMessage = TermsPresentation.returned(accepted: accepted).line
        }
    }

    private func runEnableTerminal() {
        clearOutcomesForNewSession()
        isWorking = true
        Task { @MainActor in
            defer { isWorking = false }
            do {
                try await terminal.initialize()
                enableMessage = "✓ Reader ready"
            } catch {
                enableMessage = ActionLine.failed(error)
                logEnableFailure(error)
            }
        }
    }

    private func runCharge() {
        chargeMessage = ""
        guard let amount = Decimal(string: amountText), amount > 0 else {
            chargeMessage = "✗ Enter an amount greater than zero"
            return
        }
        closeTransId = ""
        isWorking = true
        Task { @MainActor in
            defer { isWorking = false }
            do {
                let paymentTransId = try await terminal.charge(
                    amount: amount,
                    suppliesCustomer: demoCustomer.suppliesDemoCustomer
                )
                chargeMessage = "✓ Charged · txn \(paymentTransId)"
                closeTransId = paymentTransId
            } catch {
                chargeMessage = ActionLine.failed(error)
                logEntry(ActionLine.failureEvent(step: "charge", error: error))
                closeTransId = (error as? TapToPayFailure)?.paymentTransId ?? ""
            }
        }
    }

    /// Confirms the partner backend answers before `initialize()` depends on it.
    private func runTokenCheck() {
        isWorking = true
        Task { @MainActor in
            defer { isWorking = false }
            await tokenProbes.probeCardPresent()
        }
    }

    // MARK: - State log

    private func logState(_ status: TapToPaySessionStatus) {
        logEntry(status.label)
    }

    /// Records a failed enable, unless it left the session waiting for an activation code, which is the next step
    /// rather than a failure.
    private func logEnableFailure(_ error: Error) {
        if (error as? TapToPayFailure)?.isPendingActivation == true {
            return
        }
        logEntry(ActionLine.failureEvent(step: "enable", error: error))
    }

    private func logEntry(_ label: String) {
        stateLog.insert(TapToPayQAStateEntry(label: label), at: 0)
        if stateLog.count > 100 {
            stateLog.removeLast(stateLog.count - 100)
        }
    }

    // MARK: - Cosmetics

    private func color(for severity: TapToPayStatusSeverity) -> Color {
        switch severity {
        case .ready: return .payabliSuccess
        case .failed: return .payabliError
        case .waiting: return .payabliWarning
        case .working: return .payabliNeutral
        }
    }
}

private extension PaymentTapToPayQAView {
    /// Sends the code typed or fetched into the sheet. The sheet stays open, showing the refusal under the boxes,
    /// only while the session can take another code; otherwise it closes and the steps show the reason.
    func runActivate() {
        let code = codeEntry.digits
        codeEntry = ActivationCodeEntry()
        sheetMessage = ""
        isWorking = true
        Task { @MainActor in
            defer { isWorking = false }
            if let refusal = await activate(code: code) {
                sheetMessage = refusal
                if !PendingActivationPlan.asksForAnotherCode(after: activationOutcome, session: terminal.status) {
                    isActivationPresented = false
                }
                return
            }
            isActivationPresented = false
            activationPath = "Activated with a code entered in the sheet"
            await enableAfterActivation()
        }
    }

    /// Presents a code and records what the refusal means for the steps.
    ///
    /// - Parameter code: The six digits.
    /// - Returns: The refusal's line, or `nil` when the device was activated.
    func activate(code: String) async -> String? {
        activationOutcome = .none
        do {
            try await terminal.activate(code: code)
            return nil
        } catch {
            let failure = error as? TapToPayFailure ?? TapToPayFailure(error, session: terminal.status)
            logEntry(ActionLine.failureEvent(step: "activation", error: failure))
            // A device that has to be set up again needs a fresh cold
            // attestation, not another code. The reason goes to the step
            // that offers it.
            if failure.isDeviceSetupRequired {
                activationOutcome = .deviceSetupRequired
                enableMessage = "✗ \(failure.message)"
                activationMessage = "✗ This device must be set up again — re-enable the terminal, see step 2."
            } else if failure.isDeviceNotPending {
                // A refusal from the service leaves the session reading
                // `.pendingActivation`, so only the outcome sends the
                // sequence back to the enable step.
                activationOutcome = .setupAskedAgain
                enableMessage = "✗ \(failure.message)"
            } else {
                activationOutcome = .activationFailed
                activationMessage = "✗ \(failure.message)"
                // A refused session fails the enable step and blocks this one, so
                // the reason has to be on the row that shows it.
                if failure.isRefused {
                    enableMessage = "✗ \(failure.message)"
                }
            }
            return "✗ \(failure.message)"
        }
    }

    /// Runs initialize again, because activation leaves the session `.idle`, not `.ready`.
    /// A failure here belongs to the enable step, which reports it; activation succeeded.
    func enableAfterActivation() async {
        activationMessage = "✓ Activated — enabling the terminal"
        do {
            try await terminal.initialize()
            activationOutcome = .succeeded
            activationMessage = "✓ Activated and terminal enabled"
        } catch {
            // The reason belongs to the step that renders it. Step 2 shows
            // `enableMessage`, and the activation row is not `.failed` here,
            // so writing only to `activationMessage` would discard the error.
            activationOutcome = .enableFailed
            enableMessage = ActionLine.failed(error)
            logEnableFailure(error)
            activationMessage = "✓ Activated. Enabling the terminal failed — see step 2."
        }
    }

    /// The session's activation ID while it is pending activation, otherwise `nil`.
    var pendingActivationId: String? {
        terminal.status == .pendingActivation ? terminal.activationId : nil
    }

    /// Runs what ``PendingActivationPlan`` decides for the session's activation ID: with "Activate automatically"
    /// on, fetches the code and activates; off, reports the ID to the token server and opens the sheet.
    ///
    /// - Parameter trigger: Why the screen is asking.
    func actOnPendingActivation(_ trigger: PendingActivationPlan.Trigger) {
        guard !isWorking else { return }
        let pendingId = pendingActivationId
        switch activationPlan.step(
            pendingActivationId: pendingId,
            activatesAutomatically: activatesAutomatically,
            trigger: trigger
        ) {
        case let .activateAutomatically(activationId):
            runAutomaticActivation(activationId)
        case let .reportActivationId(activationId):
            runReportActivationId(activationId)
        case nil:
            if let pendingId, activationPath.isEmpty, activationPlan.hasHandled(pendingId) {
                activationPath = "Waiting for the activation code"
            }
        }
    }

    /// Fetches this device's code from the token server and activates with it, never retrying. The sheet opens
    /// when another code could help: none was issued, the one issued is not six digits, or it was refused. A
    /// refusal that sends the sequence back to the enable step leaves that step to say so.
    func runAutomaticActivation(_ activationId: String) {
        activationPath = "Getting the activation code from the token server"
        isWorking = true
        Task { @MainActor in
            defer { isWorking = false }
            let fetched = await Task { try await TokenServerActivation.issueCode(for: activationId) }.result
            // A switch or session that moved during the fetch is acted on by the trigger when this ends.
            guard PendingActivationPlan.isCurrent(
                .activateAutomatically(activationId: activationId),
                pendingActivationId: pendingActivationId,
                activatesAutomatically: activatesAutomatically
            ) else {
                activationPath = ""
                return
            }
            let code: String
            do {
                code = try fetched.get()
            } catch {
                askForCode("✗ The token server issued no code: \(error.localizedDescription)")
                return
            }
            guard ActivationCodeEntry.isCode(code) else {
                askForCode("✗ The token server's code is not six digits, so it was not sent")
                return
            }
            if let refusal = await activate(code: code) {
                if PendingActivationPlan.asksForAnotherCode(after: activationOutcome, session: terminal.status) {
                    askForCode(refusal)
                } else {
                    activationPath = "The token server's code was refused"
                }
                return
            }
            activationPath = "Activated automatically from the token server"
            await enableAfterActivation()
        }
    }

    /// Opens the sheet with `line` in it and under the activation step.
    func askForCode(_ line: String) {
        activationPath = "Waiting for the activation code"
        activationMessage = line
        sheetMessage = line
        isActivationPresented = true
    }

    /// Reports this device's activation ID to the local token server, then opens the sheet with the outcome, so a
    /// code requested once it shows is this device's. A failed report blocks nothing and is sent again later.
    func runReportActivationId(_ activationId: String) {
        activationPath = "Waiting for the activation code"
        isWorking = true
        Task { @MainActor in
            defer { isWorking = false }
            do {
                try await TokenServerActivation.reportId(activationId)
                activationMessage = "✓ Activation ID reported to the token server"
            } catch {
                activationPlan.reportFailed(for: activationId)
                activationMessage = "✗ The token server did not take the activation ID: \(error.localizedDescription)"
            }
            // A switch or session that moved during the report is acted on by the trigger when this ends.
            let (step, isOn) = (PendingActivationPlan.Step.reportActivationId(activationId), activatesAutomatically)
            guard PendingActivationPlan.isCurrent(step, pendingActivationId: pendingActivationId, activatesAutomatically: isOn)
            else { return }
            sheetMessage = activationMessage
            isActivationPresented = true
        }
    }

    /// Forgets what the sheet held, so a closed sheet opens empty.
    func clearActivationSheet() {
        sheetMessage = ""
        codeEntry = ActivationCodeEntry()
    }

    /// Fills the boxes with this device's code from the local token server, a development helper.
    func runGetActivationCode(_ activationId: String) {
        sheetMessage = ""
        isWorking = true
        Task { @MainActor in
            defer { isWorking = false }
            let fetched = await Task { try await TokenServerActivation.issueCode(for: activationId) }.result
            // A sheet closed during the fetch was cleared, and stays that way.
            guard PendingActivationPlan.sheetTakesAnswer(
                for: activationId,
                sheetIsOpen: isActivationPresented,
                pendingActivationId: pendingActivationId
            ) else { return }
            switch fetched {
            case let .success(code):
                guard let entry = ActivationCodeEntry(exactly: code) else {
                    sheetMessage = "✗ The token server's code is not six digits, so it was not filled in"
                    return
                }
                codeEntry = entry
            case let .failure(error):
                sheetMessage = "✗ The token server issued no code: \(error.localizedDescription)"
            }
        }
    }
}
