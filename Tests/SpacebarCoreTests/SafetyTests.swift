@testable import SpacebarCore
import XCTest

/// Cases where a wrong answer would offer or remove something it shouldn't.
final class SafetyTests: XCTestCase {
    private let home = FileManager.default.homeDirectoryForCurrentUser

    func testPathSet() {
        let set = PathSet(["/a/b", "/a/b/c/d", "/x"])
        XCTAssertEqual(set.nearest("/a/b"), "/a/b")
        XCTAssertEqual(set.nearest("/a/b/c/d/e"), "/a/b/c/d")
        XCTAssertNil(set.nearest("/a/bc"), "not a path prefix")
        XCTAssertNil(set.enclosing("/a/b"))
        XCTAssertTrue(set.touches("/a"))
        XCTAssertTrue(set.touches("/a/b/z"))
        XCTAssertFalse(set.touches("/b"))
        XCTAssertTrue(set.isOrHolds("/a/b/c"))
        XCTAssertFalse(set.isOrHolds("/a/b/z"))
    }

    func testUnreadableFilesAreNotDuplicates() throws {
        let fixture = try Fixture()
        let urls = try ["a", "b"].map { try fixture.file($0, bytes: 2_000_000, byte: 1) }
        let other = try fixture.file("c", bytes: 2_000_000, byte: 2)
        let same = { DuplicateFinder.find(home: fixture.root, minSize: 1 << 20, cancel: nil).flatMap(\.copies).count }
        XCTAssertEqual(same(), 1)
        // Two different files that can't be read must not look the same.
        for url in [urls[1], other] { chmod(url.path, 0) }
        defer { for url in [urls[1], other] { chmod(url.path, 0o644) } }
        XCTAssertEqual(same(), 0)
    }

    func testFolderCopiesMustMatchCompletely() throws {
        let fixture = try Fixture()
        for folder in ["a", "b"] { try fixture.file("\(folder)/data", bytes: 3_000_000) }
        let a = fixture.root.appendingPathComponent("a"), b = fixture.root.appendingPathComponent("b")
        XCTAssertTrue(DuplicateFolders.sameContents(a, b))
        try fixture.file("b/.DS_Store", bytes: 10)
        XCTAssertTrue(DuplicateFolders.sameContents(a, b), "Finder's own files don't count")

        let hidden = try fixture.file("b/.env", bytes: 10)
        XCTAssertFalse(DuplicateFolders.sameContents(a, b), "a hidden file only one has")
        try FileManager.default.removeItem(at: hidden)

        // One byte in the middle.
        let handle = try FileHandle(forWritingTo: b.appendingPathComponent("data"))
        try handle.seek(toOffset: 1_500_000)
        handle.write(Data([1]))
        try handle.close()
        XCTAssertFalse(DuplicateFolders.sameContents(a, b))
    }

    func testFoldersHoldingProtectedDataStay() throws {
        for rule in ["Library/Keychains", "Library/Preferences"] {
            XCTAssertNotNil(PathRules.protectedContentsReason([String(rule.split(separator: "/")[0]).lowercased()]), rule)
        }
        XCTAssertNil(PathRules.protectedContentsReason(["documents"]))
    }

    func testAgentsOfSimilarlyNamedAppsStay() {
        func belongs(_ name: String) -> Bool {
            AppFootprint.belongs(name, folder: "LaunchAgents", bundleID: "com.example.app", appName: "Example")
        }
        XCTAssertTrue(belongs("com.example.app.plist"))
        XCTAssertTrue(belongs("com.example.app.helper.plist"))
        XCTAssertFalse(belongs("com.example.apple.plist"))
    }

    func testClonesCountOnceUntilTheyChange() throws {
        let fixture = try Fixture()
        let original = try fixture.file("original", bytes: 8 << 20)
        let clone = fixture.root.appendingPathComponent("clone")
        guard clonefile(original.path, clone.path, 0) == 0,
              clonefile(original.path, fixture.root.appendingPathComponent("same").path, 0) == 0 else { throw XCTSkip("no clone support") }
        let handle = try FileHandle(forWritingTo: clone)
        handle.write(Data(repeating: 9, count: 2 << 20))
        try handle.synchronize()
        try handle.close()
        let total = BulkScanner().measure([fixture.root], cancel: nil)[0].allocated
        // APFS starts a new clone family for a changed file, so it counts in full; the unchanged pair counts once.
        XCTAssertEqual(total, 16 << 20)
    }

    func testChangesReachTheCategoriesThatReadThem() {
        let path = home.path
        XCTAssertTrue(CleanCategory.xcode.isAffected(by: [path + "/Library/Caches/com.apple.dt.Xcode/x"], home: path))
        XCTAssertTrue(CleanCategory.similarPhotos.isAffected(by: [path + "/Documents/Trip"], home: path))
        XCTAssertFalse(CleanCategory.xcode.isAffected(by: [path + "/Documents/x"], home: path))
    }

    func testTwoCandidatesForOneFile() throws {
        let fixture = try Fixture()
        let url = try fixture.file("a", bytes: 4096)
        let category = CleanCategory(id: "test", name: "", icon: "", summary: "", safety: .review, mode: .trash,
                                     needsFullDiskAccess: false, onDemand: false, owners: []) { _ in
            [.init(url: url, kind: .timeMachineSnapshots), .init(url: url, kind: .timeMachineSnapshots)]
        }
        XCTAssertEqual(category.scan(ScanContext(engine: BulkScanner(), runningApps: [], fullDiskAccess: false)).count, 2)
    }
}
