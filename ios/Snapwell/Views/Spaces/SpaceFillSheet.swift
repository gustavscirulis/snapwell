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
        NavigationStack {
            Form {
                Section {
                    Toggle("Fill automatically", isOn: $isOn)
                } footer: {
                    Text("Adds matching items from your library and new imports. Anything you add or remove yourself stays that way.")
                }

                if isOn {
                    Section {
                        TextField(
                            "What belongs here", text: $text,
                            prompt: Text("Warm rooms with natural wood and soft light. No offices."), axis: .vertical
                        )
                        .lineLimit(4...10)
                        .focused($isTextFocused)
                        .accessibilityLabel("What belongs here")
                        .accessibilityIdentifier("space-fill-text")
                    } footer: {
                        Text("Say what belongs here, and what doesn’t.")
                    }
                }

                if let status = status.text {
                    Section { Text(status).foregroundStyle(.secondary) }
                }
            }
            .disabled(!isLoaded)
            .navigationTitle(space.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        filler.setRule(text: text, isOn: isOn, for: space.id)
                        dismiss()
                    }
                    .disabled(!canSave)
                }
            }
        }
        .presentationDetents([.medium, .large])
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
        }
    }
}
