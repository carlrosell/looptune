import Foundation
import Testing
import LoopTuneKit
@testable import LoopTuneApp

@Suite("TuningViewModel run lifecycle")
@MainActor
struct TuningViewModelRunTests {
    private let siteA = "https://site-a.example.com"
    private let siteB = "https://site-b.example.com"

    /// A people store in a temporary directory with one person on `site`.
    private func makeModel(
        site: String,
        runStore: RunStore? = nil,
        runner: ControlledRunner
    ) -> (TuningViewModel, PeopleStore, Person) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("looptune-app-people-\(UUID().uuidString)", isDirectory: true)
        let defaults = UserDefaults(suiteName: "LoopTuneTests.Run.\(UUID().uuidString)")!
        let people = PeopleStore(
            directory: directory,
            defaults: defaults,
            runStore: runStore ?? RunStore(directory: directory.appendingPathComponent("Runs", isDirectory: true))
        )
        let person = Person(name: "Test", siteURL: site, days: 14, insulinType: .fiasp, scheduleBlocks: .sixHours)
        // An empty token leaves the Keychain alone.
        people.save(person, token: "")
        let model = TuningViewModel(personID: person.id, people: people, runner: runner.run)
        return (model, people, person)
    }

    @Test("a run uses the person's settings and saves the run as theirs")
    func runsWithPersonSettings() async throws {
        let runner = ControlledRunner()
        var (model, people, person) = makeModel(site: siteA, runner: runner)
        person.inRange = 72...144
        people.save(person, token: "")

        model.run()
        try await runner.waitForRequest()
        let request = try #require(runner.requests.first)
        #expect(request.urlString == siteA)
        #expect(request.configuration.days == 14)
        #expect(request.configuration.insulinType == .fiasp)
        #expect(request.configuration.scheduleBlocks == .sixHours)
        #expect(request.configuration.inRange == 72...144)
        try runner.succeed(origin: siteA)
        await model.runTask?.value

        #expect(model.phase == .done)
        #expect(model.notice == nil)
        let run = try #require(model.selectedRun)
        #expect(run.personID == person.id)
        #expect(run.siteHost == "site-a.example.com")
        #expect(run.source.label == siteA)
        #expect(run.days == 14)
        #expect(run.insulinType == .fiasp)
        #expect(run.hasScopedReports)
        #expect(people.runs(for: person.id).map(\.id) == [run.id])
    }

    @Test("Analyze is locked only while a run is pending")
    func lockedWhileRunning() async throws {
        let runner = ControlledRunner()
        let (model, _, _) = makeModel(site: siteA, runner: runner)
        #expect(!model.isRunning)

        model.run()
        try await runner.waitForRequest()
        #expect(model.isRunning)
        #expect(!model.canRun)
        model.run()
        try runner.succeed(origin: siteA)
        await model.runTask?.value
        #expect(!model.isRunning)
        #expect(model.canRun)
        #expect(runner.requests.count == 1)

        model.run()
        try await runner.waitForRequest()
        #expect(model.isRunning)
        runner.fail(NightscoutError.httpStatus(503))
        await model.runTask?.value
        #expect(!model.isRunning)
        #expect(model.canRun)
    }

    @Test("editing the person during a run saves the settings the run used")
    func editedDuringRun() async throws {
        let runner = ControlledRunner()
        var (model, people, person) = makeModel(site: siteA, runner: runner)

        model.run()
        try await runner.waitForRequest()
        person.siteURL = siteB
        person.days = 30
        person.insulinType = .lyumjev
        people.save(person, token: "")
        try runner.succeed(origin: siteA)
        await model.runTask?.value

        #expect(model.phase == .done)
        let run = try #require(model.selectedRun)
        #expect(run.source.label == siteA)
        #expect(run.days == 14)
        #expect(run.insulinType == .fiasp)
        #expect(people.person(id: person.id)?.days == 30)
    }

    @Test("a failed run saves nothing")
    func failureSavesNothing() async throws {
        let runner = ControlledRunner()
        let (model, people, person) = makeModel(site: siteA, runner: runner)

        model.run()
        try await runner.waitForRequest()
        runner.fail(NightscoutError.unauthorized)
        await model.runTask?.value

        #expect(model.phase == .failed(TuningViewModel.describe(NightscoutError.unauthorized)))
        #expect(model.runs.isEmpty)
        #expect(people.runs(for: person.id).isEmpty)
    }

    @Test("a history save failure after success is reported")
    func historySaveFailureNotice() async throws {
        // A regular file where the run directory's parent should be makes
        // every save fail.
        let blocker = FileManager.default.temporaryDirectory
            .appendingPathComponent("looptune-blocked-\(UUID().uuidString)")
        try Data().write(to: blocker)
        defer { try? FileManager.default.removeItem(at: blocker) }
        let runner = ControlledRunner()
        let (model, _, _) = makeModel(
            site: siteA,
            runStore: RunStore(directory: blocker.appendingPathComponent("Runs", isDirectory: true)),
            runner: runner
        )

        model.run()
        try await runner.waitForRequest()
        try runner.succeed(origin: siteA)
        await model.runTask?.value

        #expect(model.phase == .done)
        #expect(model.notice == "The analysis succeeded, but its history file could not be saved.")
        #expect(model.selectedRun?.siteHost == "site-a.example.com")
    }

    @Test("history keeps each run's own site, including sites that differ only by port")
    func historyShowsEachRunsSource() async throws {
        let siteOn1337 = "http://localhost:1337"
        let siteOn8080 = "http://localhost:8080"
        let runner = ControlledRunner()
        var (model, people, person) = makeModel(site: siteOn1337, runner: runner)

        var ids: [String: String] = [:]
        for site in [siteOn1337, siteOn8080] {
            person.siteURL = site
            people.save(person, token: "")
            model.run()
            try await runner.waitForRequest()
            try runner.succeed(origin: site)
            await model.runTask?.value
            ids[site] = try #require(model.selectedRun).id
        }

        let current = try #require(people.person(id: person.id))
        let runs = Dictionary(uniqueKeysWithValues: model.runs.map { ($0.id, $0) })
        #expect(runs[ids[siteOn1337]!]?.source.label == siteOn1337)
        #expect(runs[ids[siteOn8080]!]?.source.label == siteOn8080)
        // Only the run from the site the person no longer uses shows its source.
        #expect(!current.isSource(of: runs[ids[siteOn1337]!]!))
        #expect(current.isSource(of: runs[ids[siteOn8080]!]!))

        // Reloaded from disk, both runs still belong to the person.
        let reloaded = TuningViewModel(personID: person.id, people: people, runner: runner.run)
        #expect(Set(reloaded.runs.map(\.id)) == Set(ids.values))
    }
}

/// An analysis runner that records each request and suspends until the test
/// completes it.
private final class ControlledRunner: @unchecked Sendable {
    private struct Timeout: Error {}

    private let lock = NSLock()
    private var recorded: [AnalysisRequest] = []
    private var pending: [CheckedContinuation<AnalysisOutput, Error>] = []
    private var waiters: [UUID: CheckedContinuation<Void, Error>] = [:]

    var requests: [AnalysisRequest] {
        lock.withLock { recorded }
    }

    @Sendable
    func run(_ request: AnalysisRequest) async throws -> AnalysisOutput {
        try await withCheckedThrowingContinuation { continuation in
            let woken = lock.withLock {
                recorded.append(request)
                pending.append(continuation)
                defer { waiters.removeAll() }
                return Array(waiters.values)
            }
            woken.forEach { $0.resume() }
        }
    }

    /// Returns once a request is pending. The deadline only catches a run that
    /// never starts; a slow machine is not a failure.
    func waitForRequest(timeout: Duration = .seconds(30)) async throws {
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask { try await self.requestPending() }
            group.addTask {
                try await Task.sleep(for: timeout)
                throw Timeout()
            }
            defer { group.cancelAll() }
            try await group.next()
        }
    }

    private func requestPending() async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                let result: Result<Void, Error>? = lock.withLock {
                    if !pending.isEmpty { return .success(()) }
                    if Task.isCancelled { return .failure(CancellationError()) }
                    waiters[id] = continuation
                    return nil
                }
                if let result { continuation.resume(with: result) }
            }
        } onCancel: {
            lock.withLock { waiters.removeValue(forKey: id) }?
                .resume(throwing: CancellationError())
        }
    }

    func succeed(origin: String) throws {
        let siteOrigin = try #require(URL(string: origin).flatMap(SiteOrigin.init(url:)))
        let output = TuningOutput(
            tunedBasalHourly: Array(repeating: 1.0, count: 24),
            pumpBasalHourly: Array(repeating: 1.0, count: 24),
            untunedBasalHours: Array(repeating: false, count: 24),
            tunedISF: 50, pumpISF: 50, tunedCarbRatio: 10, pumpCarbRatio: 10,
            categoryCounts: [:], totalSamples: 10
        )
        let recommendation = try TuningRecommendation(from: output, daysAnalyzed: 1)
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let diagnostics = RunDiagnostics(
            glucoseCount: 288, doseCount: 5, carbCount: 2,
            windowStart: start, windowEnd: start.addingTimeInterval(86_400),
            daySummaries: [], hourlyDeviation: [],
            meanAbsDeviationBefore: 4, meanAbsDeviationAfter: 3
        )
        let reports = TuningScope.allCases.map {
            ScopedRunReport(scope: $0, recommendation: recommendation, diagnostics: diagnostics)
        }
        resume(with: .success((reports, siteOrigin)))
    }

    func fail(_ error: Error) {
        resume(with: .failure(error))
    }

    private func resume(with result: Result<AnalysisOutput, Error>) {
        let continuation = lock.withLock { pending.removeFirst() }
        continuation.resume(with: result)
    }
}
