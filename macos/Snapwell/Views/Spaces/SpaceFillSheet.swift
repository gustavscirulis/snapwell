import SwiftUI

/// Says what belongs in a Space, so that Snapwell can fill it.
struct SpaceFillSheet: View {
    let space: Space

    @Environment(\.dismiss) private var dismiss
    @State private var filler = SpaceFiller.shared
    @State private var isOn = false
    @State private var text = ""
    @State private var isLoaded = false
    @State private var providerAdvice: String?
    @FocusState private var isTextFocused: Bool

    private var status: SpaceFillStatus {
        SpaceFillStatus(space, filler: filler, providerAdvice: providerAdvice)
    }

    private var canSave: Bool {
        isLoaded && (!isOn || !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    Toggle("Fill automatically", isOn: $isOn)
                    TextField(
                        "What belongs here", text: $text,
                        prompt: Text("Warm rooms with natural wood and soft light. No offices."), axis: .vertical
                    )
                    .labelsHidden()
                    .lineLimit(4...8)
                    .focused($isTextFocused)
                    .disabled(!isOn)
                    .accessibilityLabel("What belongs here")
                    .accessibilityIdentifier("space-fill-text")
                } header: {
                    Text(space.name)
                } footer: {
                    Text("Adds matching items from your library and new imports. Anything you add or remove yourself stays that way.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .formStyle(.grouped)
            .scrollDisabled(true)
            .fixedSize(horizontal: false, vertical: true)
            .disabled(!isLoaded)

            HStack {
                Text(status.text ?? "")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save") {
                    filler.setRule(text: text, isOn: isOn, for: space.id)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!canSave)
            }
            .padding([.horizontal, .bottom], 20)
        }
        .frame(width: 460)
        .task {
            providerAdvice = filler.currentProviderAdvice()
            // The description may still be downloading from iCloud.
            while !Task.isCancelled {
                filler.store.load(space.id)
                if filler.store.readable.contains(space.id) { break }
                try? await Task.sleep(for: .seconds(1))
            }
            guard !Task.isCancelled else { return }
            let rule = filler.store.rule(for: space.id)
            text = rule.text
            // Someone who opens this for the first time wants to turn it on.
            isOn = rule.isOn || rule.editedAt == 0
            isLoaded = true
            isTextFocused = isOn
        }
        .onChange(of: isOn) { _, isOn in
            if isOn { isTextFocused = true }
        }
    }
}
