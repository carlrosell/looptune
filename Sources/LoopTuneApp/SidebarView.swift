import SwiftUI
import LoopTuneKit

/// Sidebar: who this window is for, the Analyze button, and their persisted
/// run history. The list's selection binds to the shown run.
struct SidebarView: View {
    @Bindable var model: TuningViewModel
    let editPerson: () -> Void

    var body: some View {
        List(selection: $model.selectedRunID) {
            if let person = model.person {
                Section {
                    PersonHeader(person: person, edit: editPerson)
                }
            }

            Section {
                Button(action: model.run) {
                    HStack(spacing: 8) {
                        if model.isRunning {
                            ProgressView().controlSize(.small)
                        }
                        Text(model.isRunning ? "Analyzing…" : "Analyze")
                            .frame(maxWidth: .infinity)
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .keyboardShortcut(.defaultAction)
                .disabled(!model.canRun)
            }

            if case .failed(let message) = model.phase {
                Section {
                    Label(message, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }

            if let notice = model.notice {
                Section {
                    Label(notice, systemImage: "info.circle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if !model.runs.isEmpty {
                Section("Recent analyses") {
                    ForEach(model.runs) { run in
                        RunRow(run: run, showsSource: !(model.person?.isSource(of: run) ?? false))
                            .tag(run.id)
                            .contextMenu {
                                Button("Delete", role: .destructive) {
                                    model.deleteRun(id: run.id)
                                }
                            }
                    }
                }
            }

            Section {
                Label {
                    Text("Experimental analysis—not medical advice. Review changes with your care team.")
                } icon: {
                    Image(systemName: "exclamationmark.triangle")
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
            }
        }
        .listStyle(.sidebar)
    }
}

/// One row in the run history: when it ran, the site it analyzed, and the
/// headline changes.
struct RunRow: View {
    let run: SavedRun
    /// Shown when the run came from another site than the person's current
    /// one, for example after their site URL was changed.
    var showsSource = true

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(run.createdAt, format: .dateTime.month().day().hour().minute())
                .font(.callout.weight(.medium))
            if showsSource {
                RunSourceLabel(source: run.source)
            }
            Text(run.headline)
                .font(.caption)
                .foregroundStyle(.secondary)
                .monospacedDigit()
            let insufficient = run.recommendation.insufficientData
            if !insufficient.isEmpty {
                Label("Insufficient data: \(insufficient.description)", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption2)
                    .foregroundStyle(.orange)
                    .lineLimit(2)
                    .help("These blocks show your pump value and an interpolated alternative instead of a recommendation.")
            }
        }
        .padding(.vertical, 2)
    }
}

/// The person this window analyzes, with their settings in one line.
private struct PersonHeader: View {
    let person: Person
    let edit: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                PersonAvatar(person: person, size: 34)
                VStack(alignment: .leading, spacing: 1) {
                    Text(person.displayName)
                        .font(.headline)
                    if person.siteHost != person.displayName {
                        Text(person.siteHost ?? person.siteURL)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                Spacer(minLength: 4)
                Button(action: edit) {
                    Image(systemName: "slider.horizontal.3")
                }
                .buttonStyle(.borderless)
                .help("Edit settings for \(person.displayName)")
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(person.analysisSummary)
                    .lineLimit(2)
                Text(person.inRangeSummary)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 4)
    }
}

/// The site a saved run analyzed. It comes from the run, never the connection
/// form. Long origins are truncated in the middle so the scheme and port stay
/// visible; the tooltip holds the full value.
struct RunSourceLabel: View {
    let source: SavedRun.Source

    var body: some View {
        Text(source.label)
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.middle)
            .help(source.help)
    }
}

extension SavedRun.Source {
    /// The full source and, for a legacy record, what was not saved.
    var help: String {
        switch self {
        case .origin:
            return label
        case .host:
            return "\(label) (saved without its scheme and port)"
        case .unknown:
            return "This analysis was saved without its site."
        }
    }
}
