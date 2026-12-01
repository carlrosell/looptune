import Foundation

/// A per-local-day summary of the data that was ingested for a run — the
/// "what went in" view.
public struct DaySummary: Codable, Sendable, Equatable, Identifiable {
    public var date: String            // yyyy-MM-dd (profile-local)
    public var glucoseCount: Int
    public var meanGlucose: Double     // mg/dL
    /// Share of CGM readings inside the run's `inRange`.
    public var timeInRangePercent: Double
    public var bolusCount: Int
    public var automaticBolusCount: Int
    public var totalBolusInsulin: Double
    public var tempBasalCount: Int
    public var carbCount: Int
    public var totalCarbs: Double

    public var id: String { date }

    public init(date: String, glucoseCount: Int, meanGlucose: Double, timeInRangePercent: Double, bolusCount: Int, automaticBolusCount: Int, totalBolusInsulin: Double, tempBasalCount: Int, carbCount: Int, totalCarbs: Double) {
        self.date = date
        self.glucoseCount = glucoseCount
        self.meanGlucose = meanGlucose
        self.timeInRangePercent = timeInRangePercent
        self.bolusCount = bolusCount
        self.automaticBolusCount = automaticBolusCount
        self.totalBolusInsulin = totalBolusInsulin
        self.tempBasalCount = tempBasalCount
        self.carbCount = carbCount
        self.totalCarbs = totalCarbs
    }
}

/// Per-hour glucose deviation under the recorded settings vs the recommended
/// settings — the "what's wrong and how it changes" view. Deviation is
/// `observed − modeled` glucose change (mg/dL); values far from zero mean the
/// model does not fit what actually happened at that hour.
public struct HourDeviation: Codable, Sendable, Equatable, Identifiable {
    public var hour: Int
    /// Mean deviation under the settings recorded as active then (mg/dL).
    public var before: Double
    /// Mean deviation if the recommended settings had been used (mg/dL).
    public var after: Double
    /// Deviation evidence behind this hour, in five-minute intervals.
    public var sampleCount: Int

    public var id: Int { hour }

    /// Whether this hour's current mean deviation is large enough to flag.
    public var isProblem: Bool { abs(before) >= HourDeviation.problemThreshold }
    /// Whether the recommendation meaningfully reduces this hour's deviation.
    public var improves: Bool { abs(after) < abs(before) - 0.5 }

    /// mg/dL per 5-min interval that counts as a meaningful bias.
    public static let problemThreshold: Double = 2.0

    public init(hour: Int, before: Double, after: Double, sampleCount: Int) {
        self.hour = hour
        self.before = before
        self.after = after
        self.sampleCount = sampleCount
    }
}

/// Percentile summary for one local clock hour. Values are stored canonically
/// in mg/dL.
public struct HourlyValueDistribution: Codable, Sendable, Equatable, Identifiable {
    public var hour: Int
    public var sampleCount: Int
    public var p10: Double
    public var p25: Double
    public var median: Double
    public var p75: Double
    public var p90: Double

    public var id: Int { hour }

    public init(
        hour: Int,
        sampleCount: Int,
        p10: Double,
        p25: Double,
        median: Double,
        p75: Double,
        p90: Double
    ) {
        self.hour = hour
        self.sampleCount = sampleCount
        self.p10 = p10
        self.p25 = p25
        self.median = median
        self.p75 = p75
        self.p90 = p90
    }
}

/// Everything shown on a run's detail view: what was ingested, what the
/// algorithm thinks is off, and how the recommendation would change it.
public struct RunDiagnostics: Codable, Sendable, Equatable {
    public var glucoseCount: Int
    public var doseCount: Int
    public var carbCount: Int
    public var windowStart: Date
    public var windowEnd: Date

    public var daySummaries: [DaySummary]
    public var hourlyDeviation: [HourDeviation]
    /// Actual CGM values grouped by local clock hour.
    public var hourlyGlucose: [HourlyValueDistribution]?
    /// Insulin delivered per local day across the run's window. Absent from
    /// runs saved before it was added.
    public var dailyInsulin: DailyInsulinReport?
    /// The in-range limits used for `timeInRangePercent` (mg/dL). Absent from
    /// runs saved before they were configurable, which used 70–180.
    public var inRangeLow: Double?
    public var inRangeHigh: Double?

    /// The international consensus range, 70–180 mg/dL (3.9–10.0 mmol/L).
    public static let defaultInRange: ClosedRange<Double> = 70...180

    /// The in-range limits this run used (mg/dL).
    public var inRange: ClosedRange<Double> {
        guard let low = inRangeLow, let high = inRangeHigh, low < high else { return Self.defaultInRange }
        return low...high
    }

    /// Mean absolute deviation across the window (mg/dL) — the headline quality
    /// number. Lower is a closer fit to this same historical replay; it is an
    /// in-sample diagnostic, not evidence of future glucose outcomes.
    public var meanAbsDeviationBefore: Double
    public var meanAbsDeviationAfter: Double

    public var improvementPercent: Double {
        guard meanAbsDeviationBefore > 0 else { return 0 }
        return (meanAbsDeviationBefore - meanAbsDeviationAfter) / meanAbsDeviationBefore * 100
    }

    /// Hours flagged as running off under the settings recorded at the time.
    public var problemHours: [HourDeviation] { hourlyDeviation.filter(\.isProblem) }

    public init(
        glucoseCount: Int,
        doseCount: Int,
        carbCount: Int,
        windowStart: Date,
        windowEnd: Date,
        daySummaries: [DaySummary],
        hourlyDeviation: [HourDeviation],
        meanAbsDeviationBefore: Double,
        meanAbsDeviationAfter: Double,
        hourlyGlucose: [HourlyValueDistribution]? = nil,
        dailyInsulin: DailyInsulinReport? = nil,
        inRange: ClosedRange<Double>? = nil
    ) {
        self.glucoseCount = glucoseCount
        self.doseCount = doseCount
        self.carbCount = carbCount
        self.windowStart = windowStart
        self.windowEnd = windowEnd
        self.daySummaries = daySummaries
        self.hourlyDeviation = hourlyDeviation
        self.meanAbsDeviationBefore = meanAbsDeviationBefore
        self.meanAbsDeviationAfter = meanAbsDeviationAfter
        self.hourlyGlucose = hourlyGlucose
        self.dailyInsulin = dailyInsulin
        self.inRangeLow = inRange?.lowerBound
        self.inRangeHigh = inRange?.upperBound
    }
}

// Saved diagnostics are validated when decoded, like saved recommendations: a
// corrupt run fails to decode and is skipped instead of trapping when shown.

extension HourDeviation {
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.hour = try container.decodeHourOfDay(forKey: .hour)
        self.before = try container.decode(Double.self, forKey: .before)
        self.after = try container.decode(Double.self, forKey: .after)
        self.sampleCount = try container.decodeEvidenceIntervals(forKey: .sampleCount)
    }
}

extension HourlyValueDistribution {
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        // The glucose chart compares each hour with the next one.
        self.hour = try container.decodeHourOfDay(forKey: .hour)
        self.sampleCount = try container.decode(Int.self, forKey: .sampleCount)
        self.p10 = try container.decode(Double.self, forKey: .p10)
        self.p25 = try container.decode(Double.self, forKey: .p25)
        self.median = try container.decode(Double.self, forKey: .median)
        self.p75 = try container.decode(Double.self, forKey: .p75)
        self.p90 = try container.decode(Double.self, forKey: .p90)
    }
}

private extension KeyedDecodingContainer {
    /// Decodes a local clock hour, rejecting one outside the day.
    func decodeHourOfDay(forKey key: Key) throws -> Int {
        let hour = try decode(Int.self, forKey: key)
        guard (0..<24).contains(hour) else {
            throw DecodingError.dataCorruptedError(
                forKey: key,
                in: self,
                debugDescription: "Hour \(hour) is outside [0, 24)."
            )
        }
        return hour
    }
}
