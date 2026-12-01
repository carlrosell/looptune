import Foundation
import LoopTuneKit

/// The person's site and analysis settings captured when a run starts. The
/// saved run records exactly these values, even if the person is edited while
/// it is pending.
struct AnalysisRequest: Sendable {
    var urlString: String
    var token: String
    var configuration: TuningConfiguration
    var endingAt: Date

    var credentials: NightscoutCredentials {
        token.isEmpty ? .none : .token(token)
    }
}

/// One report per `TuningScope`, in `TuningScope.allCases` order, and the
/// origin of the site the data came from.
typealias AnalysisOutput = (reports: [ScopedRunReport], origin: SiteOrigin)

/// Executes one analysis. The app uses `liveAnalysis`; tests substitute a runner
/// whose completion they control.
typealias AnalysisRunner = @Sendable (AnalysisRequest) async throws -> AnalysisOutput

/// Fetches from Nightscout and runs the pipeline off the main actor: all
/// settings together plus each setting on its own, so the effect of a single
/// change can be compared.
@Sendable
func liveAnalysis(_ request: AnalysisRequest) async throws -> AnalysisOutput {
    try await Task.detached(priority: .userInitiated) {
        let client = try NightscoutClient(rawURLString: request.urlString, credentials: request.credentials)
        // Finished days are served from the local day cache; the current day
        // is always fetched fresh.
        return try await TuningPipeline().runAllScopes(
            client: client,
            configuration: request.configuration,
            endingAt: request.endingAt,
            cache: DayCache()
        )
    }.value
}
