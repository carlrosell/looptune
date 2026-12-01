import SwiftUI
import LoopTuneKit

/// Running as a bare SPM executable (no .app bundle) leaves the process in the
/// "prohibited" activation policy: the window renders but can never take focus.
/// Promote to a regular foreground app and activate on launch.
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Set while quitting, so closing person windows does not reopen People.
    @MainActor static var isTerminating = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        Self.isTerminating = true
        return .terminateNow
    }

    /// Like other multi-window Mac apps, LoopTune keeps running with no
    /// windows; closing the last person window brings People back instead.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }
}

@main
struct LoopTuneApp: App {
    static let peopleWindowID = "people"

    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var people = PeopleStore()

    var body: some Scene {
        Window("People", id: Self.peopleWindowID) {
            PeopleWindow()
                .environment(people)
        }
        .defaultSize(width: 900, height: 640)
        .commands {
            PeopleCommands(people: people)
        }

        WindowGroup("Person", for: String.self) { $personID in
            if let personID {
                PersonWindow(personID: personID)
                    .environment(people)
                    .frame(minWidth: 860, minHeight: 600)
            }
        }
        .defaultSize(width: 1400, height: 960)
    }
}

/// File ▸ New Person (⌘N) and Window ▸ People (⇧⌘P).
struct PeopleCommands: Commands {
    let people: PeopleStore
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Person…") {
                openWindow(id: LoopTuneApp.peopleWindowID)
                people.requestsNewPerson = true
            }
            .keyboardShortcut("n")
        }
        CommandGroup(before: .windowList) {
            Button("People") { openWindow(id: LoopTuneApp.peopleWindowID) }
                .keyboardShortcut("p", modifiers: [.command, .shift])
            Divider()
        }
    }
}

/// One person's window. Shows a placeholder if the person was deleted while
/// the window was open.
struct PersonWindow: View {
    let personID: String
    @Environment(PeopleStore.self) private var people

    var body: some View {
        if people.person(id: personID) != nil {
            PersonContentView(personID: personID, people: people)
        } else {
            ContentUnavailableView(
                "This person was deleted",
                systemImage: "person.crop.circle.badge.xmark",
                description: Text("Open People to choose someone else.")
            )
        }
    }
}

struct PersonContentView: View {
    @State private var model: TuningViewModel
    @State private var showingDisplaySettings = false
    @State private var editing: PersonEditTarget?
    @Environment(\.openWindow) private var openWindow
    private let people: PeopleStore
    /// An empty value means "follow the selected Nightscout profile" until the
    /// user makes an explicit app-wide choice.
    @AppStorage("displayGlucoseUnit") private var storedDisplayUnit = ""

    init(personID: String, people: PeopleStore) {
        self.people = people
        _model = State(initialValue: TuningViewModel(personID: personID, people: people))
    }

    var body: some View {
        NavigationSplitView {
            SidebarView(model: model, editPerson: editPerson)
                .navigationSplitViewColumnWidth(min: 300, ideal: 330, max: 400)
        } detail: {
            DetailPane(model: model, displayUnit: displayUnit)
                .frame(minWidth: 520)
        }
        .navigationTitle(model.person?.displayName ?? "LoopTune")
        .navigationSubtitle(subtitle)
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Button {
                    openWindow(id: LoopTuneApp.peopleWindowID)
                } label: {
                    Label("People", systemImage: "person.2")
                }
                .help("Show People (⇧⌘P)")
            }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    showingDisplaySettings.toggle()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "gearshape")
                        Text(displayUnit.shortLabel)
                    }
                }
                .help("Display settings")
                .popover(isPresented: $showingDisplaySettings, arrowEdge: .bottom) {
                    DisplaySettingsPanel(displayUnit: displayUnitBinding)
                }
            }
        }
        .sheet(item: $editing) { target in
            PersonEditor(person: target.person, token: people.token(for: target.person), isNew: false) { person, token in
                people.save(person, token: token)
            }
        }
        .onAppear {
            people.openPersonWindows += 1
            people.lastOpenedPersonID = model.personID
        }
        .onDisappear {
            people.openPersonWindows -= 1
            if people.openPersonWindows <= 0, !AppDelegate.isTerminating {
                openWindow(id: LoopTuneApp.peopleWindowID)
            }
        }
    }

    private func editPerson() {
        guard let person = model.person else { return }
        editing = PersonEditTarget(person: person, isNew: false)
    }

    private var displayUnit: GlucoseUnit {
        GlucoseUnit(rawValue: storedDisplayUnit)
            ?? model.selectedRun?.recommendation.profileGlucoseUnit
            ?? .milligramsPerDeciliter
    }

    private var displayUnitBinding: Binding<GlucoseUnit> {
        Binding(
            get: { displayUnit },
            set: { storedDisplayUnit = $0.rawValue }
        )
    }

    private var subtitle: String {
        guard let run = model.selectedRun else { return "" }
        return "\(run.days) day\(run.days == 1 ? "" : "s") · \(run.recommendation.totalSamples) samples"
    }
}

struct DisplaySettingsPanel: View {
    @Binding var displayUnit: GlucoseUnit

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Display settings")
                .font(.headline)
            Picker("Glucose unit", selection: $displayUnit) {
                Text("mg/dL").tag(GlucoseUnit.milligramsPerDeciliter)
                Text("mmol/L").tag(GlucoseUnit.millimolesPerLiter)
            }
            .pickerStyle(.radioGroup)
            Text("This unit is used for every glucose value, chart, tooltip, and table in the app.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .frame(width: 260)
    }
}
