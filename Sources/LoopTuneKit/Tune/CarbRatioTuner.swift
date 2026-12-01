import Foundation

/// One meal period in oref0's carb-ratio sense: from the first sample with
/// carbs on board until carbs are gone **and** net insulin on board has fallen
/// below half the scheduled basal rate. Meals that stack inside it are
/// treated together.
public struct MealPeriod: Sendable, Equatable {
    public var start: Date
    public var end: Date
    /// Glucose at the start and end (mg/dL).
    public var startGlucose: Double
    public var endGlucose: Double
    /// Net insulin on board at the start (U, relative to scheduled basal).
    public var startInsulinOnBoard: Double

    public init(start: Date, end: Date, startGlucose: Double, endGlucose: Double, startInsulinOnBoard: Double) {
        self.start = start
        self.end = end
        self.startGlucose = startGlucose
        self.endGlucose = endGlucose
        self.startInsulinOnBoard = startInsulinOnBoard
    }
}

/// Tunes the carb ratio from whole meal periods, following oref0 autotune
/// (`autotune-prep/categorize.js` CR periods, `autotune/index.js` totalCR).
///
/// For each period the insulin the meal actually needed is
/// `IOB at start + net insulin delivered + (end BG − start BG) ÷ ISF`:
/// everything Loop gave, plus whatever would still have been needed to bring
/// glucose back to where it started. The full ratio is
/// `Σ carbs ÷ Σ needed insulin`. If glucose stays high for hours and Loop has
/// to add insulin after the meal bolus, that extra insulin counts, so the
/// ratio moves down. It uses the ISF that was replayed, not a tuned one, so
/// it does not move just because the ISF suggestion moves.
public struct CarbRatioTuner: Sendable {
    let caps: TuningCaps
    /// Loop guardrail bounds for CR (g/U): absolute 2…150.
    let absoluteMinCR: Double
    let absoluteMaxCR: Double

    /// oref0 ignores periods shorter than an hour.
    static let minimumPeriod: TimeInterval = 3600
    /// A carb entry belongs to a period that starts up to this long after it
    /// (the first replay interval with carbs on board follows the entry).
    static let entryLead: TimeInterval = 15 * 60
    /// A CGM gap longer than this ends an open period without a result.
    static let maximumGap: TimeInterval = 20 * 60

    public init(caps: TuningCaps = TuningCaps(), absoluteMinCR: Double = 2, absoluteMaxCR: Double = 150) {
        self.caps = caps
        self.absoluteMinCR = absoluteMinCR
        self.absoluteMaxCR = absoluteMaxCR
    }

    /// Split replay samples into meal periods. A period still open at the end
    /// of the samples, or interrupted by a gap, has no end glucose and is
    /// dropped, as are periods shorter than an hour.
    public static func mealPeriods(
        samples: [DeviationSample],
        basalSchedule: DailySchedule<Double>,
        timeZone: TimeZone
    ) -> [MealPeriod] {
        var periods: [MealPeriod] = []
        var open: DeviationSample?
        var previous: DeviationSample?
        for sample in samples.sorted(by: { $0.date < $1.date }) {
            if let previous, sample.date.timeIntervalSince(previous.date) > maximumGap {
                open = nil
            }
            previous = sample
            guard sample.carbsOnBoard > 0 || open != nil else { continue }
            guard let start = open else {
                open = sample
                continue
            }
            let basal = basalSchedule.value(at: sample.date, timeZone: timeZone)
            if sample.carbsOnBoard > 0 || sample.insulinOnBoard > basal / 2 { continue }
            if sample.date.timeIntervalSince(start.date) >= minimumPeriod {
                periods.append(MealPeriod(
                    start: start.date,
                    end: sample.date,
                    startGlucose: start.glucose,
                    endGlucose: sample.glucose,
                    startInsulinOnBoard: start.insulinOnBoard
                ))
            }
            open = nil
        }
        return periods
    }

    /// Insulin delivered in `[start, end)` beyond the scheduled basal (U):
    /// boluses, plus temp basals and suspends netted against the schedule.
    public static func netInsulin(
        doses: [DoseRecord],
        from start: Date,
        to end: Date,
        basalSchedule: DailySchedule<Double>,
        timeZone: TimeZone
    ) -> Double {
        var units = 0.0
        for dose in doses {
            switch dose.kind {
            case .bolus(let amount):
                if dose.startDate >= start && dose.startDate < end { units += amount }
            case .tempBasal, .suspend:
                let segmentStart = max(dose.startDate, start)
                let segmentEnd = min(dose.endDate, end)
                guard segmentEnd > segmentStart else { continue }
                var rate = 0.0
                if case .tempBasal(let unitsPerHour) = dose.kind { rate = unitsPerHour }
                for block in basalSchedule.expand(from: segmentStart, to: segmentEnd, timeZone: timeZone) {
                    units += (rate - block.value) * block.endDate.timeIntervalSince(block.startDate) / 3600
                }
            }
        }
        return units
    }

    /// Insulin the period needed: IOB at start + net delivered + the
    /// correction still needed (or excess given) at the end.
    static func neededInsulin(for period: MealPeriod, netDelivered: Double, isf: Double) -> Double {
        period.startInsulinOnBoard + netDelivered + (period.endGlucose - period.startGlucose) / isf
    }

    /// oref0's safety cap (0.7×–1.2× pump, inside Loop's absolute bounds) and
    /// 20% step from the current ratio.
    func stepped(fullNewCR: Double, currentCR: Double, pumpCR: Double) -> Double {
        let (minCR, maxCR) = limits(pumpCR: pumpCR)
        let cappedFull = TuningMath.clamp(fullNewCR, minCR, maxCR)
        let newCR = (1 - caps.stepFraction) * currentCR + caps.stepFraction * cappedFull
        return (TuningMath.clamp(newCR, minCR, maxCR) * 1000).rounded() / 1000
    }

    /// Without usable evidence the current value carries forward. It may come
    /// from a historical profile outside the limits anchored to the pump, so
    /// cap it like a tuned value. An unusable current value falls back to the
    /// pump baseline.
    func untunedValue(currentCR: Double, pumpCR: Double) -> Double {
        guard pumpCR.isFinite, pumpCR > 0 else {
            // Without a usable pump baseline there is no relative limit to apply.
            return currentCR
        }
        let (minCR, maxCR) = limits(pumpCR: pumpCR)
        let value = currentCR.isFinite && currentCR > 0 ? currentCR : pumpCR
        return TuningMath.clamp(value, minCR, maxCR)
    }

    private func limits(pumpCR: Double) -> (lower: Double, upper: Double) {
        (max(absoluteMinCR, pumpCR * caps.autotuneMin), min(absoluteMaxCR, pumpCR * caps.autotuneMax))
    }
}
