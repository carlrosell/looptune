import Foundation

/// A completed analysis, persisted so it can be revisited later. Bundles the
/// recommendation, the detail/diagnostics, and enough metadata to list it.
public struct SavedRun: Codable, Sendable, Identifiable, Equatable {
    public var id: String
    public var createdAt: Date
    public var siteHost: String
    public var days: Int
    public var insulinTypeRaw: String
    /// The all-settings recommendation and its diagnostics.
    public var recommendation: TuningRecommendation
    public var diagnostics: RunDiagnostics
    /// One report per `TuningScope`, including `.all`. Absent from runs saved
    /// before one-setting-at-a-time reports existed.
    public var scopedReports: [ScopedRunReport]?
    /// The app person this run belongs to. Absent from runs saved before
    /// people existed; those belong to the person with the same site.
    public var personID: String?

    public init(
        id: String,
        createdAt: Date,
        siteHost: String,
        days: Int,
        insulinType: InsulinType,
        recommendation: TuningRecommendation,
        diagnostics: RunDiagnostics,
        scopedReports: [ScopedRunReport]? = nil,
        personID: String? = nil
    ) {
        self.id = id
        self.createdAt = createdAt
        self.siteHost = siteHost
        self.days = days
        self.insulinTypeRaw = insulinType.rawValue
        self.recommendation = recommendation
        self.diagnostics = diagnostics
        self.scopedReports = scopedReports
        self.personID = personID
    }

    /// Whether this run can show each setting on its own.
    public var hasScopedReports: Bool { !(scopedReports ?? []).isEmpty }

    /// This run with the recommendation and diagnostics for `scope`; the
    /// all-settings run when that scope is unavailable.
    public func selecting(_ scope: TuningScope) -> SavedRun {
        guard let report = scopedReports?.first(where: { $0.scope == scope }) else { return self }
        var copy = self
        copy.recommendation = report.recommendation
        copy.diagnostics = report.diagnostics
        return copy
    }

    public var insulinType: InsulinType {
        InsulinType(rawValue: insulinTypeRaw) ?? .novolog
    }

    /// A one-line summary of the headline changes, e.g. "ISF +6% · CR −4%".
    public var headline: String {
        let basal = percent(recommendation.pumpDailyBasal, recommendation.tunedDailyBasal)
        return "Basal \(basal) · ISF \(signed(recommendation.sensitivity.percentChange)) · CR \(signed(recommendation.carbRatio.percentChange))"
    }

    private func percent(_ from: Double, _ to: Double) -> String {
        guard from > 0 else { return "±0%" }
        return signed((to - from) / from * 100)
    }

    private func signed(_ value: Double) -> String {
        abs(value) < 0.5 ? "0%" : String(format: "%+.0f%%", value)
    }
}

/// The recommendation and diagnostics for one `TuningScope`.
public struct ScopedRunReport: Codable, Sendable, Equatable {
    public var scope: TuningScope
    public var recommendation: TuningRecommendation
    public var diagnostics: RunDiagnostics

    public init(scope: TuningScope, recommendation: TuningRecommendation, diagnostics: RunDiagnostics) {
        self.scope = scope
        self.recommendation = recommendation
        self.diagnostics = diagnostics
    }
}
