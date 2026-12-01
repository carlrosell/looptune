import Foundation

/// The time blocks LoopTune suggests when Loop has one all-day ISF or carb
/// ratio, given as block start hours. The same blocks are used for both
/// settings. Schedules that already have time blocks in Loop keep them.
///
/// Each block runs until the next start. The last block runs past midnight to
/// the first start, so `[6, 10, 14]` means 06–10, 10–14 and 14–06. Loop
/// schedules begin at 00:00, so a block that crosses midnight is entered
/// twice, at 00:00 and at its own start, with one shared value.
public struct ScheduleBlocks: Codable, Sendable, Hashable, CustomStringConvertible {
    /// Start hours (0–23), sorted and unique; never empty.
    public let startHours: [Int]

    /// Hours outside 0–23 and duplicates are dropped; no hours means one
    /// all-day block.
    public init(startHours: [Int]) {
        let valid = Set(startHours.filter { (0..<24).contains($0) }).sorted()
        self.startHours = valid.isEmpty ? [0] : valid
    }

    /// Breakfast 06–10, lunch 10–14, and the rest of the day 14–06.
    public static let meals = ScheduleBlocks(startHours: [6, 10, 14])
    /// 00–06, 06–12, 12–18 and 18–24.
    public static let sixHours = ScheduleBlocks(startHours: [0, 6, 12, 18])

    /// Blocks starting every `hours` hours from midnight.
    public static func every(_ hours: Int) -> ScheduleBlocks {
        ScheduleBlocks(startHours: Array(stride(from: 0, to: 24, by: max(1, hours))))
    }

    /// Parses `meals`, `six-hours`, or start hours such as `6,10,14`.
    public init?(parsing text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespaces).lowercased()
        switch trimmed {
        case "meals": self = .meals
        case "six-hours", "sixhours": self = .sixHours
        default:
            let parts = trimmed.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            let hours = parts.compactMap { Int($0) }
            guard !parts.isEmpty, hours.count == parts.count, hours.allSatisfy({ (0..<24).contains($0) }) else {
                return nil
            }
            self.init(startHours: hours)
        }
    }

    /// Start hours as `6,10,14`, readable by `init(parsing:)`.
    public var description: String { startHours.map(String.init).joined(separator: ",") }

    public var count: Int { startHours.count }

    /// Whether the last block runs past midnight into a 00:00 entry.
    public var crossesMidnight: Bool { count > 1 && startHours[0] != 0 }

    /// Start of each Loop schedule entry (seconds since midnight).
    public var offsets: [Int] {
        guard count > 1 else { return [0] }
        return (crossesMidnight ? [0] : []) + startHours.map { $0 * 3_600 }
    }

    /// For each entry, the block whose evidence it shares: the 00:00 entry of a
    /// block that crosses midnight belongs to the last block.
    var blockIndices: [Int] {
        let entries = Array(offsets.indices)
        guard crossesMidnight else { return entries }
        return [entries.count - 1] + entries.dropFirst()
    }
}

enum SuggestedSchedule {
    /// Loop's own entries, or `blocks` when Loop has one all-day value.
    static func tuningEntries(
        for pumpSchedule: DailySchedule<Double>,
        blocks: ScheduleBlocks
    ) -> [DailySchedule<Double>.Entry] {
        guard pumpSchedule.entries.count == 1, let pumpValue = pumpSchedule.entries.first?.value else {
            return pumpSchedule.entries
        }
        return blocks.offsets.map {
            DailySchedule<Double>.Entry(secondsSinceMidnight: $0, value: pumpValue)
        }
    }

    /// For each tuning entry, the block whose evidence it shares. Loop's own
    /// blocks are always independent.
    static func blockIndices(for pumpSchedule: DailySchedule<Double>, blocks: ScheduleBlocks) -> [Int] {
        guard pumpSchedule.entries.count == 1 else { return Array(pumpSchedule.entries.indices) }
        return blocks.blockIndices
    }
}

extension SensitivityTuner {
    /// Tune each configured ISF block independently. For an all-day pump ISF,
    /// propose `blocks` so time-of-day differences remain visible without
    /// producing a noisy hourly schedule.
    func tuneSchedule(
        samples: [CategorizedSample],
        currentSchedule: DailySchedule<Double>,
        pumpSchedule: DailySchedule<Double>,
        timeZone: TimeZone,
        blocks: ScheduleBlocks = .meals
    ) -> [ScheduleTuningOutput] {
        let tuningEntries = SuggestedSchedule.tuningEntries(for: pumpSchedule, blocks: blocks)
        let blockIndices = SuggestedSchedule.blockIndices(for: pumpSchedule, blocks: blocks)
        let grouped = Dictionary(grouping: samples.filter { $0.category == .isf }) { entry in
            blockIndices[ScheduleSlot.index(
                for: entry.sample.date,
                entries: tuningEntries,
                timeZone: timeZone
            )]
        }

        return tuningEntries.enumerated().map { entryIndex, pumpEntry in
            let index = blockIndices[entryIndex]
            let currentISF = currentSchedule.value(atSecondsSinceMidnight: tuningEntries[index].secondsSinceMidnight)
            let result = tuneWithEvidence(
                samples: grouped[index] ?? [],
                currentISF: currentISF,
                pumpISF: pumpEntry.value
            )
            return ScheduleTuningOutput(
                secondsSinceMidnight: pumpEntry.secondsSinceMidnight,
                tunedValue: result.value,
                pumpValue: pumpEntry.value,
                untuned: result.untuned,
                evidenceCount: result.usableSampleCount
            )
        }
    }
}

extension CarbRatioTuner {
    /// Tune each configured carb-ratio block from the meal periods whose first
    /// meal was entered in that block. For an all-day pump ratio, propose
    /// `blocks`. A period that starts mid-meal (a segment boundary or a
    /// data gap) has no matching entry and is skipped.
    func tuneSchedule(
        samples: [CategorizedSample],
        eligibleCarbs: [CarbRecord],
        doses: [DoseRecord],
        currentProfile: TherapyProfile,
        pumpSchedule: DailySchedule<Double>,
        blocks: ScheduleBlocks = .meals
    ) -> [ScheduleTuningOutput] {
        let timeZone = currentProfile.timeZone
        let tuningEntries = SuggestedSchedule.tuningEntries(for: pumpSchedule, blocks: blocks)
        let blockIndices = SuggestedSchedule.blockIndices(for: pumpSchedule, blocks: blocks)
        let periods = Self.mealPeriods(
            samples: samples.map(\.sample),
            basalSchedule: currentProfile.basalSchedule,
            timeZone: timeZone
        )

        var carbsBySlot = [Double](repeating: 0, count: tuningEntries.count)
        var insulinBySlot = [Double](repeating: 0, count: tuningEntries.count)
        var mealsBySlot = [Int](repeating: 0, count: tuningEntries.count)
        var unassigned = eligibleCarbs.sorted { $0.date < $1.date }
        for period in periods {
            let meals = unassigned.filter {
                $0.date >= period.start.addingTimeInterval(-Self.entryLead) && $0.date < period.end
            }
            guard let firstMeal = meals.first else { continue }
            unassigned.removeAll { meals.contains($0) }
            let isf = currentProfile.sensitivitySchedule.value(at: period.start, timeZone: timeZone)
            let needed = Self.neededInsulin(
                for: period,
                netDelivered: Self.netInsulin(
                    doses: doses,
                    from: period.start,
                    to: period.end,
                    basalSchedule: currentProfile.basalSchedule,
                    timeZone: timeZone
                ),
                isf: isf
            )
            // oref0 drops periods whose needed insulin is not positive.
            guard needed.isFinite, needed > 0 else { continue }
            let slot = blockIndices[ScheduleSlot.index(for: firstMeal.date, entries: tuningEntries, timeZone: timeZone)]
            carbsBySlot[slot] += meals.reduce(0) { $0 + $1.grams }
            insulinBySlot[slot] += needed
            mealsBySlot[slot] += meals.count
        }

        return tuningEntries.enumerated().map { entryIndex, pumpEntry in
            let index = blockIndices[entryIndex]
            let currentCR = currentProfile.carbRatioSchedule.value(
                atSecondsSinceMidnight: tuningEntries[index].secondsSinceMidnight
            )
            guard carbsBySlot[index] > 0, insulinBySlot[index] > 0, currentCR > 0, pumpEntry.value > 0 else {
                return ScheduleTuningOutput(
                    secondsSinceMidnight: pumpEntry.secondsSinceMidnight,
                    tunedValue: untunedValue(currentCR: currentCR, pumpCR: pumpEntry.value),
                    pumpValue: pumpEntry.value,
                    untuned: true
                )
            }
            return ScheduleTuningOutput(
                secondsSinceMidnight: pumpEntry.secondsSinceMidnight,
                tunedValue: stepped(
                    fullNewCR: carbsBySlot[index] / insulinBySlot[index],
                    currentCR: currentCR,
                    pumpCR: pumpEntry.value
                ),
                pumpValue: pumpEntry.value,
                untuned: false,
                evidenceCount: mealsBySlot[index]
            )
        }
    }
}

private enum ScheduleSlot {
    static func index(
        for date: Date,
        entries: [DailySchedule<Double>.Entry],
        timeZone: TimeZone
    ) -> Int {
        let seconds = DailySchedule<Double>.secondsSinceMidnight(of: date, in: timeZone)
        var result = 0
        for index in entries.indices where entries[index].secondsSinceMidnight <= seconds {
            result = index
        }
        return result
    }

    static func value(
        at date: Date,
        in entries: [ScheduleTuningOutput],
        timeZone: TimeZone
    ) -> Double {
        guard let first = entries.first else { return 0 }
        let seconds = DailySchedule<Double>.secondsSinceMidnight(of: date, in: timeZone)
        var result = first.tunedValue
        for entry in entries where entry.secondsSinceMidnight <= seconds {
            result = entry.tunedValue
        }
        return result
    }
}
