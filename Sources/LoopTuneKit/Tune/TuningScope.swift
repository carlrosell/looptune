import Foundation

/// Which settings a tuning run may change.
///
/// Changing one setting at a time makes its effect visible. A scoped run
/// holds every other setting at its current value, both while chaining days
/// and in the final recommendation, so the carb ratio, for example, is tuned
/// against the ISF that is in Loop now rather than a tuned one.
public enum TuningScope: String, Codable, Sendable, CaseIterable, Identifiable {
    case all
    case basal
    case sensitivity
    case carbRatio

    public var id: String { rawValue }

    public var changesBasal: Bool { self == .all || self == .basal }
    public var changesSensitivity: Bool { self == .all || self == .sensitivity }
    public var changesCarbRatio: Bool { self == .all || self == .carbRatio }
}

extension TuningOutput {
    /// A copy in which every setting outside `scope` keeps `profile`'s value.
    func holding(outside scope: TuningScope, at profile: TherapyProfile) -> TuningOutput {
        var held = self
        if !scope.changesBasal {
            held.tunedBasalHourly = profile.basalSchedule.hourlyValues()
        }
        if !scope.changesSensitivity {
            held.sensitivitySchedule = Self.holding(sensitivitySchedule, at: profile.sensitivitySchedule)
        }
        if !scope.changesCarbRatio {
            held.carbRatioSchedule = Self.holding(carbRatioSchedule, at: profile.carbRatioSchedule)
        }
        return held
    }

    static func holding(_ entries: [ScheduleTuningOutput], at schedule: DailySchedule<Double>) -> [ScheduleTuningOutput] {
        entries.map { entry in
            var held = entry
            held.tunedValue = schedule.value(atSecondsSinceMidnight: entry.secondsSinceMidnight)
            return held
        }
    }
}
