import XCTest
@testable import Aide

/// The QA catalogue's conversation scenarios, played turn by turn through Friday's real request
/// path with the scripted stand-in model, fake stores and the catalogue's fixed clock.
///
/// The bar: at least 95% of the scenarios that are not pending pass, every scenario marked as
/// already failed on the owner's phone passes, and every scenario that passed before this suite
/// existed still passes. The summary is written to the file named by `SCENARIO_SUMMARY` (CI sets
/// it with `TEST_RUNNER_SCENARIO_SUMMARY`) and attached to the test.
@MainActor
final class ConversationScenarioTests: XCTestCase {
    static let bar = 0.95

    private func files() throws -> [ScenarioFile] {
        let files = try ScenarioRunner.load(bundle: Bundle(for: AideSession.self))
        XCTAssertFalse(files.isEmpty, "No scenario files were found in the app.")
        return files
    }

    func testEveryCatalogueScenarioIsInTheSuiteOnce() throws {
        let allIds = try files().flatMap { $0.scenarios.map(\.id) }
        // The catalogue's S- ids, each once; regressions found later carry R- ids on top.
        let ids = allIds.filter { $0.hasPrefix("S-") }
        let expected = (1...225).map { String(format: "S-%03d", $0) }
        let counts = Dictionary(allIds.map { ($0, 1) }, uniquingKeysWith: +)
        XCTAssertEqual(allIds.filter { !$0.hasPrefix("S-") && !$0.hasPrefix("R-") }, [], "Ids that are neither catalogue nor regression")
        XCTAssertEqual(Set(ids), Set(expected), "Missing: \(Set(expected).subtracting(ids).sorted()); extra: \(Set(ids).subtracting(expected).sorted())")
        XCTAssertEqual(counts.filter { $0.value > 1 }.keys.sorted(), [], "Ids in the suite more than once")
        for scenario in try files().flatMap(\.scenarios) {
            XCTAssertFalse(scenario.turns.isEmpty, "\(scenario.id) has no turns")
            if scenario.runStatus != .run {
                XCTAssertFalse((scenario.reason ?? "").isEmpty, "\(scenario.id) is \(scenario.runStatus) with no reason")
            }
            for turn in scenario.turns {
                let actions = [turn.say != nil, turn.tap != nil, turn.dictate != nil].filter { $0 }.count
                XCTAssertEqual(actions, 1, "\(scenario.id): each turn says, taps or speaks into the box - one of them")
                for pattern in (turn.expect?.has ?? []) + (turn.expect?.hasAny ?? []) + (turn.expect?.lacks ?? []) {
                    XCTAssertNoThrow(try NSRegularExpression(pattern: pattern), "\(scenario.id): bad pattern \(pattern)")
                }
            }
        }
    }

    func testTheConversationSuitePassesTheBar() async throws {
        let results = await ScenarioRunner.runAll(try files(), model: .scripted)
        let summary = ScenarioRunner.summary(results)
        report(summary)

        let tally = ScenarioRunner.tally(results)
        XCTAssertGreaterThanOrEqual(tally.rate, Self.bar,
                                    "Passed \(tally.passed) of \(tally.counted) (\(tally.percent)); the bar is 95%.")
        for result in results where result.failedOnPhone {
            XCTAssertEqual(result.outcome, .passed,
                           "\(result.id) failed on the owner's phone and must pass: \(result.problems.joined(separator: " | "))")
        }
        let passing = Set(results.filter { $0.outcome == .passed }.map(\.id))
        for id in Self.passedBefore() where !passing.contains(id) {
            let problems = results.first { $0.id == id }?.problems.joined(separator: " | ") ?? "not run"
            XCTFail("\(id) passed before and now does not: \(problems)")
        }
    }

    /// A setup the world cannot build fails the scenario out loud, so a "nothing found" reply can
    /// never pass because the document it should have found was never saved.
    func testABrokenSetupFailsTheScenario() async throws {
        let json = """
            {"id": "X-1", "priority": "P1", "title": "broken setup",
             "setup": {"documents": [{"kind": "pasport", "title": "Passport"},
                                     {"kind": "pan", "person": "Wife", "title": "PAN card"}]},
             "turns": [{"say": "show wife's passport", "expect": {"has": ["no passport", "wife"]}}]}
            """
        let scenario = try JSONDecoder().decode(Scenario.self, from: Data(json.utf8))
        let result = await ScenarioRunner.run(scenario, capability: "Setup", model: .scripted)
        XCTAssertEqual(result.outcome, .failed, result.problems.joined(separator: " | "))
        XCTAssertTrue(result.problems.contains { $0.contains("unknown kind \"pasport\"") }, result.problems.joined(separator: " | "))
        XCTAssertTrue(result.problems.contains { $0.contains("not in the family list") }, result.problems.joined(separator: " | "))
    }

    /// The ids that passed when the suite was first run on the code before any fix.
    static func passedBefore() -> [String] {
        guard let url = Bundle(for: AideSession.self).url(forResource: "passed-before", withExtension: "txt"),
              let text = try? String(contentsOf: url, encoding: .utf8)
        else { return [] }
        return text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { $0.hasPrefix("S-") }
    }

    private func report(_ summary: String) {
        print(summary)
        let attachment = XCTAttachment(string: summary)
        attachment.name = "Conversation scenarios"
        attachment.lifetime = .keepAlways
        add(attachment)
        if let path = ProcessInfo.processInfo.environment["SCENARIO_SUMMARY"], !path.isEmpty {
            try? summary.write(toFile: path, atomically: true, encoding: .utf8)
        }
    }
}
