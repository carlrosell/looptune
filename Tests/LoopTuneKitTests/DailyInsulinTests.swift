import Testing
import Foundation
@testable import LoopTuneKit

@Suite("DailyInsulin")
struct DailyInsulinTests {
    private let utc = TimeZone(identifier: "UTC")!
    /// 2023-11-14 00:00 UTC.
    private let midnight = Date(timeIntervalSince1970: 1_699_920_000)

    private func profile(basal: Double, activeFrom: Date? = nil) throws -> TherapyProfile {
        TherapyProfile(
            basalSchedule: try DailySchedule(entries: [.init(secondsSinceMidnight: 0, value: basal)]),
            sensitivitySchedule: try DailySchedule(entries: [.init(secondsSinceMidnight: 0, value: 50)]),
            carbRatioSchedule: try DailySchedule(entries: [.init(secondsSinceMidnight: 0, value: 10)]),
            targetSchedule: try DailySchedule(entries: [.init(secondsSinceMidnight: 0, value: 100...110)]),
            timeZone: utc,
            glucoseUnit: .milligramsPerDeciliter,
            activeFrom: activeFrom
        )
    }

    private func hours(_ value: Double) -> Date { midnight.addingTimeInterval(value * 3600) }

    @Test("temps, suspends, and scheduled gaps add up to the day's basal")
    func basalReconstruction() throws {
        let doses = [
            DoseRecord(kind: .tempBasal(unitsPerHour: 2), startDate: hours(2), endDate: hours(4)),
            DoseRecord(kind: .suspend, startDate: hours(10), endDate: hours(11)),
            DoseRecord(kind: .bolus(units: 4), startDate: hours(8), endDate: hours(8)),
            DoseRecord(kind: .bolus(units: 1), startDate: hours(9), endDate: hours(9), automatic: true),
            // Runs past midnight: only the first hour belongs to this day.
            DoseRecord(kind: .tempBasal(unitsPerHour: 3), startDate: hours(23), endDate: hours(25)),
        ]
        let report = DailyInsulinCalculator.report(
            doses: doses,
            profileHistory: nil,
            profile: try profile(basal: 1),
            days: 1,
            endingAt: hours(36)
        )

        let day = try #require(report.days.first)
        #expect(day.date == "2023-11-14")
        // 20 h scheduled at 1 U/h + 2 h at 2 U/h + 1 h suspended + 1 h at 3 U/h.
        #expect(abs(day.basal - 27) < 1e-9)
        #expect(abs(day.scheduledBasalHours - 20) < 1e-9)
        #expect(day.bolus == 5)
        #expect(day.automaticBolus == 1)
        #expect(abs(day.total - 32) < 1e-9)

        // Today so far (12 h): 1 h at 3 U/h, then 11 h scheduled.
        let today = try #require(report.today)
        #expect(today.isPartial)
        #expect(abs(today.basal - 14) < 1e-9)
    }

    @Test("scheduled basal follows the profile active at each moment")
    func profileChangeMidDay() throws {
        let old = try profile(basal: 1, activeFrom: hours(-48))
        let new = try profile(basal: 2, activeFrom: hours(12))
        let history = ProfileHistory(timeline: [old, new], current: new)

        let units = DailyInsulinCalculator.basalDelivery(
            from: midnight, to: hours(24), temps: [], history: history, profile: new
        ).units
        #expect(abs(units - 36) < 1e-9)
    }

    @Test("days without any dose are excluded from the averages")
    func averagesSkipEmptyDays() throws {
        let doses = [DoseRecord(kind: .bolus(units: 6), startDate: hours(-12), endDate: hours(-12))]
        let report = DailyInsulinCalculator.report(
            doses: doses,
            profileHistory: nil,
            profile: try profile(basal: 1),
            days: 2,
            endingAt: hours(1)
        )
        #expect(report.days.count == 2)
        #expect(report.averagedDays.count == 1)
        #expect(report.averageTotal == 30)
    }
}
