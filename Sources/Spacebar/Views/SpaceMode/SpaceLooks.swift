import simd

/// How a planet looks: which surface it has, its colors, and whether it has a ring.
struct SpaceLook: Equatable {
    enum Surface: Float { case rock = 0, gas = 1, living = 2, ice = 3, lava = 4, uncharted = 5, scanning = 6 }

    var surface: Surface
    var a: SIMD3<Float>
    var b: SIMD3<Float>
    var c: SIMD3<Float>
    var air: SIMD3<Float>
    var ring = false

    /// Outer edge of a ring, in planet radii, and where it starts.
    static let ringOuter: Float = 2.05
    static let ringInner: Float = 1.34

    static func of(_ planet: SpaceWorld.Planet) -> SpaceLook {
        switch planet.state {
        case .uncharted:
            return SpaceLook(surface: .uncharted, a: [0.24, 0.62, 0.95], b: .zero, c: .zero, air: [0.06, 0.20, 0.36])
        case .scanning:
            return SpaceLook(surface: .scanning, a: [0.25, 0.95, 0.85], b: .zero, c: .zero, air: [0.08, 0.36, 0.34])
        case .clear:
            // Nothing left to clean: a world where things grow again.
            return SpaceLook(surface: .living, a: [0.03, 0.20, 0.42], b: [0.10, 0.34, 0.10], c: [0.36, 0.34, 0.16], air: [0.25, 0.75, 0.70])
        case .littered:
            return known[planet.id] ?? spare[Int(SpaceLayout.seed(planet.id) % UInt32(spare.count))]
        }
    }

    /// Each built-in category keeps its own look, so you can learn to recognize it.
    private static let known: [String: SpaceLook] = [
        // Hot: rebuilt all the time.
        "caches": SpaceLook(surface: .lava, a: [0.10, 0.05, 0.05], b: [0.26, 0.13, 0.10], c: [1.0, 0.30, 0.05], air: [0.85, 0.30, 0.12]),
        "devcaches": SpaceLook(surface: .gas, a: [0.72, 0.47, 0.26], b: [0.90, 0.74, 0.52], c: [0.55, 0.24, 0.12], air: [0.70, 0.50, 0.30], ring: true),
        "xcode": SpaceLook(surface: .gas, a: [0.10, 0.26, 0.62], b: [0.25, 0.52, 0.88], c: [0.72, 0.86, 1.0], air: [0.20, 0.45, 1.0]),
        "logs": SpaceLook(surface: .rock, a: [0.30, 0.25, 0.21], b: [0.52, 0.44, 0.36], c: [0.22, 0.18, 0.17], air: [0.22, 0.18, 0.14]),
        "archives": SpaceLook(surface: .ice, a: [0.34, 0.50, 0.66], b: [0.70, 0.82, 0.92], c: [0.10, 0.26, 0.48], air: [0.35, 0.60, 0.90]),
        "backups": SpaceLook(surface: .gas, a: [0.50, 0.55, 0.62], b: [0.78, 0.80, 0.82], c: [0.36, 0.44, 0.56], air: [0.50, 0.60, 0.75], ring: true),
        "installers": SpaceLook(surface: .rock, a: [0.44, 0.17, 0.10], b: [0.72, 0.34, 0.18], c: [0.30, 0.12, 0.09], air: [0.60, 0.28, 0.16]),
        "large": SpaceLook(surface: .gas, a: [0.46, 0.20, 0.52], b: [0.78, 0.44, 0.66], c: [0.96, 0.76, 0.70], air: [0.70, 0.36, 0.80]),
        "forgotten": SpaceLook(surface: .rock, a: [0.38, 0.33, 0.24], b: [0.62, 0.55, 0.38], c: [0.24, 0.24, 0.20], air: [0.42, 0.36, 0.22]),
        "browsers": SpaceLook(surface: .ice, a: [0.10, 0.42, 0.50], b: [0.40, 0.76, 0.78], c: [0.90, 1.0, 0.98], air: [0.20, 0.72, 0.80]),
        "simulators": SpaceLook(surface: .rock, a: [0.22, 0.24, 0.34], b: [0.44, 0.46, 0.60], c: [0.14, 0.14, 0.24], air: [0.24, 0.28, 0.50]),
        "docker": SpaceLook(surface: .gas, a: [0.04, 0.34, 0.50], b: [0.12, 0.58, 0.74], c: [0.60, 0.92, 0.96], air: [0.12, 0.62, 0.86]),
        "apps": SpaceLook(surface: .rock, a: [0.28, 0.36, 0.26], b: [0.50, 0.58, 0.38], c: [0.20, 0.22, 0.18], air: [0.30, 0.46, 0.28]),
        "duplicates": SpaceLook(surface: .gas, a: [0.60, 0.62, 0.30], b: [0.84, 0.82, 0.54], c: [0.40, 0.46, 0.20], air: [0.56, 0.60, 0.30]),
        "devtools": SpaceLook(surface: .lava, a: [0.05, 0.07, 0.11], b: [0.15, 0.18, 0.26], c: [0.16, 0.62, 1.0], air: [0.16, 0.46, 0.90]),
        "aitools": SpaceLook(surface: .lava, a: [0.08, 0.04, 0.12], b: [0.22, 0.13, 0.30], c: [0.85, 0.35, 1.0], air: [0.55, 0.24, 0.85]),
        "projects": SpaceLook(surface: .ice, a: [0.42, 0.36, 0.56], b: [0.74, 0.68, 0.86], c: [0.24, 0.14, 0.44], air: [0.46, 0.36, 0.80]),
        "leftovers": SpaceLook(surface: .rock, a: [0.34, 0.20, 0.26], b: [0.56, 0.38, 0.42], c: [0.20, 0.12, 0.16], air: [0.42, 0.22, 0.30]),
    ]

    private static let spare: [SpaceLook] = [
        known["logs"]!, known["backups"]!, known["large"]!, known["archives"]!, known["browsers"]!, known["forgotten"]!,
        known["duplicates"]!, known["projects"]!,
    ]
}
