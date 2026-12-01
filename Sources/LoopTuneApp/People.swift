import Foundation
import Observation
import LoopTuneKit

/// Someone whose Loop settings LoopTune analyzes: their Nightscout site and
/// how to analyze it. The access token lives in the Keychain, keyed by site.
struct Person: Codable, Identifiable, Hashable, Sendable {
    var id: String
    var name: String
    /// Sanitized site URL (no path, query, or token).
    var siteURL: String
    var days: Int
    var insulinTypeRaw: String
    var scheduleBlocksRaw: String
    var createdAt: Date
    /// In-range limits (mg/dL). Absent for people saved before they were
    /// configurable, who get the 70–180 standard.
    var inRangeLowMgdl: Double?
    var inRangeHighMgdl: Double?
    /// How glucose is shown in this person's window. Absent until chosen,
    /// which follows the old app-wide choice or this Mac's region.
    var glucoseUnitRaw: String?

    init(
        id: String = UUID().uuidString,
        name: String = "",
        siteURL: String = "",
        days: Int = 14,
        insulinType: InsulinType = .novolog,
        scheduleBlocks: ScheduleBlocks = .meals,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.siteURL = siteURL
        self.days = days
        self.insulinTypeRaw = insulinType.rawValue
        self.scheduleBlocksRaw = scheduleBlocks.description
        self.createdAt = createdAt
    }

    var insulinType: InsulinType {
        get { InsulinType(rawValue: insulinTypeRaw) ?? .novolog }
        set { insulinTypeRaw = newValue.rawValue }
    }

    var scheduleBlocks: ScheduleBlocks {
        get { ScheduleBlocks(parsing: scheduleBlocksRaw) ?? .meals }
        set { scheduleBlocksRaw = newValue.description }
    }

    var glucoseUnit: GlucoseUnit {
        get { glucoseUnitRaw.flatMap(GlucoseUnit.init(rawValue:)) ?? .preferred }
        set { glucoseUnitRaw = newValue.rawValue }
    }

    var inRangeLow: Double { inRangeLowMgdl ?? RunDiagnostics.defaultInRange.lowerBound }
    var inRangeHigh: Double { inRangeHighMgdl ?? RunDiagnostics.defaultInRange.upperBound }

    /// The in-range limits (mg/dL), or the standard when they are invalid.
    var inRange: ClosedRange<Double> {
        get { inRangeLow < inRangeHigh ? inRangeLow...inRangeHigh : RunDiagnostics.defaultInRange }
        set {
            inRangeLowMgdl = newValue.lowerBound
            inRangeHighMgdl = newValue.upperBound
        }
    }

    /// The host as saved runs record it (lowercased, no port).
    var siteHost: String? {
        var string = siteURL
        if !string.contains("://") { string = "https://" + string }
        return URLComponents(string: string)?.host?.lowercased()
    }

    /// Whether `run` analyzed this person's current site. A legacy run without
    /// a recorded origin matches on host alone.
    func isSource(of run: SavedRun) -> Bool {
        if let origin = run.origin {
            return SiteOrigin.url(fromUserInput: siteURL).flatMap(SiteOrigin.init(url:)) == origin
        }
        return run.siteHost.lowercased() == siteHost
    }

    /// The Keychain account that holds this site's token.
    var tokenAccount: String? { CredentialStore.accountKey(from: siteURL) }

    var displayName: String {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? (siteHost ?? "Unnamed") : trimmed
    }

    var initials: String {
        let words = displayName.split(whereSeparator: { $0 == " " || $0 == "." || $0 == "-" })
        let letters = words.prefix(2).compactMap(\.first).map { String($0).uppercased() }
        return letters.isEmpty ? "?" : letters.joined()
    }

    /// "14 days · Fiasp · 06–10 · 10–14 · 14–06"
    var analysisSummary: String {
        "\(days) day\(days == 1 ? "" : "s") · \(insulinType.rawValue.capitalized) · \(scheduleBlocks.rangesSummary)"
    }

    /// "In range 4.0–8.0 mmol/L"
    var inRangeSummary: String {
        "In range \(glucoseUnit.formatRange(inRange)) \(glucoseUnit.shortLabel)"
    }
}

/// The saved people, shared by every window. Stored as JSON under
/// Application Support; the first launch turns the old single-site settings
/// into the first person so nothing is lost.
@MainActor
@Observable
final class PeopleStore {
    private(set) var people: [Person] = []
    /// Set when saving failed, for the start window to show.
    var notice: String?
    /// Asks the start window to open the editor for a new person (⌘N).
    var requestsNewPerson = false
    /// Person windows currently open, so closing the last one can bring the
    /// start window back.
    var openPersonWindows = 0

    let credentials: CredentialStore
    let runStore: RunStore
    private let fileURL: URL
    private let defaults: UserDefaults

    private static let lastOpenedKey = "lastOpenedPersonID"

    init(
        directory: URL? = nil,
        defaults: UserDefaults = .standard,
        runStore: RunStore = RunStore()
    ) {
        let base = directory ?? Self.defaultDirectory()
        self.fileURL = base.appendingPathComponent("People.json")
        self.defaults = defaults
        self.credentials = CredentialStore(defaults: defaults)
        self.runStore = runStore
        load()
    }

    static func defaultDirectory() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("LoopTune", isDirectory: true)
    }

    var lastOpenedPersonID: String? {
        get { defaults.string(forKey: Self.lastOpenedKey) }
        set { defaults.set(newValue, forKey: Self.lastOpenedKey) }
    }

    func person(id: String) -> Person? {
        people.first { $0.id == id }
    }

    /// Who a saved run belongs to. Runs from before people existed belong to
    /// the first person with the same site.
    func owner(of run: SavedRun) -> String? {
        if let id = run.personID { return id }
        return people.first { $0.siteHost == run.siteHost }?.id
    }

    func runs(for personID: String) -> [SavedRun] {
        runStore.loadAll().filter { owner(of: $0) == personID }
    }

    /// Add or replace a person, and store the site token in the Keychain.
    func save(_ person: Person, token: String) {
        if let index = people.firstIndex(where: { $0.id == person.id }) {
            people[index] = person
        } else {
            people.append(person)
        }
        persist()
        if let account = person.tokenAccount, !credentials.saveToken(token, forHost: account) {
            notice = "The access token could not be saved to the Keychain."
        }
    }

    func duplicate(_ person: Person) -> Person {
        var copy = person
        copy.id = UUID().uuidString
        copy.name = "\(person.displayName) copy"
        copy.createdAt = Date()
        people.append(copy)
        persist()
        return copy
    }

    /// Remove a person and their saved analyses. The site token is removed
    /// only when no other person uses the same site.
    func delete(id: String) {
        guard let person = person(id: id) else { return }
        let owned = runStore.loadAll().filter { owner(of: $0) == id }
        for run in owned { runStore.delete(id: run.id) }
        people.removeAll { $0.id == id }
        persist()
        if let account = person.tokenAccount, !people.contains(where: { $0.tokenAccount == account }) {
            credentials.saveToken(nil, forHost: account)
        }
        if lastOpenedPersonID == id { lastOpenedPersonID = nil }
    }

    func token(for person: Person) -> String {
        person.tokenAccount.flatMap(credentials.token(forHost:)) ?? ""
    }

    private func load() {
        if let data = try? Data(contentsOf: fileURL),
           let decoded = try? JSONDecoder().decode([Person].self, from: data) {
            people = decoded
            return
        }
        guard !FileManager.default.fileExists(atPath: fileURL.path) else {
            notice = "The saved people could not be read."
            return
        }
        migrateLegacySettings()
    }

    /// The single-site settings from before people existed become the first
    /// person, and the app opens straight into them.
    private func migrateLegacySettings() {
        guard let url = credentials.urlString, let sanitized = CredentialStore.sanitizedURLString(url) else { return }
        var person = Person(siteURL: sanitized)
        person.name = person.siteHost ?? ""
        if let days = credentials.days { person.days = days }
        if let raw = credentials.insulinTypeRaw, let type = InsulinType(rawValue: raw) { person.insulinType = type }
        if let raw = credentials.scheduleBlocksRaw, let blocks = ScheduleBlocks(parsing: raw) { person.scheduleBlocks = blocks }
        people = [person]
        persist()
        lastOpenedPersonID = person.id
    }

    private func persist() {
        do {
            let directory = fileURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(
                at: directory,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(people).write(to: fileURL, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
        } catch {
            notice = "People could not be saved: \(error.localizedDescription)"
        }
    }
}

extension ScheduleBlocks {
    /// "06–10 · 10–14 · 14–06", or "Whole day".
    var rangesSummary: String {
        let hours = startHours
        guard hours.count > 1 else { return "Whole day" }
        return hours.indices.map { index in
            let end = hours[(index + 1) % hours.count]
            return String(format: "%02d–%02d", hours[index], end)
        }.joined(separator: " · ")
    }
}

extension GlucoseUnit {
    /// The old app-wide display unit when one was chosen, otherwise the
    /// usual unit where this Mac is set up. Default for people without one.
    static var preferred: GlucoseUnit {
        if let stored = UserDefaults.standard.string(forKey: "displayGlucoseUnit"),
           let unit = GlucoseUnit(rawValue: stored) {
            return unit
        }
        return regionDefault
    }

    /// Countries that report glucose in mmol/L; elsewhere mg/dL.
    static var regionDefault: GlucoseUnit {
        let mmolRegions: Set<String> = [
            "SE", "NO", "DK", "FI", "IS", "GB", "IE", "NL", "CH", "CZ", "SK", "HU", "PL", "EE", "LV", "LT",
            "RU", "UA", "CA", "AU", "NZ", "ZA", "CN", "HK", "SG", "MY",
        ]
        let region = Locale.current.region?.identifier ?? ""
        return mmolRegions.contains(region) ? .millimolesPerLiter : .milligramsPerDeciliter
    }

    /// A mg/dL value in this unit, with the usual precision.
    func format(_ milligramsPerDeciliter: Double) -> String {
        let value = fromMilligramsPerDeciliter(milligramsPerDeciliter)
        return String(format: self == .millimolesPerLiter ? "%.1f" : "%.0f", value)
    }

    /// "4.0–8.0" for a mg/dL range.
    func formatRange(_ range: ClosedRange<Double>) -> String {
        "\(format(range.lowerBound))–\(format(range.upperBound))"
    }
}
