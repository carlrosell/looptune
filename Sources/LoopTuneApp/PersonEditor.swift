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
    @State private var rangeError: String?
    private var unit: GlucoseUnit { person.glucoseUnit }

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

                Section {
                    Picker("Unit", selection: $person.glucoseUnit) {
                        Text("mmol/L").tag(GlucoseUnit.millimolesPerLiter)
                        Text("mg/dL").tag(GlucoseUnit.milligramsPerDeciliter)
                    }
                    .pickerStyle(.segmented)
                    .fixedSize()
                    InRangeEditor(
                        low: Binding(get: { person.inRangeLow }, set: { person.inRangeLowMgdl = $0 }),
                        high: Binding(get: { person.inRangeHigh }, set: { person.inRangeHighMgdl = $0 }),
                        unit: unit
                    )
                    if let rangeError {
                        Label(rangeError, systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                } header: {
                    Text("Glucose")
                } footer: {
                    Text("The unit is used for every glucose value in this person's window. The range sets the in-range % per day and the chart lines, from the next analysis. Neither changes the suggestions.")
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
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
        guard person.inRangeLow < person.inRangeHigh,
              person.inRangeLow >= 40, person.inRangeHigh <= 400 else {
            rangeError = "Low must be below high, within \(unit.formatRange(40...400)) \(unit.shortLabel)."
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

/// Low and high in-range limits on one row, edited in `unit` and stored in
/// mg/dL.
struct InRangeEditor: View {
    @Binding var low: Double
    @Binding var high: Double
    let unit: GlucoseUnit

    var body: some View {
        LabeledContent("In range") {
            HStack(spacing: 6) {
                field("Low", value: $low)
                Text("–")
                field("High", value: $high)
                Text(unit.shortLabel)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func field(_ title: String, value: Binding<Double>) -> some View {
        let display = Binding<Double>(
            get: { unit.fromMilligramsPerDeciliter(value.wrappedValue) },
            set: { value.wrappedValue = unit.toMilligramsPerDeciliter($0) }
        )
        return TextField(title, value: display, format: .number.precision(.fractionLength(unit == .millimolesPerLiter ? 1 : 0)))
            .labelsHidden()
            .textFieldStyle(.roundedBorder)
            .multilineTextAlignment(.trailing)
            .frame(width: 56)
            .help("\(title) limit")
    }
}
