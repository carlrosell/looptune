import Testing
import Foundation
@testable import LoopTuneKit

@Suite("TuningMath")
struct TuningMathTests {
    @Test("median matches oref0's percentile (index = n·p)")
    func median() {
        // oref0's percentile: index = n·p. For [1,2,3], p=0.5 → index 1.5 → 2.5.
        #expect(TuningMath.median([3, 1, 2]) == 2.5)
        // For [1,2,3,4], index = 2 → arr[2] = 3.
        #expect(TuningMath.median([1, 2, 3, 4]) == 3.0)
        #expect(TuningMath.median([5]) == 5)
    }

    @Test("percentile interpolates linearly (oref0 semantics)")
    func percentile() {
        let sorted = [0.0, 10.0, 20.0, 30.0]
        #expect(TuningMath.percentile(sorted, 0.0) == 0)
        // index = 4·0.5 = 2 → arr[2] = 20.
        #expect(TuningMath.percentile(sorted, 0.5) == 20)
        // index = 4·0.25 = 1 → arr[1] = 10.
        #expect(TuningMath.percentile(sorted, 0.25) == 10)
    }

    @Test("clamp bounds values")
    func clamp() {
        #expect(TuningMath.clamp(5, 0, 10) == 5)
        #expect(TuningMath.clamp(-1, 0, 10) == 0)
        #expect(TuningMath.clamp(11, 0, 10) == 10)
    }
}

@Suite("Schedule helpers")
struct ScheduleHelperTests {
    @Test("hourly values sample each hour")
    func hourly() throws {
        let schedule = try DailySchedule(entries: [
            .init(secondsSinceMidnight: 0, value: 0.8),
            .init(secondsSinceMidnight: 6 * 3600, value: 1.0),
        ])
        let hourly = schedule.hourlyValues()
        #expect(hourly.count == 24)
        #expect(hourly[0] == 0.8)
        #expect(hourly[5] == 0.8)
        #expect(hourly[6] == 1.0)
        #expect(hourly[23] == 1.0)
    }

    @Test("time-weighted average weights by duration")
    func weightedAverage() throws {
        // 0.8 for 6h, then 1.0 for 18h.
        let schedule = try DailySchedule(entries: [
            .init(secondsSinceMidnight: 0, value: 0.8),
            .init(secondsSinceMidnight: 6 * 3600, value: 1.0),
        ])
        let expected = (0.8 * 6 + 1.0 * 18) / 24
        #expect(abs(schedule.timeWeightedAverage() - expected) < 1e-9)
    }

    @Test("schedule tuning output rejects invalid public schedules without trapping")
    func tuningOutputValidation() throws {
        let midnight = ScheduleTuningOutput(
            secondsSinceMidnight: 0,
            tunedValue: 10,
            pumpValue: 10,
            untuned: false
        )
        let late = ScheduleTuningOutput(
            secondsSinceMidnight: 60,
            tunedValue: 10,
            pumpValue: 10,
            untuned: false
        )
        let later = ScheduleTuningOutput(
            secondsSinceMidnight: 120,
            tunedValue: 10,
            pumpValue: 10,
            untuned: false
        )
        let outOfRange = ScheduleTuningOutput(
            secondsSinceMidnight: 86_400,
            tunedValue: 10,
            pumpValue: 10,
            untuned: false
        )
        let basal = Array(repeating: 1.0, count: 24)
        let untuned = Array(repeating: false, count: 24)

        #expect(throws: TuningOutput.InitializationError.emptySchedule(.sensitivity)) {
            try TuningOutput(
                tunedBasalHourly: basal,
                pumpBasalHourly: basal,
                untunedBasalHours: untuned,
                sensitivitySchedule: [],
                carbRatioSchedule: [midnight],
                categoryCounts: [:],
                totalSamples: 0
            )
        }
        #expect(throws: TuningOutput.InitializationError.missingMidnightEntry(.carbRatio, firstOffset: 60)) {
            try TuningOutput(
                tunedBasalHourly: basal,
                pumpBasalHourly: basal,
                untunedBasalHours: untuned,
                sensitivitySchedule: [midnight],
                carbRatioSchedule: [late],
                categoryCounts: [:],
                totalSamples: 0
            )
        }
        #expect(throws: TuningOutput.InitializationError.offsetOutOfRange(.sensitivity, offset: 86_400)) {
            try TuningOutput(
                tunedBasalHourly: basal,
                pumpBasalHourly: basal,
                untunedBasalHours: untuned,
                sensitivitySchedule: [midnight, outOfRange],
                carbRatioSchedule: [midnight],
                categoryCounts: [:],
                totalSamples: 0
            )
        }
        #expect(throws: TuningOutput.InitializationError.duplicateOffset(.carbRatio, offset: 0)) {
            try TuningOutput(
                tunedBasalHourly: basal,
                pumpBasalHourly: basal,
                untunedBasalHours: untuned,
                sensitivitySchedule: [midnight],
                carbRatioSchedule: [midnight, midnight],
                categoryCounts: [:],
                totalSamples: 0
            )
        }
        #expect(throws: TuningOutput.InitializationError.outOfOrderOffset(
            .sensitivity,
            previousOffset: 120,
            offset: 60
        )) {
            try TuningOutput(
                tunedBasalHourly: basal,
                pumpBasalHourly: basal,
                untunedBasalHours: untuned,
                sensitivitySchedule: [midnight, later, late],
                carbRatioSchedule: [midnight],
                categoryCounts: [:],
                totalSamples: 0
            )
        }
        _ = try TuningOutput(
            tunedBasalHourly: basal,
            pumpBasalHourly: basal,
            untunedBasalHours: untuned,
            sensitivitySchedule: [midnight],
            carbRatioSchedule: [midnight],
            categoryCounts: [:],
            totalSamples: 0
        )
    }
}

@Suite("Tuners")
struct TunerTests {
    private let base = Date(timeIntervalSince1970: 1_700_000_000)

    private func sample(_ offsetMinutes: Double, deviation: Double, bgi: Double = -1, iob: Double = 0, cob: Double = 0, glucose: Double = 150, avgDelta: Double = 0) -> DeviationSample {
        DeviationSample(
            date: base.addingTimeInterval(offsetMinutes * 60),
            glucose: glucose,
            averageDelta: avgDelta,
            insulinEffect: bgi,
            deviation: deviation,
            insulinOnBoard: iob,
            carbsOnBoard: cob
        )
    }

    @Test("ISF tuner leaves ISF unchanged below the data-point minimum")
    func isfMinData() {
        let tuner = SensitivityTuner()
        let samples = (0..<5).map { CategorizedSample(sample: sample(Double($0) * 5, deviation: 2), category: .isf, scheduledBasal: 1, scheduledISF: 50) }
        #expect(tuner.tune(samples: samples, currentISF: 50, pumpISF: 50) == 50)
    }

    @Test("ISF tuner lowers ISF when deviations are consistently positive")
    func isfLowersOnPositiveDeviations() {
        let tuner = SensitivityTuner()
        // A mild positive deviation vs a larger insulin effect keeps the ratio
        // in (0, 1): 1 + 1/(-4) = 0.75 → ISF moves down.
        let samples = (0..<20).map { CategorizedSample(sample: sample(Double($0) * 5, deviation: 1, bgi: -4), category: .isf, scheduledBasal: 1, scheduledISF: 50) }
        let newISF = tuner.tune(samples: samples, currentISF: 50, pumpISF: 50)
        #expect(newISF < 50)
        // Respects the inverted lower cap (pumpISF / autotuneMax).
        #expect(newISF >= 50 / 1.2)
    }

    @Test("ISF tuner keeps ISF unchanged when the computed value goes negative")
    func isfGuardsNegative() {
        let tuner = SensitivityTuner()
        // deviation magnitude exceeds BGI → ratio negative → keep current ISF.
        let samples = (0..<20).map { CategorizedSample(sample: sample(Double($0) * 5, deviation: 3, bgi: -2), category: .isf, scheduledBasal: 1, scheduledISF: 50) }
        #expect(tuner.tune(samples: samples, currentISF: 50, pumpISF: 50) == 50)
    }

    @Test("ISF minimum counts only finite samples with a nonzero insulin effect")
    func isfMinimumUsesUsableRatios() {
        let tuner = SensitivityTuner()
        var samples = (0..<9).map {
            CategorizedSample(
                sample: sample(Double($0) * 5, deviation: 1, bgi: 0),
                category: .isf,
                scheduledBasal: 1,
                scheduledISF: 50
            )
        }
        samples.append(CategorizedSample(
            sample: sample(45, deviation: 1, bgi: -4),
            category: .isf,
            scheduledBasal: 1,
            scheduledISF: 50
        ))
        #expect(tuner.tune(samples: samples, currentISF: 50, pumpISF: 50) == 50)
    }

    @Test("ISF schedule tunes configured time blocks independently")
    func isfScheduleByTimeOfDay() throws {
        let utc = TimeZone(identifier: "UTC")!
        let midnight = Date(timeIntervalSince1970: 1_699_833_600)
        let schedule = try DailySchedule(entries: [
            .init(secondsSinceMidnight: 0, value: 50.0),
            .init(secondsSinceMidnight: 8 * 3600, value: 60.0),
            .init(secondsSinceMidnight: 16 * 3600, value: 70.0),
        ])

        func entries(hour: Int, count: Int, deviation: Double, isf: Double) -> [CategorizedSample] {
            (0..<count).map { index in
                let datum = DeviationSample(
                    date: midnight.addingTimeInterval(Double(hour * 3600 + index * 300)),
                    glucose: 150,
                    averageDelta: 0,
                    insulinEffect: -4,
                    deviation: deviation,
                    insulinOnBoard: 1,
                    carbsOnBoard: 0
                )
                return CategorizedSample(
                    sample: datum,
                    category: .isf,
                    scheduledBasal: 1,
                    scheduledISF: isf
                )
            }
        }

        let samples = entries(hour: 1, count: 10, deviation: 1, isf: 50)
            + entries(hour: 10, count: 10, deviation: -1, isf: 60)
            + entries(hour: 18, count: 9, deviation: 1, isf: 70)
        let result = SensitivityTuner().tuneSchedule(
            samples: samples,
            currentSchedule: schedule,
            pumpSchedule: schedule,
            timeZone: utc
        )

        #expect(result.map(\.secondsSinceMidnight) == [0, 8 * 3600, 16 * 3600])
        #expect(result[0].tunedValue < 50)
        #expect(result[1].tunedValue > 60)
        #expect(result[2].tunedValue == 70)
        #expect(result.map(\.evidenceCount) == [10, 10, 9])
        #expect(result.map(\.untuned) == [false, false, true])
    }

    @Test("flat ISF profile receives conservative time-of-day suggestions")
    func flatISFProfileSuggestsTimeBlocks() throws {
        let utc = TimeZone(identifier: "UTC")!
        let midnight = Date(timeIntervalSince1970: 1_699_833_600)
        let schedule = try DailySchedule(entries: [
            .init(secondsSinceMidnight: 0, value: 50.0),
        ])

        func entries(hour: Int, count: Int, deviation: Double) -> [CategorizedSample] {
            (0..<count).map { index in
                let datum = DeviationSample(
                    date: midnight.addingTimeInterval(Double(hour * 3_600 + index * 300)),
                    glucose: 150,
                    averageDelta: 0,
                    insulinEffect: -4,
                    deviation: deviation,
                    insulinOnBoard: 1,
                    carbsOnBoard: 0
                )
                return CategorizedSample(
                    sample: datum,
                    category: .isf,
                    scheduledBasal: 1,
                    scheduledISF: 50
                )
            }
        }

        let samples = entries(hour: 1, count: 10, deviation: 1)
            + entries(hour: 7, count: 10, deviation: -1)
            + entries(hour: 13, count: 9, deviation: 1)
            + entries(hour: 19, count: 10, deviation: 0)
        let result = SensitivityTuner().tuneSchedule(
            samples: samples,
            currentSchedule: schedule,
            pumpSchedule: schedule,
            timeZone: utc,
            blocks: .sixHours
        )

        #expect(result.map(\.secondsSinceMidnight) == [0, 6 * 3_600, 12 * 3_600, 18 * 3_600])
        #expect(result[0].tunedValue < 50)
        #expect(result[1].tunedValue > 50)
        #expect(result[2].tunedValue == 50)
        #expect(result[3].tunedValue == 50)
        #expect(result.map(\.evidenceCount) == [10, 10, 9, 10])
        #expect(result.map(\.untuned) == [false, false, true, false])
        #expect(result.allSatisfy { $0.pumpValue == 50 })

        // Meal blocks: 01:00 and 15:00 both fall in the 14–06 block, so five
        // samples each add up to the ten a block needs.
        let pooled = SensitivityTuner().tuneSchedule(
            samples: entries(hour: 1, count: 5, deviation: 1) + entries(hour: 15, count: 5, deviation: 1),
            currentSchedule: schedule,
            pumpSchedule: schedule,
            timeZone: utc,
            blocks: .meals
        )
        #expect(pooled.map(\.secondsSinceMidnight) == [0, 6 * 3_600, 10 * 3_600, 14 * 3_600])
        #expect(pooled.map(\.evidenceCount) == [10, 0, 0, 10])
        #expect(pooled.map(\.untuned) == [false, true, true, false])
        #expect(pooled[0].tunedValue == pooled[3].tunedValue && pooled[0].tunedValue < 50)
    }

    @Test("basal tuner raises prior hours when deviations are positive")
    func basalRaisesPriorHours() {
        // All deviations at hour 12 (UTC), positive → basal at hours 9,10,11 rise.
        let tuner = BasalTuner(timeZone: TimeZone(identifier: "UTC")!)
        let noon = Date(timeIntervalSince1970: 1_700_000_000)
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "UTC")!
        let noonExact = cal.date(bySettingHour: 12, minute: 0, second: 0, of: noon)!
        let samples = (0..<6).map { i -> CategorizedSample in
            let s = DeviationSample(date: noonExact.addingTimeInterval(Double(i) * 300), glucose: 150, averageDelta: 2, insulinEffect: -1, deviation: 6, insulinOnBoard: 0, carbsOnBoard: 0)
            return CategorizedSample(sample: s, category: .basal, scheduledBasal: 1, scheduledISF: 50)
        }
        let current = Array(repeating: 1.0, count: 24)
        let result = tuner.tune(samples: samples, currentHourly: current, pumpHourly: current, isf: 50)
        #expect(result.hourlyRates[11] > 1.0)
        #expect(result.hourlyRates[10] > 1.0)
        #expect(result.hourlyRates[9] > 1.0)
        // Capped at pump * 1.2.
        #expect(result.hourlyRates.allSatisfy { $0 <= 1.2 + 1e-9 })
        // Noon evidence adjusts the three preceding basal hours, so coverage
        // must be attached to those hours rather than to 12:00.
        #expect(result.sampleCounts[9] == 6)
        #expect(result.sampleCounts[10] == 6)
        #expect(result.sampleCounts[11] == 6)
        #expect(result.sampleCounts[12] == 0)
    }

    @Test("basal smoothing cannot restore rates outside current pump-relative caps")
    func basalCapsAfterSmoothing() {
        let tuner = BasalTuner(timeZone: TimeZone(identifier: "UTC")!)
        let result = tuner.tune(
            samples: [],
            currentHourly: Array(repeating: 10.0, count: 24),
            pumpHourly: Array(repeating: 1.0, count: 24),
            isf: 50
        )
        #expect(result.hourlyRates.allSatisfy { $0 == 1.2 })
        #expect(result.untuned.allSatisfy { $0 })
    }

    // MARK: - Carb ratio (oref0 meal periods)

    private static let crMidnight = Date(timeIntervalSince1970: 1_699_833_600)

    private func crProfile(carbRatio: DailySchedule<Double>) throws -> TherapyProfile {
        TherapyProfile(
            basalSchedule: try DailySchedule(entries: [.init(secondsSinceMidnight: 0, value: 1.0)]),
            sensitivitySchedule: try DailySchedule(entries: [.init(secondsSinceMidnight: 0, value: 50.0)]),
            carbRatioSchedule: carbRatio,
            targetSchedule: try DailySchedule(entries: [.init(secondsSinceMidnight: 0, value: 100.0...110.0)]),
            timeZone: TimeZone(identifier: "UTC")!,
            glucoseUnit: .milligramsPerDeciliter
        )
    }

    /// Five-minute samples for one meal: carbs on board for `cobMinutes`,
    /// then insulin on board above half the 1 U/h basal for `tailMinutes`,
    /// then one sample that ends the period at `endGlucose`.
    private func mealSamples(
        startHour: Double,
        cobMinutes: Int = 120,
        tailMinutes: Int = 60,
        startGlucose: Double = 100,
        endGlucose: Double,
        startIOB: Double = 0
    ) -> [CategorizedSample] {
        let start = Self.crMidnight.addingTimeInterval(startHour * 3600)
        var samples: [CategorizedSample] = []
        let steps = (cobMinutes + tailMinutes) / 5
        for step in 0...steps {
            let minute = step * 5
            let isEnd = step == steps
            samples.append(CategorizedSample(
                sample: DeviationSample(
                    date: start.addingTimeInterval(Double(minute * 60)),
                    glucose: isEnd ? endGlucose : (step == 0 ? startGlucose : 150),
                    averageDelta: 0,
                    insulinEffect: -1,
                    deviation: 0,
                    insulinOnBoard: isEnd ? 0 : (step == 0 ? startIOB : 2),
                    carbsOnBoard: minute < cobMinutes ? 20 : 0
                ),
                category: .csf,
                scheduledBasal: 1,
                scheduledISF: 50,
                mealCarbs: 0
            ))
        }
        return samples
    }

    @Test("meal periods run until carbs are gone and insulin on board is low")
    func mealPeriodBoundaries() throws {
        let samples = mealSamples(startHour: 8, endGlucose: 120).map(\.sample)
        let basal = try DailySchedule(entries: [.init(secondsSinceMidnight: 0, value: 1.0)])
        let periods = CarbRatioTuner.mealPeriods(samples: samples, basalSchedule: basal, timeZone: TimeZone(identifier: "UTC")!)
        #expect(periods.count == 1)
        #expect(periods[0].start == Self.crMidnight.addingTimeInterval(8 * 3600))
        #expect(periods[0].end == Self.crMidnight.addingTimeInterval(11 * 3600))
        #expect(periods[0].startGlucose == 100)
        #expect(periods[0].endGlucose == 120)

        // Under an hour, or cut by a CGM gap, gives no period.
        let short = mealSamples(startHour: 8, cobMinutes: 30, tailMinutes: 20, endGlucose: 120).map(\.sample)
        #expect(CarbRatioTuner.mealPeriods(samples: short, basalSchedule: basal, timeZone: TimeZone(identifier: "UTC")!).isEmpty)
        var gapped = samples
        gapped.removeSubrange(20..<30)
        #expect(CarbRatioTuner.mealPeriods(samples: gapped, basalSchedule: basal, timeZone: TimeZone(identifier: "UTC")!).isEmpty)
    }

    @Test("net insulin counts boluses and temp basals against the schedule")
    func netInsulinAgainstSchedule() throws {
        let start = Self.crMidnight
        let basal = try DailySchedule(entries: [.init(secondsSinceMidnight: 0, value: 1.0)])
        let doses = [
            DoseRecord(kind: .bolus(units: 3), startDate: start.addingTimeInterval(600), endDate: start.addingTimeInterval(600)),
            DoseRecord(kind: .tempBasal(unitsPerHour: 3), startDate: start.addingTimeInterval(3600), endDate: start.addingTimeInterval(7200)),
            DoseRecord(kind: .suspend, startDate: start.addingTimeInterval(7200), endDate: start.addingTimeInterval(9000)),
            // Outside the period: ignored.
            DoseRecord(kind: .bolus(units: 9), startDate: start.addingTimeInterval(-60), endDate: start.addingTimeInterval(-60)),
        ]
        let units = CarbRatioTuner.netInsulin(
            doses: doses, from: start, to: start.addingTimeInterval(4 * 3600),
            basalSchedule: basal, timeZone: TimeZone(identifier: "UTC")!
        )
        // 3 U bolus + 1 h at +2 U/h − 0.5 h suspended at 1 U/h.
        #expect(abs(units - 4.5) < 1e-9)
    }

    @Test("ending above the starting glucose lowers the carb ratio, ending below raises it")
    func carbRatioFollowsMealOutcome() throws {
        let carbRatio = try DailySchedule(entries: [.init(secondsSinceMidnight: 0, value: 10.0)])
        let profile = try crProfile(carbRatio: carbRatio)
        let meal = CarbRecord(date: Self.crMidnight.addingTimeInterval(8 * 3600 - 300), grams: 50)
        // The pump ratio's 5 U bolus.
        let bolus = DoseRecord(kind: .bolus(units: 5), startDate: meal.date, endDate: meal.date)

        func tune(endGlucose: Double) -> ScheduleTuningOutput {
            CarbRatioTuner().tuneSchedule(
                samples: mealSamples(startHour: 8, endGlucose: endGlucose, startIOB: 5),
                eligibleCarbs: [meal],
                doses: [bolus],
                currentProfile: profile,
                pumpSchedule: carbRatio
            )[1]
        }

        // Back where it started: 50 g / 5 U, unchanged.
        #expect(tune(endGlucose: 100).tunedValue == 10)
        // 100 mg/dL higher at the end needed 2 U more: 50 / 7 ≈ 7.1 → capped
        // at 0.7 × 10, then a 20% step.
        let high = tune(endGlucose: 200)
        #expect(high.tunedValue < 10)
        #expect(abs(high.tunedValue - (0.8 * 10 + 0.2 * 7.143)) < 0.01)
        #expect(high.evidenceCount == 1)
        // 50 mg/dL lower needed 1 U less: 50 / 4 = 12.5 → capped at 12.
        #expect(tune(endGlucose: 50).tunedValue > 10)
    }

    @Test("carb ratio blocks use the time of the period's first meal")
    func carbRatioScheduleByMealTime() throws {
        let carbRatio = try DailySchedule(entries: [
            .init(secondsSinceMidnight: 0, value: 10.0),
            .init(secondsSinceMidnight: 12 * 3600, value: 12.0),
        ])
        let profile = try crProfile(carbRatio: carbRatio)
        let breakfast = CarbRecord(date: Self.crMidnight.addingTimeInterval(8 * 3600), grams: 50)
        let dinner = CarbRecord(date: Self.crMidnight.addingTimeInterval(18 * 3600), grams: 60)
        let result = CarbRatioTuner().tuneSchedule(
            samples: mealSamples(startHour: 8, endGlucose: 200) + mealSamples(startHour: 18, endGlucose: 100),
            eligibleCarbs: [breakfast, dinner],
            doses: [
                DoseRecord(kind: .bolus(units: 5), startDate: breakfast.date, endDate: breakfast.date),
                DoseRecord(kind: .bolus(units: 5), startDate: dinner.date, endDate: dinner.date),
            ],
            currentProfile: profile,
            pumpSchedule: carbRatio
        )
        #expect(result.map(\.secondsSinceMidnight) == [0, 12 * 3600])
        #expect(result[0].tunedValue < 10)
        #expect(result[1].tunedValue == 12)
        #expect(result.map(\.evidenceCount) == [1, 1])
    }

    @Test("carb ratio stays unchanged without a complete meal period")
    func carbRatioUnchangedWithoutMeals() throws {
        let carbRatio = try DailySchedule(entries: [.init(secondsSinceMidnight: 0, value: 10.0)])
        let result = CarbRatioTuner().tuneSchedule(
            samples: [],
            eligibleCarbs: [CarbRecord(date: Self.crMidnight, grams: 40)],
            doses: [],
            currentProfile: try crProfile(carbRatio: carbRatio),
            pumpSchedule: carbRatio
        )
        #expect(result.count == ScheduleBlocks.meals.offsets.count)
        #expect(result.allSatisfy { $0.untuned && $0.tunedValue == 10 })
    }

    @Test("custom blocks are sorted, deduplicated and wrap past midnight")
    func scheduleBlocksLayout() throws {
        let meals = ScheduleBlocks(startHours: [14, 6, 10, 6, 25])
        #expect(meals == .meals)
        #expect(meals.offsets == [0, 6 * 3600, 10 * 3600, 14 * 3600])
        #expect(meals.blockIndices == [3, 1, 2, 3])
        #expect(ScheduleBlocks.every(8).offsets == [0, 8 * 3600, 16 * 3600])
        #expect(ScheduleBlocks.every(8).blockIndices == [0, 1, 2])
        #expect(ScheduleBlocks(startHours: []).offsets == [0])
        #expect(ScheduleBlocks(startHours: [7]).offsets == [0])
        #expect(ScheduleBlocks(parsing: "6, 10,14") == .meals)
        #expect(ScheduleBlocks(parsing: "six-hours") == .sixHours)
        #expect(ScheduleBlocks(parsing: "6,x") == nil)
        #expect(ScheduleBlocks(parsing: "24") == nil)
        #expect(ScheduleBlocks(parsing: ScheduleBlocks.meals.description) == .meals)
    }

    @Test("all-day carb ratio gets breakfast, lunch and rest-of-day blocks")
    func flatCarbRatioMealBlocks() throws {
        let carbRatio = try DailySchedule(entries: [.init(secondsSinceMidnight: 0, value: 10.0)])
        let breakfast = CarbRecord(date: Self.crMidnight.addingTimeInterval(7 * 3600), grams: 50)
        let dinner = CarbRecord(date: Self.crMidnight.addingTimeInterval(18 * 3600), grams: 50)
        let result = CarbRatioTuner().tuneSchedule(
            samples: mealSamples(startHour: 7, endGlucose: 200) + mealSamples(startHour: 18, endGlucose: 100),
            eligibleCarbs: [breakfast, dinner],
            doses: [
                DoseRecord(kind: .bolus(units: 5), startDate: breakfast.date, endDate: breakfast.date),
                DoseRecord(kind: .bolus(units: 5), startDate: dinner.date, endDate: dinner.date),
            ],
            currentProfile: try crProfile(carbRatio: carbRatio),
            pumpSchedule: carbRatio
        )
        #expect(result.map(\.secondsSinceMidnight) == [0, 6 * 3600, 10 * 3600, 14 * 3600])
        #expect(result[1].tunedValue < 10)
        #expect(result[2].untuned && result[2].tunedValue == 10)
        // Dinner at 18:00 tunes the 14–06 block, entered at both 00:00 and 14:00.
        for entry in [result[0], result[3]] {
            #expect(entry.tunedValue == 10 && entry.evidenceCount == 1 && !entry.untuned)
        }
    }
}

@Suite("Categorizer")
struct CategorizerTests {
    private let base = Date(timeIntervalSince1970: 1_700_000_000)

    private func profile() throws -> TherapyProfile {
        TherapyProfile(
            basalSchedule: try DailySchedule(entries: [.init(secondsSinceMidnight: 0, value: 1.0)]),
            sensitivitySchedule: try DailySchedule(entries: [.init(secondsSinceMidnight: 0, value: 50)]),
            carbRatioSchedule: try DailySchedule(entries: [.init(secondsSinceMidnight: 0, value: 10)]),
            targetSchedule: try DailySchedule(entries: [.init(secondsSinceMidnight: 0, value: 100...110)]),
            timeZone: TimeZone(identifier: "UTC")!,
            glucoseUnit: .milligramsPerDeciliter
        )
    }

    private func sample(_ i: Int, deviation: Double, bgi: Double = -1, iob: Double = 0, cob: Double = 0) -> DeviationSample {
        DeviationSample(date: base.addingTimeInterval(Double(i) * 300), glucose: 150, averageDelta: deviation, insulinEffect: bgi, deviation: deviation, insulinOnBoard: iob, carbsOnBoard: cob)
    }

    @Test("carbs-on-board makes a datum CSF")
    func csfWhenCOB() throws {
        let categorizer = Categorizer(profile: try profile())
        let result = categorizer.categorize([sample(0, deviation: 4, cob: 20)])
        #expect(result[0].category == .csf)
    }

    @Test("high deviation with UAM-as-basal folds into basal")
    func uamFoldsToBasal() throws {
        let categorizer = Categorizer(profile: try profile(), options: CategorizerOptions(categorizeUAMAsBasal: true))
        // deviation > 6 → UAM → reassigned to basal.
        let result = categorizer.categorize([sample(0, deviation: 10)])
        #expect(result[0].category == .basal)
    }

    @Test("absorbing state resets across a data gap")
    func stateResetsAcrossGap() throws {
        let categorizer = Categorizer(profile: try profile())
        // First a meal datum (COB>0) → CSF and sets absorbing; then, after a
        // >20-min gap, a datum with no COB and low deviation must NOT stay CSF.
        let meal = sample(0, deviation: 4, iob: 1.0, cob: 20)
        let afterGap = DeviationSample(
            date: base.addingTimeInterval(40 * 60), // 40-min gap
            glucose: 120, averageDelta: -1, insulinEffect: -1, deviation: -1,
            insulinOnBoard: 0.0, carbsOnBoard: 0
        )
        let result = categorizer.categorize([meal, afterGap])
        #expect(result[0].category == .csf)
        #expect(result[1].category != .csf)
    }

    @Test("negative deviation with strong insulin activity is ISF")
    func isfCase() throws {
        let categorizer = Categorizer(profile: try profile())
        // basalBGI = 1*50/60*5 ≈ 4.17; need basalBGI <= -4*bgi and avgDelta<=0.
        // With bgi = -2, -4*bgi = 8 > 4.17, and negative deviation/avgDelta → ISF.
        let s = DeviationSample(date: base, glucose: 150, averageDelta: -3, insulinEffect: -2, deviation: -3, insulinOnBoard: 0.1, carbsOnBoard: 0)
        let result = categorizer.categorize([CategorizedSample(sample: s, category: .isf, scheduledBasal: 1, scheduledISF: 50).sample])
        #expect(result[0].category == .isf)
    }
}
