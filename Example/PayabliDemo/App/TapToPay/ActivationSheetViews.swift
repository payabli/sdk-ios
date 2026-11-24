import SwiftUI

/// The id a backend sends with the paypoint to issue this device's activation code.
struct ActivationIdSection: View {
    let activationId: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Activation ID")
                .font(.caption.weight(.semibold))
                .foregroundColor(.payabliOnSurfaceVariant)
            if let activationId {
                Text(activationId)
                    .font(.footnote.monospaced())
                    .textSelection(.enabled)
            } else {
                Text("No activation is owed.")
                    .font(.footnote)
            }
        }
    }
}

/// Six digit boxes drawn over one number-pad field, so paste, backspace and VoiceOver all act on that field.
struct ActivationCodeBoxes<Focus: Hashable>: View {
    @Binding var entry: ActivationCodeEntry
    var focusedField: FocusState<Focus?>.Binding
    let focusValue: Focus

    var body: some View {
        ZStack {
            TextField("", text: Binding(
                get: { entry.digits },
                set: { entry = ActivationCodeEntry($0) }
            ))
            .keyboardType(.numberPad)
            .textContentType(.oneTimeCode)
            .autocorrectionDisabled()
            .focused(focusedField, equals: focusValue)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            // The field draws nothing; the boxes above it show its digits.
            .foregroundColor(.clear)
            .tint(.clear)
            .accessibilityLabel("Activation code")
            .accessibilityHint("Six digits")

            HStack(spacing: 8) {
                ForEach(0 ..< ActivationCodeEntry.length, id: \.self) { index in
                    box(index)
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .frame(height: 52)
    }

    private func box(_ index: Int) -> some View {
        let isNext = focusedField.wrappedValue == focusValue && index == min(entry.digits.count, ActivationCodeEntry.length - 1)
        return Text(entry.digit(at: index).map(String.init) ?? "")
            .font(.title2.monospacedDigit().weight(.semibold))
            .foregroundColor(.payabliOnSurface)
            .frame(maxWidth: .infinity, minHeight: 52)
            .background(Color.payabliSurfaceContainer)
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(isNext ? Color.payabliPrimary : Color.payabliNeutral.opacity(0.4), lineWidth: isNext ? 2 : 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: 8))
    }
}
