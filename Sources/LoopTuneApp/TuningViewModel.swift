import Foundation
import Observation
import LoopTuneKit

/// Drives one person's window: runs the pipeline off the main actor with that
/// person's settings, persists completed runs, and exposes their run history
/// for the sidebar.
@MainActor
@Observable
final class TuningViewModel {
    enum Phase: Equatable {
        case idle
        case running
        case done
        case failed(String)
    }

    let personID: String

    // State
    var phase: Phase = .idle
    var notice: String?
    /// This person's saved runs, newest first (the sidebar list).
    var runs: [SavedRun] = []
    /// The run currently shown in the detail pane.
    var selectedRunID: String?

    private let people: PeopleStore
    private let runner: AnalysisRunner
    /// The analysis in flight, if any. Tests await it to observe completion.
    @ObservationIgnored private(set) var runTask: Task<Void, Never>?

    var person: Person? { people.person(id: personID) }

    var selectedRun: SavedRun? {
        runs.first { $0.id == selectedRunID }
    }

    init(personID: String, people: PeopleStore, runner: @escaping AnalysisRunner = liveAnalysis) {
        self.personID = personID
        self.people = people
        self.runner = runner
        runs = people.runs(for: personID)
        selectedRunID = runs.first?.id
    }

    /// True while an analysis is pending.
    var isRunning: Bool {
        phase == .running
    }

    var canRun: Bool {
        guard let person else { return false }
        return !person.siteURL.trimmingCharacters(in: .whitespaces).isEmpty && !isRunning
    }

    func run() {
        guard canRun, let person else { return }
        phase = .running
        notice = nil

        let request = AnalysisRequest(
            urlString: person.siteURL,
            token: people.token(for: person),
            configuration: TuningConfiguration(
                days: person.days,
                insulinType: person.insulinType,
                scheduleBlocks: person.scheduleBlocks,
                inRange: person.inRange
            ),
            endingAt: Date()
        )
        let runner = self.runner
        let personID = personID

        runTask = Task {
            do {
                let output = try await runner(request)
                guard let all = output.reports.first(where: { $0.scope == .all }) else {
                    throw TuningPipeline.PipelineError.noGlucose
                }

                let run = SavedRun(
                    id: RunStore.makeID(createdAt: request.endingAt),
                    createdAt: request.endingAt,
                    origin: output.origin,
                    days: request.configuration.days,
                    insulinType: request.configuration.insulinType,
                    recommendation: all.recommendation,
                    diagnostics: all.diagnostics,
                    scopedReports: output.reports,
                    personID: personID
                )
                if !self.people.runStore.save(run) {
                    self.notice = "The analysis succeeded, but its history file could not be saved."
                }
                self.runs.insert(run, at: 0)
                self.selectedRunID = run.id
                self.phase = .done
            } catch {
                self.phase = .failed(Self.describe(error))
            }
        }
    }

    func deleteRun(id: String) {
        guard people.runStore.delete(id: id) else {
            notice = "That saved analysis could not be deleted."
            return
        }
        runs.removeAll { $0.id == id }
        if selectedRunID == id {
            selectedRunID = runs.first?.id
        }
    }

    /// The failure text the app shows. It never includes text carried by the
    /// error, such as a failing request URL with its access token.
    static func describe(_ error: Error) -> String {
        ErrorMessage.describe(error)
    }
}
