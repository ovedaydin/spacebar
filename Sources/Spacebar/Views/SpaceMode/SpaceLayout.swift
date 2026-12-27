import Foundation
import simd

/// Where everything in Space Mode goes and how big it is. Pure math, so tests can prove that
/// no two worlds ever touch, whatever was scanned.
enum SpaceLayout {
    static let sunRadius: Float = 2.7
    /// Trash floats between the sun and the first orbit.
    static let trashBelt: ClosedRange<Float> = 1.75...2.45
    static let planetRadii: ClosedRange<Float> = 0.62...1.75
    static let outerWorldRadius: Float = 0.42
    /// More than this many big planets gets crowded; the rest become small outer worlds.
    static let maxPlanets = 9
    /// Most pieces of junk shown around one planet.
    static let maxJunk = 36
    private static let gap: Float = 0.9

    /// Radius for a size in bytes. Logarithmic, so 50 MB stays visible next to 200 GB.
    static func planetRadius(bytes: Int64) -> Float {
        scaled(bytes, from: 10_000_000, to: 200_000_000_000, in: planetRadii)
    }

    /// Radius of a piece of junk, relative to its planet's radius.
    static func junkRadius(bytes: Int64) -> Float {
        scaled(bytes, from: 100_000, to: 50_000_000_000, in: 0.075...0.17)
    }

    /// How many pieces of loose trash to draw for this much in the Trash.
    static func trashPieces(bytes: Int64) -> Int {
        guard bytes > 0 else { return 0 }
        return Int(scaled(bytes, from: 1_000_000, to: 100_000_000_000, in: 5...26).rounded())
    }

    private static func scaled(_ bytes: Int64, from low: Double, to high: Double, in range: ClosedRange<Float>) -> Float {
        let value = min(max(Double(bytes), low), high)
        let t = Float(log(value / low) / log(high / low))
        return range.lowerBound + (range.upperBound - range.lowerBound) * t
    }

    struct Body: Equatable {
        let id: String
        let radius: Float
        /// Space it needs around its center: its radius, or its ring's.
        let envelope: Float
        let isPlanet: Bool
    }

    struct Slot: Equatable {
        let id: String
        let radius: Float
        let envelope: Float
        let orbit: Int
        let orbitRadius: Float
        /// Angle on its orbit at time zero.
        let angle: Float

        var position: SIMD3<Float> { SpaceLayout.position(orbitRadius: orbitRadius, angle: angle) }
    }

    static func position(orbitRadius: Float, angle: Float) -> SIMD3<Float> {
        SIMD3(cos(angle) * orbitRadius, 0, sin(angle) * orbitRadius)
    }

    /// Puts big planets on up to three orbits and the small outer worlds on belts around them.
    /// Everything on one orbit moves at the same speed, so bodies that start apart stay apart.
    static func slots(for bodies: [Body]) -> [Slot] {
        let planets = bodies.filter(\.isPlanet)
        let outer = bodies.filter { !$0.isPlanet }
        var orbits = split(planets, capacities: planets.count <= 2 ? [2] : planets.count <= 5 ? [2, 3] : [2, 3, 4])
        orbits += split(outer, capacities: Array(repeating: 16, count: outer.count / 16 + 1))
        orbits.removeAll(where: \.isEmpty)

        var slots: [Slot] = []
        var edge = sunRadius * trashBelt.upperBound
        for (index, members) in orbits.enumerated() {
            let widest = members.map(\.envelope).max() ?? 0
            var radius = edge + gap * 0.6 + widest
            // Neighbors on the same orbit must fit side by side.
            if members.count > 1 {
                let needed = (2 * widest + gap) / (2 * sin(.pi / Float(members.count)))
                radius = max(radius, needed)
            }
            // Each orbit starts turned a little, so planets don't line up.
            let start = Float(index) * 1.05 + 0.55
            for (place, body) in members.enumerated() {
                let angle = start + 2 * .pi * Float(place) / Float(members.count)
                slots.append(Slot(id: body.id, radius: body.radius, envelope: body.envelope, orbit: index,
                                  orbitRadius: radius, angle: angle))
            }
            edge = radius + widest
        }
        return slots
    }

    /// Splits in order, filling each orbit up to its capacity; the last takes what's left.
    private static func split(_ bodies: [Body], capacities: [Int]) -> [[Body]] {
        var rest = bodies[...]
        return capacities.enumerated().map { index, capacity in
            let taken = index == capacities.count - 1 ? rest : rest.prefix(capacity)
            rest = rest.dropFirst(taken.count)
            return Array(taken)
        }
    }

    struct JunkSlot: Equatable {
        /// Distance from the planet's center, in planet radii.
        let distance: Float
        let angle: Float
        let height: Float
    }

    /// A belt of junk: evenly spaced, the first (largest) in front, then alternating left and right.
    static func junkSlots(count: Int, belt: ClosedRange<Float> = 1.75...2.5) -> [JunkSlot] {
        (0..<max(0, count)).map { index in
            let side: Float = index % 2 == 0 ? 1 : -1
            let step = Float((index + 1) / 2) * side
            let lane = Float((index * 5) % 3) / 2
            return JunkSlot(distance: belt.lowerBound + (belt.upperBound - belt.lowerBound) * lane,
                            angle: 2 * .pi * step / Float(count),
                            height: (Float((index * 7) % 5) / 4 - 0.5) * 0.7)
        }
    }

    /// The same small number for an id on every launch (Swift's hashes change), for looks.
    static func seed(_ id: String) -> UInt32 {
        id.utf8.reduce(2_166_136_261) { ($0 ^ UInt32($1)) &* 16_777_619 }
    }
}
