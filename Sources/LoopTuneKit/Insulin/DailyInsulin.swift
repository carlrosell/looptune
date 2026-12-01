import Foundation

/// Insulin delivered during one local calendar day (the profile's timezone).
public struct DailyInsulinTotal: Codable, Sendable, Equatable, Identifiable {
    /// `yyyy-MM-dd` in the profile's timezone.
    public var date: String
    public var start: Date
    public var end: Date
    /// Basal delivered (U): recorded temp basals and suspends, with the
    /// scheduled rate filling every stretch no temp basal covers.
    public var basal: Double
    /// All boluses, manual and automatic (U).
    public var bolus: Double
    /// The automatic share of `bolus` (U).
    public var automaticBolus: Double
    /// Hours with no recorded temp basal or suspend, counted at the scheduled
    /// rate. Many hours here can also mean missing uploads.
    public var scheduledBasalHours: Double
    /// Whether this day is still in progress.
    public var isPartial: Bool
    /// Whether any dose was recorded. A day without one is likely missing
    /// data and is left out of the averages.
    public var hasDoseData: Bool

    public var id: String { date }
    public var total: Double { basal + bolus }

    public init(
        date: String,
        start: Date,
        end: Date,
        basal: Double,
        bolus: Double,
        automaticBolus: Double,
        scheduledBasalHours: Double,
        isPartial: Bool,
        hasDoseData: Bool
    ) {
        self.date = date
        self.start = start
        self.end = end
        self.basal = basal
        self.bolus = bolus
        self.automaticBolus = automaticBolus
        self.scheduledBasalHours = scheduledBasalHours
        self.isPartial = isPartial
        self.hasDoseData = hasDoseData
    }
}

/// Daily insulin totals for the N complete local days before the end of an
/// analysis window, plus the final day up to the window's end.
public struct DailyInsulinReport: Codable, Sendable, Equatable {
    /// Complete days, oldest first.
    public var days: [DailyInsulinTotal]
    /// The window's last day up to `generatedAt`; never part of the averages.
    public var today: DailyInsulinTotal?
    public var timeZone: TimeZone
    public var generatedAt: Date

    public init(days: [DailyInsulinTotal], today: DailyInsulinTotal?, timeZone: TimeZone, generatedAt: Date) {
        self.days = days
        self.today = today
        self.timeZone = timeZone
        self.generatedAt = generatedAt
    }

    /// The complete days that count toward the averages.
    public var averagedDays: [DailyInsulinTotal] { days.filter(\.hasDoseData) }

    public var averageTotal: Double? { average(\.total) }
    public var averageBasal: Double? { average(\.basal) }
    public var averageBolus: Double? { average(\.bolus) }

    private func average(_ value: KeyPath<DailyInsulinTotal, Double>) -> Double? {
        let counted = averagedDays
        guard !counted.isEmpty else { return nil }
        return counted.reduce(0) { $0 + $1[keyPath: value] } / Double(counted.count)
    }
}

/// Reconstructs total daily insulin from ingested doses.
///
/// Loop uploads a temp basal (or suspend) for every adjustment, and runs the
/// scheduled basal whenever none is active. Time without a recorded temp is
/// therefore filled from the basal schedule that was active then.
public enum DailyInsulinCalculator {
    public static func report(
        doses: [DoseRecord],
        profileHistory: ProfileHistory?,
        profile: TherapyProfile,
        days: Int,
        endingAt now: Date
    ) -> DailyInsulinReport {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = profile.timeZone
        let todayStart = calendar.startOfDay(for: now)

        let temps = doses
            .filter { if case .bolus = $0.kind { return false } else { return true } }
            .sorted { $0.startDate < $1.startDate }
        let boluses = doses.filter { if case .bolus = $0.kind { return true } else { return false } }

        func total(start: Date, end: Date, isPartial: Bool) -> DailyInsulinTotal {
            let dayBoluses = boluses.filter { $0.startDate >= start && $0.startDate < end }
            let basal = basalDelivery(from: start, to: end, temps: temps, history: profileHistory, profile: profile)
            let hasTemp = temps.contains { $0.endDate > start && $0.startDate < end }
            return DailyInsulinTotal(
                date: dayKey(start, calendar: calendar),
                start: start,
                end: end,
                basal: basal.units,
                bolus: dayBoluses.reduce(0) { $0 + $1.deliveredUnits },
                automaticBolus: dayBoluses.filter(\.automatic).reduce(0) { $0 + $1.deliveredUnits },
                scheduledBasalHours: basal.scheduledHours,
                isPartial: isPartial,
                hasDoseData: hasTemp || !dayBoluses.isEmpty
            )
        }

        let complete: [DailyInsulinTotal] = (1...max(1, days)).reversed().compactMap { offset in
            guard let start = calendar.date(byAdding: .day, value: -offset, to: todayStart),
                  let end = calendar.date(byAdding: .day, value: 1, to: start) else { return nil }
            return total(start: start, end: end, isPartial: false)
        }
        let today = now > todayStart ? total(start: todayStart, end: now, isPartial: true) : nil

        return DailyInsulinReport(days: complete, today: today, timeZone: profile.timeZone, generatedAt: now)
    }

    /// Basal units delivered over `[start, end)`, and the hours filled from the
    /// schedule. `temps` must be sorted and non-overlapping (as ingested).
    static func basalDelivery(
        from start: Date,
        to end: Date,
        temps: [DoseRecord],
        history: ProfileHistory?,
        profile: TherapyProfile
    ) -> (units: Double, scheduledHours: Double) {
        var units = 0.0
        var scheduledSeconds = 0.0
        var cursor = start

        func fillScheduled(until gapEnd: Date) {
            guard gapEnd > cursor else { return }
            units += scheduledBasal(from: cursor, to: gapEnd, history: history, profile: profile)
            scheduledSeconds += gapEnd.timeIntervalSince(cursor)
            cursor = gapEnd
        }

        for temp in temps where temp.endDate > start && temp.startDate < end {
            let segmentStart = max(temp.startDate, start)
            let segmentEnd = min(temp.endDate, end)
            fillScheduled(until: segmentStart)
            if segmentEnd > cursor {
                let from = max(segmentStart, cursor)
                if case .tempBasal(let rate) = temp.kind {
                    units += rate * segmentEnd.timeIntervalSince(from) / 3600
                }
                cursor = segmentEnd
            }
        }
        fillScheduled(until: end)
        return (units, scheduledSeconds / 3600)
    }

    /// Scheduled basal units over `[start, end)`, switching profiles at each
    /// recorded settings change.
    static func scheduledBasal(
        from start: Date,
        to end: Date,
        history: ProfileHistory?,
        profile: TherapyProfile
    ) -> Double {
        guard end > start else { return 0 }
        let changes = (history?.timeline ?? [])
            .compactMap(\.activeFrom)
            .filter { $0 > start && $0 < end }
        let cuts = [start] + changes + [end]

        var units = 0.0
        for index in 0..<(cuts.count - 1) {
            let segmentProfile = history?.activeProfile(at: cuts[index]) ?? profile
            for block in segmentProfile.basalTimeline(from: cuts[index], to: cuts[index + 1]) {
                units += block.value * block.endDate.timeIntervalSince(block.startDate) / 3600
            }
        }
        return units
    }

    private static func dayKey(_ date: Date, calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }
}
