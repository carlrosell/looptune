import Foundation

/// One time block in a tuned ISF or carb-ratio schedule.
public struct ScheduleTuningOutput: Sendable, Equatable {
    public var secondsSinceMidnight: Int
    public var tunedValue: Double
    public var pumpValue: Double
    /// True when this block had too little usable evidence to tune. Its value
    /// carries the current setting forward within the pump-relative caps for
    /// chained replay. `TuningRecommendation` never presents it (ADR 0011).
    public var untuned: Bool
    /// Usable ISF evidence in five-minute intervals, or logged meals, behind
    /// this block.
    public var evidenceCount: Int
    /// Chained day windows in which this block had no usable tuning evidence.
    public var daysMissing: Int

    public init(
        secondsSinceMidnight: Int,
        tunedValue: Double,
        pumpValue: Double,
        untuned: Bool,
        evidenceCount: Int = 0,
        daysMissing: Int = 0
    ) {
        self.secondsSinceMidnight = secondsSinceMidnight
        self.tunedValue = tunedValue
        self.pumpValue = pumpValue
        self.untuned = untuned
        self.evidenceCount = evidenceCount
        self.daysMissing = daysMissing
    }
}

/// The raw output of one tuning run, before guardrail clamping and presentation.
public struct TuningOutput: Sendable, Equatable {
    public enum ScheduledParameter: String, Sendable, Equatable {
        case sensitivity
        case carbRatio
    }

    public enum InitializationError: Error, Sendable, Equatable {
        case emptySchedule(ScheduledParameter)
        case missingMidnightEntry(ScheduledParameter, firstOffset: Int)
        case offsetOutOfRange(ScheduledParameter, offset: Int)
        case duplicateOffset(ScheduledParameter, offset: Int)
        case outOfOrderOffset(ScheduledParameter, previousOffset: Int, offset: Int)
    }

    /// A per-hour collection that must hold one entry for each local hour.
    public enum HourlyCollection: String, Sendable, Equatable, CaseIterable {
        case tunedBasal
        case pumpBasal
        case untunedBasal
        case basalSampleCount
        /// The chained tuner's `daysMissingByHour`, when supplied to
        /// `TuningRecommendation`.
        case daysMissing
    }

    /// A per-hour collection does not contain `expectedCount` entries.
    public struct HourlyCountError: Error, Sendable, Equatable {
        public static let expectedCount = 24

        public var collection: HourlyCollection
        public var count: Int

        public init(collection: HourlyCollection, count: Int) {
            self.collection = collection
            self.count = count
        }
    }

    // The hourly arrays hold 24 entries, indexed by local hour. The throwing
    // initializer checks them. The nonthrowing initializer and the public
    // properties cannot, so `TuningRecommendation.init(from:)` checks them again
    // before indexing and throws `HourlyCountError` instead of trapping.
    public var tunedBasalHourly: [Double]
    public var pumpBasalHourly: [Double]
    public var untunedBasalHours: [Bool]

    public var sensitivitySchedule: [ScheduleTuningOutput]
    public var carbRatioSchedule: [ScheduleTuningOutput]

    /// Duration-weighted daily averages retained for summaries and source
    /// compatibility with the original single-value tuner.
    public var tunedISF: Double { Self.timeWeightedAverage(sensitivitySchedule, keyPath: \.tunedValue) }
    public var pumpISF: Double { Self.timeWeightedAverage(sensitivitySchedule, keyPath: \.pumpValue) }
    public var tunedCarbRatio: Double { Self.timeWeightedAverage(carbRatioSchedule, keyPath: \.tunedValue) }
    public var pumpCarbRatio: Double { Self.timeWeightedAverage(carbRatioSchedule, keyPath: \.pumpValue) }

    /// Categorized evidence per category in five-minute intervals (for
    /// confidence reporting).
    public var categoryCounts: [DeviationCategory: Int]
    /// Total categorized evidence analyzed, in five-minute intervals.
    public var totalSamples: Int
    /// Basal-categorized evidence per local hour in five-minute intervals
    /// (data coverage, for charts).
    public var basalSampleCountByHour: [Int]

    public init(
        tunedBasalHourly: [Double],
        pumpBasalHourly: [Double],
        untunedBasalHours: [Bool],
        tunedISF: Double,
        pumpISF: Double,
        tunedCarbRatio: Double,
        pumpCarbRatio: Double,
        categoryCounts: [DeviationCategory: Int],
        totalSamples: Int,
        basalSampleCountByHour: [Int] = Array(repeating: 0, count: 24)
    ) {
        self.tunedBasalHourly = tunedBasalHourly
        self.pumpBasalHourly = pumpBasalHourly
        self.untunedBasalHours = untunedBasalHours
        self.sensitivitySchedule = [ScheduleTuningOutput(
            secondsSinceMidnight: 0,
            tunedValue: tunedISF,
            pumpValue: pumpISF,
            untuned: false
        )]
        self.carbRatioSchedule = [ScheduleTuningOutput(
            secondsSinceMidnight: 0,
            tunedValue: tunedCarbRatio,
            pumpValue: pumpCarbRatio,
            untuned: false
        )]
        self.categoryCounts = categoryCounts
        self.totalSamples = totalSamples
        self.basalSampleCountByHour = basalSampleCountByHour
    }

    public init(
        tunedBasalHourly: [Double],
        pumpBasalHourly: [Double],
        untunedBasalHours: [Bool],
        sensitivitySchedule: [ScheduleTuningOutput],
        carbRatioSchedule: [ScheduleTuningOutput],
        categoryCounts: [DeviationCategory: Int],
        totalSamples: Int,
        basalSampleCountByHour: [Int] = Array(repeating: 0, count: 24)
    ) throws {
        try Self.validate(
            sensitivitySchedule.map(\.secondsSinceMidnight),
            parameter: .sensitivity
        )
        try Self.validate(
            carbRatioSchedule.map(\.secondsSinceMidnight),
            parameter: .carbRatio
        )
        self.tunedBasalHourly = tunedBasalHourly
        self.pumpBasalHourly = pumpBasalHourly
        self.untunedBasalHours = untunedBasalHours
        self.sensitivitySchedule = sensitivitySchedule
        self.carbRatioSchedule = carbRatioSchedule
        self.categoryCounts = categoryCounts
        self.totalSamples = totalSamples
        self.basalSampleCountByHour = basalSampleCountByHour
        try validateHourlyCounts()
    }

    /// Checks this output's hourly arrays and, when supplied, a matching
    /// `daysMissingByHour`.
    func validateHourlyCounts(daysMissingByHour: [Int]? = nil) throws {
        var counts: [(HourlyCollection, Int)] = [
            (.tunedBasal, tunedBasalHourly.count),
            (.pumpBasal, pumpBasalHourly.count),
            (.untunedBasal, untunedBasalHours.count),
            (.basalSampleCount, basalSampleCountByHour.count),
        ]
        if let daysMissingByHour {
            counts.append((.daysMissing, daysMissingByHour.count))
        }
        for (collection, count) in counts where count != HourlyCountError.expectedCount {
            throw HourlyCountError(collection: collection, count: count)
        }
    }

    static func validate(
        _ offsets: [Int],
        parameter: ScheduledParameter
    ) throws {
        guard let first = offsets.first else {
            throw InitializationError.emptySchedule(parameter)
        }
        for offset in offsets where !(0..<86_400).contains(offset) {
            throw InitializationError.offsetOutOfRange(parameter, offset: offset)
        }
        guard first == 0 else {
            throw InitializationError.missingMidnightEntry(
                parameter,
                firstOffset: first
            )
        }
        for (previous, offset) in zip(offsets, offsets.dropFirst()) {
            guard offset != previous else {
                throw InitializationError.duplicateOffset(parameter, offset: offset)
            }
            guard offset > previous else {
                throw InitializationError.outOfOrderOffset(
                    parameter,
                    previousOffset: previous,
                    offset: offset
                )
            }
        }
    }

    public func tunedSensitivityDailySchedule() throws -> DailySchedule<Double> {
        try DailySchedule(entries: sensitivitySchedule.map {
            .init(secondsSinceMidnight: $0.secondsSinceMidnight, value: $0.tunedValue)
        })
    }

    public func tunedCarbRatioDailySchedule() throws -> DailySchedule<Double> {
        try DailySchedule(entries: carbRatioSchedule.map {
            .init(secondsSinceMidnight: $0.secondsSinceMidnight, value: $0.tunedValue)
        })
    }

    private static func timeWeightedAverage(
        _ schedule: [ScheduleTuningOutput],
        keyPath: KeyPath<ScheduleTuningOutput, Double>
    ) -> Double {
        guard !schedule.isEmpty else { return 0 }
        var total = 0.0
        for index in schedule.indices {
            let start = schedule[index].secondsSinceMidnight
            let end = index + 1 < schedule.count ? schedule[index + 1].secondsSinceMidnight : 86_400
            total += schedule[index][keyPath: keyPath] * Double(end - start)
        }
        return total / 86_400
    }
}

/// Orchestrates one tuning run: replay → categorize → tune basal/ISF/CR.
///
/// This performs a single pass over the supplied window. Multi-day chaining
/// (feeding each day's tuned profile into the next, with the pump profile fixed
/// as the cap baseline) is layered on top by `runDayChained` once daily windows
/// are produced.
public struct LoopTuner: Sendable {
    let caps: TuningCaps
    let options: CategorizerOptions
    /// Settings outside the scope keep `currentProfile`'s values.
    let scope: TuningScope
    /// Time blocks suggested for an all-day ISF or carb ratio.
    let blocks: ScheduleBlocks

    public init(
        caps: TuningCaps = TuningCaps(),
        options: CategorizerOptions = CategorizerOptions(),
        scope: TuningScope = .all,
        blocks: ScheduleBlocks = .meals
    ) {
        self.caps = caps
        self.options = options
        self.scope = scope
        self.blocks = blocks
    }

    /// Tune against a single window.
    ///
    /// - Parameters:
    ///   - currentProfile: the profile to adjust (equals `pumpProfile` on a
    ///     fresh run; the evolving profile when chaining days).
    ///   - pumpProfile: the fixed pump baseline used for all safety caps.
    ///   - doses: insulin delivered, for the carb ratio's meal periods.
    public func tune(
        deviations: [DeviationSample],
        carbs: [CarbRecord],
        doses: [DoseRecord] = [],
        currentProfile: TherapyProfile,
        pumpProfile: TherapyProfile,
        analysisStart: Date,
        analysisEnd: Date
    ) throws -> TuningOutput {
        let categorizer = Categorizer(profile: currentProfile, options: options)
        let categorized = categorizer.categorize(deviations)

        let currentISF = currentProfile.sensitivitySchedule.timeWeightedAverage()

        // Each pump-configured time block is tuned independently. A flat pump
        // profile gets the chosen suggestion blocks.
        let isfTuner = SensitivityTuner(caps: caps)
        let sensitivitySchedule = isfTuner.tuneSchedule(
            samples: categorized,
            currentSchedule: currentProfile.sensitivitySchedule,
            pumpSchedule: pumpProfile.sensitivitySchedule,
            timeZone: currentProfile.timeZone,
            blocks: blocks
        )

        let basalTuner = BasalTuner(timeZone: currentProfile.timeZone, caps: caps)
        let basalResult = basalTuner.tune(
            samples: categorized,
            currentHourly: currentProfile.basalSchedule.hourlyValues(),
            pumpHourly: pumpProfile.basalSchedule.hourlyValues(),
            isf: currentISF
        )

        let mealCarbs = carbs.filter { $0.date >= analysisStart && $0.date <= analysisEnd }
        let crTuner = CarbRatioTuner(caps: caps)
        // A flat carb-ratio profile receives the same suggestion blocks as
        // ISF. Existing schedules retain their configured times.
        let carbRatioSchedule = crTuner.tuneSchedule(
            samples: categorized,
            eligibleCarbs: mealCarbs,
            doses: doses,
            currentProfile: currentProfile,
            pumpSchedule: pumpProfile.carbRatioSchedule,
            blocks: blocks
        )

        // Evidence is measured in five-minute intervals of CGM time, not
        // readings, so a one-minute sensor does not count five times over.
        // Category counts are apportioned so they add up to `totalSamples`.
        var durations: [DeviationCategory: TimeInterval] = [:]
        for entry in categorized { durations[entry.category, default: 0] += entry.sample.duration }
        let categories = DeviationCategory.allCasesOrdered.filter { durations[$0] != nil }
        let apportioned = DeviationSample.fiveMinuteIntervals(apportioning: categories.map { durations[$0]! })
        let counts = Dictionary(uniqueKeysWithValues: zip(categories, apportioned))

        return try TuningOutput(
            tunedBasalHourly: basalResult.hourlyRates,
            pumpBasalHourly: pumpProfile.basalSchedule.hourlyValues(),
            untunedBasalHours: basalResult.untuned,
            sensitivitySchedule: sensitivitySchedule,
            carbRatioSchedule: carbRatioSchedule,
            categoryCounts: counts,
            totalSamples: DeviationSample.fiveMinuteIntervals(of: deviations),
            basalSampleCountByHour: basalResult.sampleCounts
        ).holding(outside: scope, at: currentProfile)
    }
}
