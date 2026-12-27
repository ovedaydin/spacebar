import Metal
import SceneKit
@testable import Spacebar
@testable import SpacebarCore
import XCTest

final class SpaceLayoutTests: XCTestCase {
    private func bodies(planets: Int, outer: Int, ringed: Bool = false) -> [SpaceLayout.Body] {
        (0..<planets).map { index in
            let radius = SpaceLayout.planetRadius(bytes: Int64(1) << (24 + index * 2))
            return .init(id: "p\(index)", radius: radius, envelope: ringed && index % 2 == 0 ? radius * SpaceLook.ringOuter : radius, isPlanet: true)
        } + (0..<outer).map { .init(id: "o\($0)", radius: SpaceLayout.outerWorldRadius, envelope: SpaceLayout.outerWorldRadius, isPlanet: false) }
    }

    func testNothingOverlapsWhateverWasScanned() {
        for planets in 0...SpaceLayout.maxPlanets {
            for outer in [0, 1, 2, 7, 14, 22, 60] {
                for ringed in [false, true] {
                    let all = bodies(planets: planets, outer: outer, ringed: ringed)
                    let slots = SpaceLayout.slots(for: all)
                    XCTAssertEqual(Set(slots.map(\.id)), Set(all.map(\.id)), "every world is reachable")
                    for (index, a) in slots.enumerated() {
                        XCTAssertGreaterThan(a.orbitRadius - a.envelope, SpaceLayout.sunRadius * SpaceLayout.trashBelt.upperBound)
                        for b in slots[(index + 1)...] {
                            // Orbits turn at different speeds, so different orbits must be apart at any angle.
                            let apart = a.orbit == b.orbit ? simd_distance(a.position, b.position) : abs(a.orbitRadius - b.orbitRadius)
                            XCTAssertGreaterThan(apart, a.envelope + b.envelope, "\(a.id) and \(b.id), \(planets)+\(outer)")
                        }
                    }
                }
            }
        }
    }

    func testSizesGrowSlowlyAndStayInRange() {
        let sizes: [Int64] = [0, 1, 10_000_000, 50_000_000, 1_000_000_000, 40_000_000_000, 200_000_000_000, 9_000_000_000_000]
        let radii = sizes.map(SpaceLayout.planetRadius)
        XCTAssertEqual(radii, radii.sorted())
        XCTAssertTrue(radii.allSatisfy(SpaceLayout.planetRadii.contains))
        // 50 MB is still a third of the size of 200 GB, not a four-thousandth.
        XCTAssertGreaterThan(radii[3] / radii[6], 0.33)
        XCTAssertEqual(SpaceLayout.trashPieces(bytes: 0), 0)
        XCTAssertGreaterThanOrEqual(SpaceLayout.trashPieces(bytes: 1), 5)
        XCTAssertLessThanOrEqual(SpaceLayout.trashPieces(bytes: .max), 26)
    }

    func testJunkPiecesDontTouchEachOtherOrThePlanet() {
        let biggest = SpaceLayout.junkRadius(bytes: .max)
        for count in 1...SpaceLayout.maxJunk {
            let slots = SpaceLayout.junkSlots(count: count)
            XCTAssertEqual(slots.count, count)
            XCTAssertEqual(slots[0].angle, 0, "the largest is in front")
            let points = slots.map { SIMD3(sin($0.angle) * $0.distance, $0.height, cos($0.angle) * $0.distance) }
            for (index, a) in points.enumerated() {
                XCTAssertGreaterThan(simd_length(a), 1 + biggest)
                for b in points[(index + 1)...] { XCTAssertGreaterThan(simd_distance(a, b), biggest * 2, "\(count) pieces") }
            }
        }
    }
}

final class SpaceProgressTests: XCTestCase {
    private func record(freed: Int64 = 0, trashed: Int64 = 0, source: CleaningRecord.Source = .app, path: String = "/Users/me/x",
                        inTrash: Bool = false) -> CleaningRecord {
        CleaningRecord(date: Date(), source: source, freedBytes: freed, trashedBytes: trashed, photos: 0,
                       items: [.init(name: "x", original: path, trashed: inTrash ? "/Users/me/.Trash/x" : nil, bytes: freed + trashed)])
    }

    func testRanksFollowBytesCleaned() {
        XCTAssertEqual(SpaceProgress(history: []).rank, .cadet)
        for rank in SpaceProgress.Rank.allCases where rank != .cadet {
            XCTAssertEqual(SpaceProgress(history: [record(freed: rank.threshold - 1)]).rank.rawValue, rank.rawValue - 1)
            XCTAssertEqual(SpaceProgress(history: [record(freed: rank.threshold)]).rank, rank)
        }
        let both = SpaceProgress(history: [record(freed: 600_000_000), record(trashed: 400_000_000)])
        XCTAssertEqual(both.bytes, 1_000_000_000)
        XCTAssertEqual(both.rank, .pilot)
        XCTAssertEqual(both.fraction, 0, accuracy: 0.0001)
        XCTAssertEqual(SpaceProgress(history: [record(freed: 3_000_000_000)]).fraction, 0.5, accuracy: 0.0001)
        XCTAssertEqual(SpaceProgress(history: [record(freed: .max / 2)]).fraction, 1)
    }

    func testAchievementsComeFromHistory() {
        XCTAssertEqual(SpaceProgress(history: []).earned, [])
        XCTAssertEqual(SpaceProgress(history: [record(freed: 5_000_000, path: "/Users/me/Library/Caches/a")]).earned, [.firstClean, .smallStep, .caches])
        XCTAssertEqual(SpaceProgress(history: [record(freed: 5_000_000_000, source: .automatic, path: "/Users/me/Library/Logs/a")]).earned,
                       [.firstClean, .logs, .autopilot])
        XCTAssertEqual(SpaceProgress(history: [record(trashed: 200_000_000, source: .explorer, inTrash: true)]).earned, [.firstClean, .wayBack, .explorer])
        XCTAssertEqual(SpaceProgress(history: [record(trashed: 200_000_000, source: .uninstall)]).earned, [.firstClean, .farewell])
        // A record in which nothing was removed earns nothing.
        let empty = CleaningRecord(date: Date(), source: .app, freedBytes: 0, trashedBytes: 0, photos: 0, items: [])
        XCTAssertEqual(SpaceProgress(history: [empty]).earned, [])
    }
}

/// Draws the real scene off screen with made-up worlds. Set SPACE_SNAPSHOTS to a folder to keep the pictures.
final class SpaceSceneTests: XCTestCase {
    private var renderer: SCNRenderer!
    private var engine: SpaceEngine!
    private var time = 100.0
    private let size = CGSize(width: 1400, height: 900)

    override func setUpWithError() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no GPU") }
        renderer = SCNRenderer(device: device, options: nil)
        engine = SpaceEngine()
        renderer.scene = engine.scene
        renderer.pointOfView = engine.cameraNode
        renderer.overlaySKScene = engine.overlay
        engine.post { $0.size = self.size; $0.scale = 1 }
    }

    private func run(_ seconds: Double) {
        for _ in 0..<Int(seconds * 30) { time += 1.0 / 30; engine.advance(to: time) }
    }

    @discardableResult
    private func snapshot(_ name: String) -> NSImage {
        SCNTransaction.flush()
        let image = renderer.snapshot(atTime: time, with: size, antialiasingMode: .multisampling4X)
        if let folder = ProcessInfo.processInfo.environment["SPACE_SNAPSHOTS"], let tiff = image.tiffRepresentation {
            try? NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:])?
                .write(to: URL(fileURLWithPath: folder).appendingPathComponent(name + ".png"))
        }
        return image
    }

    private func world(place: String? = nil, outcome: SpaceWorld.Outcome? = nil, without removed: Set<URL> = []) -> SpaceWorld {
        let found: [(String, String, Int64)] = [("caches", "App Caches", 18_400_000_000), ("xcode", "Xcode Build Data", 64_000_000_000),
                                                ("devcaches", "Developer Caches", 31_000_000_000), ("logs", "Logs & Crash Reports", 420_000_000),
                                                ("large", "Large Files", 120_000_000_000), ("browsers", "Browser Data", 3_100_000_000),
                                                ("installers", "macOS Installers", 13_000_000_000), ("docker", "Docker", 22_000_000_000),
                                                ("archives", "Xcode Archives", 900_000_000)]
        var world = SpaceWorld()
        world.planets = found.map { .init(id: $0.0, name: $0.1, caption: ByteFormat.string($0.2), bytes: $0.2, state: .littered, isPlanet: true) }
        let others: [(String, String, SpaceWorld.PlanetState)] = [("mail", "Mail", .clear), ("messages", "Messages Attachments", .clear), ("snapshots", "Time Machine Snapshots", .clear),
                      ("duplicates", "Duplicate Files", .uncharted), ("photos", "Similar Photos & Videos", .uncharted), ("forgotten", "Forgotten Files", .uncharted),
                      ("projects", "Project Build Files", .scanning), ("icloud", "Keep in the Cloud Only", .uncharted), ("backups", "iPhone & iPad Backups", .clear)]
        world.planets += others.map { .init(id: $0.0, name: $0.1, caption: SpaceWorld.caption($0.2, bytes: 0), bytes: 0, state: $0.2) }
        world.diskName = "Macintosh HD"
        world.diskCaption = "212 GB available"
        world.diskUsed = 0.78
        world.trashName = "Trash"
        world.trashCaption = "6.2 GB"
        world.trashBytes = 6_200_000_000
        world.place = place
        world.outcome = outcome
        if place != nil {
            let names = ["DerivedData", "iOS 17.4 Device Support", "Spotify", "Google Chrome", "node-gyp", "Homebrew", "pip", "Figma", "Slack", "Yarn"]
            let all = (0..<24).map { index -> SpaceWorld.Junk in
                let bytes = Int64(9_000_000_000) >> Int64(index)
                let locked = index == 3
                return SpaceWorld.Junk(id: URL(fileURLWithPath: "/x/\(index)"), name: names[index % names.count],
                                       caption: locked ? "Google Chrome is running. Quit it first." : ByteFormat.string(bytes),
                                       bytes: bytes, state: locked ? .locked : index % 3 == 0 ? .targeted : .idle)
            }
            world.junk = all.filter { !removed.contains($0.id) }
        }
        return world
    }

    func testDrawsTheSystemAPlanetAndACleaning() throws {
        engine.post { $0.world = self.world() }
        run(2)
        snapshot("system")
        XCTAssertNotNil(engine.spot(of: .planet("caches")))
        let everything = world().planets.compactMap { engine.spot(of: .planet($0.id)) }
        XCTAssertEqual(everything.count, world().planets.count, "every world can be clicked")

        for id in ["devcaches", "caches", "large", "logs", "archives", "mail", "photos"] {
            engine.post { $0.world = self.world(place: id) }
            run(4)
            snapshot("planet-\(id)")
        }
        engine.post { $0.world = self.world(place: SpaceWorld.trashID) }
        run(4)
        snapshot("sun")

        engine.post { $0.world = self.world(place: "xcode") }
        run(4)
        snapshot("planet-xcode")
        // Piece 6 was targeted too, but the report says it wasn't removed.
        let gone = Set([0, 9, 12, 15].map { URL(fileURLWithPath: "/x/\($0)") })
        engine.post { $0.world = self.world(place: "xcode", outcome: .init(id: UUID(), simulated: false, removed: gone), without: gone) }
        for frame in 0..<4 {
            run(0.3)
            snapshot("clean-\(frame)")
        }
        run(3)
        XCTAssertNil(engine.spot(of: .junk(URL(fileURLWithPath: "/x/0"))))
        XCTAssertNotNil(engine.spot(of: .junk(URL(fileURLWithPath: "/x/6"))), "skipped pieces stay")
        snapshot("after")
    }

    func testASimulationRemovesNothing() {
        engine.post { $0.world = self.world(place: "xcode") }
        run(4)
        let id = URL(fileURLWithPath: "/x/0")
        XCTAssertNotNil(engine.spot(of: .junk(id)))
        engine.post { $0.world = self.world(place: "xcode", outcome: .init(id: UUID(), simulated: true, removed: [])) }
        run(0.5)
        snapshot("simulation")
        run(4)
        XCTAssertNotNil(engine.spot(of: .junk(id)))
    }

    func testReduceMotionCutsInsteadOfFlying() {
        engine.post { $0.reduceMotion = true; $0.world = self.world() }
        run(0.2)
        let before = engine.cameraNode.simdPosition
        run(2)
        XCTAssertEqual(engine.cameraNode.simdPosition, before, "nothing drifts")
        engine.post { $0.world = self.world(place: "xcode") }
        run(0.1)
        XCTAssertEqual(engine.cameraNode.simdPosition, before, "the camera waits until the picture is dark")
        run(0.2)
        let after = engine.cameraNode.simdPosition
        XCTAssertNotEqual(after, before)
        run(1)
        XCTAssertEqual(engine.cameraNode.simdPosition, after)
        let gone = URL(fileURLWithPath: "/x/0")
        XCTAssertNotNil(engine.spot(of: .junk(gone)))
        engine.post { $0.world = self.world(place: "xcode", outcome: .init(id: UUID(), simulated: false, removed: [gone]), without: [gone]) }
        run(0.2)
        XCTAssertNil(engine.spot(of: .junk(gone)))
    }

    func testTheEngineIsFreedWithItsPage() {
        weak var freed: SpaceEngine?
        autoreleasepool {
            var view: SpaceSceneNSView? = MainActor.assumeIsolated { SpaceSceneNSView() }
            MainActor.assumeIsolated {
                view?.show(self.world(), insets: NSEdgeInsets(), reduceMotion: false, pointedAt: nil)
                freed = view?.delegate as? SpaceEngine
                XCTAssertNotNil(freed)
                view?.shutDown()
            }
            view = nil
        }
        // SceneKit lets go of a view on the next turns of the run loop.
        let deadline = Date().addingTimeInterval(8)
        while freed != nil && Date() < deadline { autoreleasepool { _ = RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.1)) } }
        XCTAssertNil(freed)
    }
}
