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

    var person: Person? { people.person(id: personID) }

    var selectedRun: SavedRun? {
        runs.first { $0.id == selectedRunID }
    }

    init(personID: String, people: PeopleStore) {
        self.personID = personID
        self.people = people
        runs = people.runs(for: personID)
        selectedRunID = runs.first?.id
    }

    var canRun: Bool {
        guard let person else { return false }
        return !person.siteURL.isEmpty && phase != .running
    }

    func run() {
        guard canRun, let person else { return }
        phase = .running
        notice = nil

        let urlString = person.siteURL
        let token = people.token(for: person)
        let credentials: NightscoutCredentials = token.isEmpty ? .none : .token(token)
        let config = TuningConfiguration(
            days: person.days,
            insulinType: person.insulinType,
            scheduleBlocks: person.scheduleBlocks,
            inRange: person.inRange
        )
        let now = Date()
        let personID = personID

        Task {
            do {
                let output = try await Task.detached(priority: .userInitiated) {
                    let client = try NightscoutClient(rawURLString: urlString, credentials: credentials)
                    // Finished days are served from the local day cache; the
                    // current day is always fetched fresh.
                    // All settings together plus each setting on its own, so
                    // the effect of a single change can be compared.
                    return try await TuningPipeline().runAllScopes(client: client, configuration: config, endingAt: now, cache: DayCache())
                }.value
                guard let all = output.reports.first(where: { $0.scope == .all }) else {
                    throw TuningPipeline.PipelineError.noGlucose
                }

                let run = SavedRun(
                    id: RunStore.makeID(createdAt: now),
                    createdAt: now,
                    siteHost: output.host,
                    days: config.days,
                    insulinType: config.insulinType,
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

    static func describe(_ error: Error) -> String {
        switch error {
        case NightscoutError.unauthorized:
            return "Not authorized. Check your access token."
        case NightscoutError.invalidURL:
            return "That doesn't look like a valid Nightscout URL."
        case let NightscoutError.httpStatus(code):
            return "Nightscout returned HTTP \(code)."
        case let NightscoutError.partialDecoding(path, skipped):
            return "Nightscout returned \(skipped) malformed record\(skipped == 1 ? "" : "s") from \(path). No recommendation was made."
        case TuningPipeline.PipelineError.noProfile:
            return "No profile found on this Nightscout site."
        case TuningPipeline.PipelineError.noGlucose:
            return "Not enough glucose data in the selected window."
        case let TuningPipeline.PipelineError.insufficientUsableData(minimum, actual):
            return "Only \(actual) usable samples remained; at least \(minimum) are required. No recommendation was made."
        case TuningPipeline.PipelineError.invalidAnalysisWindow:
            return "The selected analysis window is invalid."
        case let TuningPipeline.PipelineError.invalidInput(field):
            return "The \(field) data is invalid, so no recommendation was made."
        default:
            return "\(error)"
        }
    }
}
