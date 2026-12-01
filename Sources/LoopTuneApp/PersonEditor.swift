import SwiftUI
import LoopTuneKit

/// Sheet for adding or editing a person: their Nightscout site and how to
/// analyze it.
struct PersonEditor: View {
    let isNew: Bool
    let onSave: (Person, String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var person: Person
    @State private var token: String
    @State private var urlError: String?

    init(person: Person, token: String, isNew: Bool, onSave: @escaping (Person, String) -> Void) {
        self.isNew = isNew
        self.onSave = onSave
        _person = State(initialValue: person)
        _token = State(initialValue: token)
    }

    var body: some View {
        VStack(spacing: 0) {
            Text(isNew ? "New Person" : "Edit \(person.displayName)")
                .font(.title3.weight(.semibold))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20)
                .padding(.top, 18)
            Form {
                Section {
                    TextField("Name", text: $person.name, prompt: Text("Who this is for"))
                }

                Section {
                    TextField("Site URL", text: $person.siteURL, prompt: Text("your-site.example.com"))
                        .autocorrectionDisabled()
                    SecureField("Access token", text: $token, prompt: Text("Optional"))
                    if let urlError {
                        Label(urlError, systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                } header: {
                    Text("Nightscout")
                } footer: {
                    Text("A token with the readable role is only needed for private sites. It is kept in your Keychain.")
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                Section("Analysis") {
                    Stepper(value: $person.days, in: 1...30) {
                        LabeledContent("History", value: "\(person.days) day\(person.days == 1 ? "" : "s")")
                    }
                    Picker("Insulin", selection: $person.insulinType) {
                        ForEach(InsulinType.allCases, id: \.self) { type in
                            Text(type.rawValue.capitalized).tag(type)
                        }
                    }
                    ScheduleBlocksEditor(blocks: $person.scheduleBlocks)
                }
            }
            .formStyle(.grouped)

            Divider()
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(isNew ? "Add Person" : "Save") { save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(person.siteURL.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .padding(16)
        }
        .frame(width: 460)
        .frame(idealHeight: 560)
    }

    private func save() {
        guard let sanitized = CredentialStore.sanitizedURLString(person.siteURL) else {
            urlError = "That doesn't look like a valid Nightscout URL."
            return
        }
        var saved = person
        saved.siteURL = sanitized
        saved.name = saved.name.trimmingCharacters(in: .whitespaces)
        onSave(saved, token.trimmingCharacters(in: .whitespacesAndNewlines))
        dismiss()
    }
}

/// Which person the editor sheet shows.
struct PersonEditTarget: Identifiable {
    let person: Person
    let isNew: Bool
    var id: String { person.id }
}
