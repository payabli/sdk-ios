import SwiftUI

struct TapToPayQAStateEntry: Identifiable {
    let id = UUID()
    let label: String
}

/// Closes a payment by its transaction ID. The close runs whatever the session's state, so it is not a step.
struct TapToPayCloseSection: View {
    @ObservedObject var terminal: TapToPayTerminal
    @Binding var paymentTransId: String
    let log: (String) -> Void

    @State private var message = ""
    @State private var isClosing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Close a payment")
                .font(.headline)
            TextField("Transaction ID", text: $paymentTransId)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .textFieldStyle(.roundedBorder)
            Button { runClose() } label: {
                Label("Close payment", systemImage: "checkmark.seal")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .disabled(isClosing || trimmedId.isEmpty)
            if !message.isEmpty {
                Text(message)
                    .font(.caption)
                    .foregroundColor(message.hasPrefix("✗") ? .payabliError : .payabliOnSurfaceVariant)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            }
        }
    }

    private var trimmedId: String {
        paymentTransId.trimmingCharacters(in: .whitespaces)
    }

    private func runClose() {
        let id = trimmedId
        message = ""
        isClosing = true
        Task { @MainActor in
            defer { isClosing = false }
            do {
                try await terminal.close(paymentTransId: id)
                message = "✓ Closed · txn \(id)"
            } catch {
                message = ActionLine.failed(error)
                log(ActionLine.failureEvent(step: "close", error: error))
            }
        }
    }
}
