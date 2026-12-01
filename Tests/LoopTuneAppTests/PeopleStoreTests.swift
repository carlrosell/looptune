import Foundation
import Testing
@testable import LoopTuneApp
@testable import LoopTuneKit

@Suite("PeopleStore")
@MainActor
struct PeopleStoreTests {
    private let host = "looptune-test.invalid"

    private func makeStore(legacyURL: String? = nil) -> (PeopleStore, RunStore) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("looptune-people-\(UUID().uuidString)", isDirectory: true)
        let defaults = UserDefaults(suiteName: "LoopTuneTests.People.\(UUID().uuidString)")!
        if let legacyURL {
            let legacy = CredentialStore(defaults: defaults)
            legacy.urlString = legacyURL
            legacy.days = 21
            legacy.insulinTypeRaw = InsulinType.fiasp.rawValue
            legacy.scheduleBlocksRaw = "0,8,16"
        }
        let runStore = RunStore(directory: directory.appendingPathComponent("Runs", isDirectory: true))
        return (PeopleStore(directory: directory, defaults: defaults, runStore: runStore), runStore)
    }

    private func makeRun(siteHost: String, personID: String?, at seconds: TimeInterval) throws -> SavedRun {
        let createdAt = Date(timeIntervalSince1970: seconds)
        let output = TuningOutput(
            tunedBasalHourly: Array(repeating: 1.0, count: 24),
            pumpBasalHourly: Array(repeating: 1.0, count: 24),
            untunedBasalHours: Array(repeating: false, count: 24),
            tunedISF: 50, pumpISF: 50, tunedCarbRatio: 10, pumpCarbRatio: 10,
            categoryCounts: [:], totalSamples: 10
        )
        let diagnostics = RunDiagnostics(
            glucoseCount: 288, doseCount: 5, carbCount: 2, windowStart: createdAt, windowEnd: createdAt,
            daySummaries: [], hourlyDeviation: [], meanAbsDeviationBefore: 4, meanAbsDeviationAfter: 3
        )
        return SavedRun(
            id: RunStore.makeID(createdAt: createdAt), createdAt: createdAt, siteHost: siteHost, days: 1,
            insulinType: .novolog, recommendation: try TuningRecommendation(from: output, daysAnalyzed: 1),
            diagnostics: diagnostics, personID: personID
        )
    }

    @Test("the old single-site settings become the first person")
    func migratesLegacySettings() throws {
        let (store, _) = makeStore(legacyURL: "https://\(host)/api?token=secret")
        let person = try #require(store.people.first)
        #expect(store.people.count == 1)
        #expect(person.siteURL == "https://\(host)")
        #expect(person.name == host)
        #expect(person.days == 21)
        #expect(person.insulinType == .fiasp)
        #expect(person.scheduleBlocks == .every(8))
        #expect(store.lastOpenedPersonID == person.id)
    }

    @Test("starts empty without old settings")
    func startsEmpty() {
        let (store, _) = makeStore()
        #expect(store.people.isEmpty)
        #expect(store.lastOpenedPersonID == nil)
    }

    @Test("old analyses belong to the first person with their site; new ones to their person")
    func runsBelongToPeople() throws {
        let (store, runStore) = makeStore(legacyURL: "https://\(host)")
        let first = try #require(store.people.first)
        let copy = store.duplicate(first)
        #expect(copy.id != first.id && copy.siteURL == first.siteURL)

        let legacy = try makeRun(siteHost: host, personID: nil, at: 1_700_000_000)
        let copyRun = try makeRun(siteHost: host, personID: copy.id, at: 1_700_100_000)
        let otherSite = try makeRun(siteHost: "elsewhere.invalid", personID: nil, at: 1_700_200_000)
        for run in [legacy, copyRun, otherSite] { runStore.save(run) }

        #expect(store.runs(for: first.id).map(\.id) == [legacy.id])
        #expect(store.runs(for: copy.id).map(\.id) == [copyRun.id])

        store.delete(id: copy.id)
        #expect(store.people.map(\.id) == [first.id])
        #expect(runStore.loadAll().map(\.id).sorted() == [legacy.id, otherSite.id].sorted())
    }

    @Test("people saved before in-range limits get the standard range")
    func decodesWithoutRange() throws {
        let json = #"[{"id":"A","name":"Test","siteURL":"https://x.invalid","days":14,"insulinTypeRaw":"fiasp","scheduleBlocksRaw":"6,10,14","createdAt":0}]"#
        let person = try #require(try JSONDecoder().decode([Person].self, from: Data(json.utf8)).first)
        #expect(person.inRange == RunDiagnostics.defaultInRange)
        #expect(person.glucoseUnitRaw == nil)

        var tight = person
        tight.inRange = 72...144
        #expect(tight.inRange == 72...144)
        tight.inRangeLowMgdl = 200
        #expect(tight.inRange == RunDiagnostics.defaultInRange)
    }

    @Test("people survive a relaunch")
    func persists() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("looptune-people-\(UUID().uuidString)", isDirectory: true)
        let defaults = UserDefaults(suiteName: "LoopTuneTests.People.\(UUID().uuidString)")!
        let store = PeopleStore(directory: directory, defaults: defaults)
        var person = Person(name: "Test", siteURL: "https://\(host)", days: 10, scheduleBlocks: .sixHours)
        person.insulinType = .lyumjev
        person.glucoseUnit = .millimolesPerLiter
        store.save(person, token: "")

        let reloaded = PeopleStore(directory: directory, defaults: defaults)
        #expect(reloaded.people == [person])
    }
}
