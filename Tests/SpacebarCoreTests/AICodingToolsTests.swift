@testable import SpacebarCore
import XCTest

final class AICodingToolsTests: XCTestCase {
    private func tools(_ fixture: Fixture, running: Set<String> = [], in days: Double) -> [String: CleanCategory.Candidate] {
        let tools = AICodingTools(home: fixture.root, temporary: fixture.root.appendingPathComponent("tmp"),
                                  now: Date().addingTimeInterval(days * 86400), running: running) {
            BulkScanner().measure($0, cancel: nil)
        }
        let root = fixture.root.resolvingSymlinksInPath().path + "/"
        return Dictionary(uniqueKeysWithValues: tools.candidates().map {
            ($0.url.resolvingSymlinksInPath().path.replacingOccurrences(of: root, with: ""), $0)
        })
    }

    func testOnlyIdleThrowawayFilesAreSuggested() throws {
        let fixture = try Fixture()
        try fixture.file("tmp/-Users-me-app/session/scratchpad/a", bytes: 2 << 20)
        try fixture.file("tmp/-Users-me-app/tiny/a", bytes: 100)
        try fixture.file(".codex/.tmp/git-abc/pack", bytes: 2 << 20)
        try fixture.file(".codex/.tmp/plugins/pack", bytes: 2 << 20)
        try fixture.file(".claude/projects/-app/talk.jsonl", bytes: 21 << 20)
        try fixture.file(".claude/projects/-app/memory/notes.md", bytes: 21 << 20)
        try fixture.file(".claude/plugins/big", bytes: 21 << 20)
        try fixture.file(".codex/auth.json", bytes: 21 << 20)
        try fixture.file(".codex/sessions/2026/11/02/talk.jsonl", bytes: 21 << 20)
        try fixture.file(".gemini/antigravity/conversations/talk.pb", bytes: 21 << 20)
        // Another profile that shares the conversations through a link.
        _ = try fixture.folder(".claude-work")
        try FileManager.default.createSymbolicLink(at: fixture.root.appendingPathComponent(".claude-work/projects"),
                                                   withDestinationURL: fixture.root.appendingPathComponent(".claude/projects"))

        let junk: Set<String> = ["tmp/-Users-me-app/session", ".codex/.tmp/git-abc"]
        let history: Set<String> = [".claude/projects/-app/talk.jsonl", ".codex/sessions/2026/11",
                                    ".gemini/antigravity/conversations/talk.pb"]
        let today = tools(fixture, in: 0)
        XCTAssertEqual(Set(today.keys), junk.union(history))
        XCTAssertTrue(today.values.allSatisfy { $0.suggested != true })
        XCTAssertTrue(history.allSatisfy { today[$0]?.lockedReason != nil }, "may be in use")

        let later = tools(fixture, in: 8)
        XCTAssertEqual(Set(later.filter { $0.value.suggested == true }.keys), junk)
        XCTAssertTrue(history.allSatisfy { later[$0]?.lockedReason == nil })
    }

    func testOldClaudeVersions() throws {
        let fixture = try Fixture()
        let versions = ".local/share/claude/versions/"
        for version in ["2.1.9", "2.1.10", "2.1.11", "2.1.12"] { try fixture.file(versions + version, bytes: 4096) }
        XCTAssertTrue(tools(fixture, in: 0).isEmpty, "the one in use isn't known")

        _ = try fixture.folder(".local/bin")
        try FileManager.default.createSymbolicLink(at: fixture.root.appendingPathComponent(".local/bin/claude"),
                                                   withDestinationURL: fixture.root.appendingPathComponent(versions + "2.1.11"))
        let found = tools(fixture, running: [fixture.root.appendingPathComponent(versions + "2.1.9").resolvingSymlinksInPath().path], in: 0)
        XCTAssertEqual(Set(found.keys), [versions + "2.1.9", versions + "2.1.10"])
        XCTAssertEqual(found[versions + "2.1.10"]?.suggested, true)
        XCTAssertNotNil(found[versions + "2.1.9"]?.lockedReason, "still running")
    }

    func testRunningProgramsIncludeThisOne() {
        XCTAssertFalse(AICodingTools.runningPrograms().isEmpty)
    }

    func testOnlyClaudeSessionFoldersOutsideHome() throws {
        let fm = FileManager.default
        let project = AICodingTools.claudeTemporary.appendingPathComponent("spacebar-test-\(UUID().uuidString)")
        let session = project.appendingPathComponent("session")
        try fm.createDirectory(at: session.appendingPathComponent("tasks"), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: project) }
        let link = project.appendingPathComponent("link")
        try fm.createSymbolicLink(at: link, withDestinationURL: fm.homeDirectoryForCurrentUser)

        func allowed(_ url: URL) -> Bool { PathRules.isDeletable(url, kind: .aiToolTemp) }
        XCTAssertTrue(allowed(session))
        XCTAssertFalse(PathRules.isDeletable(session), "only as this kind")
        XCTAssertFalse(allowed(project))
        XCTAssertFalse(allowed(session.appendingPathComponent("tasks")))
        XCTAssertFalse(allowed(link))
        XCTAssertFalse(allowed(link.appendingPathComponent("Documents")), "a link out of the temporary folder")
        XCTAssertFalse(allowed(AICodingTools.claudeTemporary))
        XCTAssertFalse(allowed(fm.homeDirectoryForCurrentUser.appendingPathComponent("Documents/x")))
        XCTAssertFalse(allowed(project.appendingPathComponent("missing")))
    }
}
