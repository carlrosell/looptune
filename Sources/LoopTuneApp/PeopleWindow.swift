import SwiftUI
import LoopTuneKit

/// The start window: everyone whose settings LoopTune analyzes. Opening a
/// person shows their own window; their settings are edited in a sheet.
struct PeopleWindow: View {
    @Environment(PeopleStore.self) private var people
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow

    @State private var search = ""
    @State private var selection: String?
    @State private var editing: PersonEditTarget?
    @State private var pendingDelete: Person?

    /// Open the last person once per launch instead of stopping here.
    @MainActor private static var didRestoreLastPerson = false

    private var filtered: [Person] {
        let query = search.trimmingCharacters(in: .whitespaces).lowercased()
        guard !query.isEmpty else { return people.people }
        return people.people.filter {
            $0.displayName.lowercased().contains(query) || $0.siteURL.lowercased().contains(query)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            header
            if people.people.isEmpty {
                emptyState
            } else {
                HStack(spacing: 14) {
                    searchField
                    Text("Double-click a person or press Return to open")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                list
            }
            if let notice = people.notice {
                Label(notice, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
        .padding(28)
        .frame(minWidth: 640, minHeight: 600)
        .sheet(item: $editing) { target in
            PersonEditor(
                person: target.person,
                token: people.token(for: target.person),
                isNew: target.isNew
            ) { person, token in
                people.save(person, token: token)
                selection = person.id
            }
        }
        .confirmationDialog(
            "Delete \(pendingDelete?.displayName ?? "")?",
            isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
            presenting: pendingDelete
        ) { person in
            Button("Delete", role: .destructive) { people.delete(id: person.id) }
        } message: { _ in
            Text("Their settings and saved analyses are removed from this Mac. Nightscout is not changed.")
        }
        .onAppear(perform: restoreLastPerson)
        .onChange(of: people.requestsNewPerson, initial: true) { _, requested in
            guard requested else { return }
            people.requestsNewPerson = false
            editing = PersonEditTarget(person: Person(), isNew: true)
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 14) {
            Image(systemName: "person.2.fill")
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 46, height: 46)
                .background(Color.accentColor.gradient, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text("People")
                    .font(.title.weight(.semibold))
                Text(people.people.count == 1 ? "1 person" : "\(people.people.count) people")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                editing = PersonEditTarget(person: Person(), isNew: true)
            } label: {
                Label("New Person", systemImage: "plus")
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
        }
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField("Search people", text: $search)
                .textFieldStyle(.plain)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .frame(maxWidth: 320)
        .background(.quinary, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(.quaternary))
    }

    private var list: some View {
        List(filtered, selection: $selection) { person in
            PersonRow(
                person: person,
                open: { open(person) },
                edit: { edit(person) },
                duplicate: { selection = people.duplicate(person).id },
                delete: { pendingDelete = person }
            )
            .tag(person.id)
        }
        .listStyle(.inset)
        .scrollContentBackground(.hidden)
        .contextMenu(forSelectionType: String.self) { ids in
            if let id = ids.first, let person = people.person(id: id) {
                Button("Open") { open(person) }
                Button("Edit…") { edit(person) }
                Button("Duplicate") { selection = people.duplicate(person).id }
                Divider()
                Button("Delete…", role: .destructive) { pendingDelete = person }
            }
        } primaryAction: { ids in
            for id in ids {
                if let person = people.person(id: id) { open(person) }
            }
        }
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label("No people yet", systemImage: "person.crop.circle.badge.plus")
        } description: {
            Text("Add someone with their Nightscout site to analyze their Loop settings.")
        } actions: {
            Button("New Person") { editing = PersonEditTarget(person: Person(), isNew: true) }
                .buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func open(_ person: Person) {
        openWindow(value: person.id)
    }

    private func edit(_ person: Person) {
        editing = PersonEditTarget(person: person, isNew: false)
    }

    private func restoreLastPerson() {
        guard !Self.didRestoreLastPerson else { return }
        Self.didRestoreLastPerson = true
        guard let id = people.lastOpenedPersonID, people.person(id: id) != nil else { return }
        openWindow(value: id)
        dismissWindow(id: LoopTuneApp.peopleWindowID)
    }
}

private struct PersonRow: View {
    let person: Person
    let open: () -> Void
    let edit: () -> Void
    let duplicate: () -> Void
    let delete: () -> Void

    var body: some View {
        HStack(spacing: 14) {
            PersonAvatar(person: person, size: 44)
            VStack(alignment: .leading, spacing: 3) {
                Text(person.displayName)
                    .font(.headline)
                Text(siteAndSummary)
                    .font(.system(.callout, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 12)
            Button("Open", action: open)
                .controlSize(.large)
            Menu {
                Button("Edit…", action: edit)
                Button("Duplicate", action: duplicate)
                Divider()
                Button("Delete…", role: .destructive, action: delete)
            } label: {
                Image(systemName: "ellipsis")
                    .frame(width: 24, height: 24)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Edit, duplicate or delete")
        }
        .padding(.vertical, 8)
    }

    /// The site is left out when it already is the name.
    private var siteAndSummary: String {
        let site = person.siteHost ?? person.siteURL
        let summary = "\(person.analysisSummary) · \(person.inRangeSummary)"
        return site == person.displayName ? summary : "\(site)  ·  \(summary)"
    }
}

/// A person's initials on a colour picked from their id.
struct PersonAvatar: View {
    let person: Person
    let size: CGFloat

    private static let colors: [Color] = [.blue, .teal, .green, .orange, .pink, .purple, .indigo]

    private var color: Color {
        let sum = person.id.unicodeScalars.reduce(0) { $0 + Int($1.value) }
        return Self.colors[sum % Self.colors.count]
    }

    var body: some View {
        Text(person.initials)
            .font(.system(size: size * 0.38, weight: .semibold, design: .rounded))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(color.gradient, in: RoundedRectangle(cornerRadius: size * 0.26, style: .continuous))
    }
}
