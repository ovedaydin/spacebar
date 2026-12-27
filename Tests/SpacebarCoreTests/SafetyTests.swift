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

    /// A folder holding only another folder is the same size: both would count the same space twice.
    func testNestedDuplicateFoldersCountOnce() throws {
        let fixture = try Fixture()
        // A long name inside one copy, a deep path to the other.
        for copy in ["one", "two/some/deeper/place"] { try fixture.file("\(copy)/roads/a/b/c/data", bytes: 3_000_000) }
        for _ in 0..<5 {
            let groups = DuplicateFolders.find(home: fixture.root, minSize: 1_000_000)
            XCTAssertEqual(groups.count, 1)
            XCTAssertEqual(groups.first?.keep.lastPathComponent, "one", "the outermost folder")
        }
        // A third copy of only the inner folder, with a shorter path than the others.
        try fixture.file("r/a/b/c/data", bytes: 3_000_000)
        let paths = DuplicateFolders.find(home: fixture.root, minSize: 1_000_000).flatMap { [$0.keep.path] + $0.copies.map(\.url.path) }
        for path in paths { XCTAssertFalse(paths.contains { $0.hasPrefix(path + "/") }, path) }
    }

    func testFolderWalkSeesWhatFileManagerSees() throws {
        let fixture = try Fixture()
        for index in 0..<300 { try fixture.file("many/file \(index) ü", bytes: index) }
        try fixture.file("a/.hidden/x", bytes: 5)
        try fixture.file("a/b/c/deep", bytes: 200_000)
        try fixture.file("App.app/Contents/x", bytes: 1)
        try FileManager.default.createSymbolicLink(at: fixture.root.appendingPathComponent("loop"), withDestinationURL: fixture.root)
        let lock = NSLock()
        var found: [String: Int64] = [:]
        var packages: [String] = []
        FolderWalk.walk(fixture.root, cancel: nil) { folder in
            lock.withLock {
                for entry in folder.entries where entry.kind == .file { found[folder.path(entry)] = entry.size }
                packages += folder.entries.filter { FolderWalk.isPackage($0, in: folder) }.map(\.name)
            }
            return folder.entries
        }
        XCTAssertEqual(packages, ["App.app"])
        var expected: [String: Int64] = [:]
        for path in try FileManager.default.subpathsOfDirectory(atPath: fixture.root.path) {
            let url = fixture.root.appendingPathComponent(path)
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            if values.isRegularFile == true { expected[url.path] = Int64(values.fileSize ?? 0) }
        }
        XCTAssertEqual(found.count, 303)
        XCTAssertEqual(found, expected)
    }

    func testFileContents() throws {
        let fixture = try Fixture()
        for size in [0, 1, 70_000, 1 << 20, (1 << 20) + 1, 3_000_000] {
            let a = try fixture.file("a", bytes: size), b = try fixture.file("b", bytes: size)
            XCTAssertTrue(FileContents.areEqual(a.path, b.path, size: Int64(size)), "\(size)")
            XCTAssertEqual(DuplicateFinder.hash(a, partial: false), DuplicateFinder.hash(b, partial: false))
            try fixture.file("b", bytes: size + 1)
            XCTAssertFalse(FileContents.areEqual(a.path, b.path, size: Int64(size)), "\(size) and one more")
            var read = 0
            XCTAssertTrue(FileContents.read(a.path) { read += $0.count })
            XCTAssertEqual(read, size)
            read = 0
            XCTAssertTrue(FileContents.readEnds(a.path) { read += $0.count })
            XCTAssertEqual(read, min(size, 128 * 1024))
        }
        XCTAssertFalse(FileContents.areEqual("/no/such", "/no/such", size: 0))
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
