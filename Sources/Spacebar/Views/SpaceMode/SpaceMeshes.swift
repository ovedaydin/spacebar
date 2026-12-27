import AppKit
import SceneKit
import simd

/// Shapes and textures for Space Mode, built in code and shared by everything that uses them.
enum SpaceMeshes {
    /// Collects triangles with a color per vertex.
    struct Builder {
        private var positions: [SIMD3<Float>] = []
        private var normals: [SIMD3<Float>] = []
        private var colors: [SIMD4<Float>] = []

        mutating func triangle(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>, _ color: SIMD3<Float>) {
            let cross = simd_cross(b - a, c - a)
            let normal = simd_length(cross) > 0 ? simd_normalize(cross) : SIMD3(0, 1, 0)
            positions += [a, b, c]
            normals += [normal, normal, normal]
            let rgba = SIMD4(color, 1)
            colors += [rgba, rgba, rgba]
        }

        mutating func quad(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>, _ d: SIMD3<Float>, _ color: SIMD3<Float>) {
            triangle(a, b, c, color)
            triangle(a, c, d, color)
        }

        mutating func box(at center: SIMD3<Float>, size: SIMD3<Float>, color: SIMD3<Float>, turn: simd_quatf = .init(ix: 0, iy: 0, iz: 0, r: 1)) {
            func corner(_ x: Float, _ y: Float, _ z: Float) -> SIMD3<Float> { center + turn.act(SIMD3(x, y, z) * size / 2) }
            let c = [corner(-1, -1, -1), corner(1, -1, -1), corner(1, 1, -1), corner(-1, 1, -1),
                     corner(-1, -1, 1), corner(1, -1, 1), corner(1, 1, 1), corner(-1, 1, 1)]
            for f in [[4, 5, 6, 7], [1, 0, 3, 2], [5, 1, 2, 6], [0, 4, 7, 3], [7, 6, 2, 3], [0, 1, 5, 4]] {
                quad(c[f[0]], c[f[1]], c[f[2]], c[f[3]], color)
            }
        }

        /// A cylinder or cone section along y.
        mutating func tube(at center: SIMD3<Float>, bottom: Float, top: Float, height: Float, color: SIMD3<Float>,
                           turn: simd_quatf = .init(ix: 0, iy: 0, iz: 0, r: 1), sides: Int = 10) {
            func point(_ index: Int, _ radius: Float, _ y: Float) -> SIMD3<Float> {
                let angle = 2 * .pi * Float(index) / Float(sides)
                return center + turn.act(SIMD3(cos(angle) * radius, y, sin(angle) * radius))
            }
            let low = center + turn.act(SIMD3(0, -height / 2, 0)), high = center + turn.act(SIMD3(0, height / 2, 0))
            for i in 0..<sides {
                let a = point(i, bottom, -height / 2), b = point(i + 1, bottom, -height / 2)
                let c = point(i + 1, top, height / 2), d = point(i, top, height / 2)
                quad(a, d, c, b, color)
                triangle(low, a, b, color * 0.8)
                triangle(high, c, d, color * 0.8)
            }
        }

        /// A lumpy rock: an icosahedron split once, with every corner pushed in or out.
        mutating func rock(seed: Float, color: SIMD3<Float>) {
            let t: Float = (1 + sqrt(5)) / 2
            let v: [SIMD3<Float>] = [[-1, t, 0], [1, t, 0], [-1, -t, 0], [1, -t, 0], [0, -1, t], [0, 1, t], [0, -1, -t], [0, 1, -t],
                                     [t, 0, -1], [t, 0, 1], [-t, 0, -1], [-t, 0, 1]].map { simd_normalize($0) }
            let faces = [[0, 11, 5], [0, 5, 1], [0, 1, 7], [0, 7, 10], [0, 10, 11], [1, 5, 9], [5, 11, 4], [11, 10, 2], [10, 7, 6], [7, 1, 8],
                         [3, 9, 4], [3, 4, 2], [3, 2, 6], [3, 6, 8], [3, 8, 9], [4, 9, 5], [2, 4, 11], [6, 2, 10], [8, 6, 7], [9, 8, 1]]
            func push(_ p: SIMD3<Float>) -> SIMD3<Float> {
                let p = simd_normalize(p)
                let bump = sin(p.x * 5.1 + seed) * cos(p.y * 4.3 + seed * 2) + sin(p.z * 6.7 - seed) * 0.6
                return p * (0.82 + bump * 0.17) * SIMD3(1.15, 0.8, 0.95)
            }
            for f in faces {
                let (a, b, c) = (v[f[0]], v[f[1]], v[f[2]])
                let (ab, bc, ca) = ((a + b) / 2, (b + c) / 2, (c + a) / 2)
                for (x, y, z) in [(a, ab, ca), (b, bc, ab), (c, ca, bc), (ab, bc, ca)] {
                    let shade = 0.85 + 0.3 * abs(sin(x.x * 9 + y.y * 7 + seed))
                    triangle(push(x), push(y), push(z), color * shade)
                }
            }
        }

        func geometry() -> SCNGeometry {
            SCNGeometry(sources: [SCNGeometrySource(vertices: positions.map { SCNVector3($0.x, $0.y, $0.z) }),
                                  SCNGeometrySource(normals: normals.map { SCNVector3($0.x, $0.y, $0.z) }),
                                  SpaceMeshes.colorSource(colors)],
                        elements: [SCNGeometryElement(indices: (0..<UInt32(positions.count)).map { $0 }, primitiveType: .triangles)])
        }
    }

    fileprivate static func colorSource(_ colors: [SIMD4<Float>]) -> SCNGeometrySource {
        SCNGeometrySource(data: colors.withUnsafeBufferPointer { Data(buffer: $0) }, semantic: .color, vectorCount: colors.count,
                          usesFloatComponents: true, componentsPerVector: 4, bytesPerComponent: 4, dataOffset: 0, dataStride: 16)
    }

    /// Every ball in the scene is this one, scaled.
    static func sphere() -> SCNGeometry {
        let sphere = SCNSphere(radius: 1)
        sphere.segmentCount = 72
        return sphere
    }

    static func plane() -> SCNGeometry { SCNPlane(width: 1, height: 1) }

    /// A flat ring with an outer radius of 1.
    static func annulus(inner: Float, segments: Int = 160) -> SCNGeometry {
        var builder = Builder()
        for i in 0..<segments {
            let a = 2 * .pi * Float(i) / Float(segments), b = 2 * .pi * Float(i + 1) / Float(segments)
            let (p, q) = (SIMD3(cos(a), 0, sin(a)), SIMD3(cos(b), 0, sin(b)))
            // A little past the edge, so the shader's round cut is never clipped by the straight segments.
            builder.quad(p * inner * 0.999, p * 1.001, q * 1.001, q * inner * 0.999, SIMD3(repeating: 1))
        }
        return builder.geometry()
    }

    /// A circle of radius 1, one pixel wide.
    static func orbit(segments: Int = 220) -> SCNGeometry {
        let points = (0..<segments).map { i -> SCNVector3 in
            let a = 2 * .pi * Float(i) / Float(segments)
            return SCNVector3(cos(a), 0, sin(a))
        }
        let indices = (0..<UInt32(segments)).flatMap { [$0, ($0 + 1) % UInt32(segments)] }
        return SCNGeometry(sources: [SCNGeometrySource(vertices: points)],
                           elements: [SCNGeometryElement(indices: indices, primitiveType: .line)])
    }

    /// The kinds of junk: satellite, crate, canister, two rocks, a torn-off panel, a rocket stage.
    static func junk() -> [SCNGeometry] {
        let silver = SIMD3<Float>(0.62, 0.66, 0.72), gold = SIMD3<Float>(0.86, 0.58, 0.20), solar = SIMD3<Float>(0.08, 0.16, 0.46)
        let white = SIMD3<Float>(0.80, 0.80, 0.78), dark = SIMD3<Float>(0.20, 0.22, 0.26), red = SIMD3<Float>(0.70, 0.16, 0.10)
        func turn(_ angle: Float, _ axis: SIMD3<Float>) -> simd_quatf { simd_quatf(angle: angle, axis: simd_normalize(axis)) }

        var satellite = Builder()
        satellite.box(at: .zero, size: [0.52, 0.62, 0.52], color: gold)
        satellite.box(at: [0, 0.36, 0], size: [0.36, 0.12, 0.36], color: silver)
        for side: Float in [-1, 1] {
            satellite.box(at: [side * 0.34, 0, 0], size: [0.2, 0.05, 0.05], color: silver)
            for panel in 0..<2 {
                satellite.box(at: [side * (0.60 + Float(panel) * 0.38), 0, 0], size: [0.34, 0.52, 0.03], color: solar)
            }
        }
        satellite.tube(at: [0, 0.52, 0.05], bottom: 0.05, top: 0.24, height: 0.16, color: white, turn: turn(0.5, [1, 0, 0]))

        var crate = Builder()
        crate.box(at: .zero, size: [1.05, 0.9, 1.05], color: SIMD3(0.42, 0.47, 0.50))
        for x: Float in [-1, 1] { for z: Float in [-1, 1] { crate.box(at: [x * 0.5, 0, z * 0.5], size: [0.16, 1.02, 0.16], color: dark) } }
        crate.box(at: [0, 0.1, 0], size: [1.10, 0.14, 1.10], color: gold)

        var canister = Builder()
        canister.tube(at: .zero, bottom: 0.42, top: 0.42, height: 1.15, color: white, sides: 14)
        canister.tube(at: [0, 0.68, 0], bottom: 0.42, top: 0.2, height: 0.22, color: silver, sides: 14)
        canister.tube(at: [0, -0.66, 0], bottom: 0.24, top: 0.42, height: 0.18, color: dark, sides: 14)
        canister.tube(at: [0, 0.15, 0], bottom: 0.44, top: 0.44, height: 0.18, color: red, sides: 14)

        var rock = Builder()
        rock.rock(seed: 1.3, color: SIMD3(0.40, 0.35, 0.31))
        var iron = Builder()
        iron.rock(seed: 4.9, color: SIMD3(0.34, 0.36, 0.42))

        var panel = Builder()
        panel.box(at: .zero, size: [1.5, 0.05, 0.62], color: solar, turn: turn(0.12, [0, 0, 1]))
        panel.box(at: [0, 0.02, 0.33], size: [1.56, 0.08, 0.06], color: silver, turn: turn(0.12, [0, 0, 1]))
        panel.box(at: [0, 0.02, -0.33], size: [1.56, 0.08, 0.06], color: silver, turn: turn(0.12, [0, 0, 1]))
        panel.box(at: [-0.92, -0.16, 0], size: [0.5, 0.05, 0.05], color: silver, turn: turn(0.7, [0, 0, 1]))

        var stage = Builder()
        stage.tube(at: .zero, bottom: 0.36, top: 0.36, height: 1.0, color: silver, sides: 14)
        stage.tube(at: [0, -0.68, 0], bottom: 0.40, top: 0.14, height: 0.36, color: dark, sides: 14)
        stage.tube(at: [0, 0.35, 0], bottom: 0.38, top: 0.38, height: 0.12, color: red, sides: 14)
        for i in 0..<4 {
            let spin = turn(Float(i) * .pi / 2, [0, 1, 0])
            stage.box(at: spin.act([0.46, -0.36, 0]), size: [0.24, 0.34, 0.04], color: red, turn: spin)
        }
        return [satellite, crate, canister, rock, iron, panel, stage].map { $0.geometry() }
    }

    // MARK: Points of light

    /// Same sequence on every launch, so the sky doesn't change between visits.
    struct Dice {
        var state: UInt64
        mutating func roll() -> Float {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Float(state >> 40) / Float(1 << 24)
        }
    }

    private static func points(_ positions: [SIMD3<Float>], _ colors: [SIMD4<Float>], size: ClosedRange<CGFloat>, world: CGFloat) -> SCNGeometry {
        let element = SCNGeometryElement(indices: (0..<UInt32(positions.count)).map { $0 }, primitiveType: .point)
        element.pointSize = world
        element.minimumPointScreenSpaceRadius = size.lowerBound
        element.maximumPointScreenSpaceRadius = size.upperBound
        let geometry = SCNGeometry(sources: [SCNGeometrySource(vertices: positions.map { SCNVector3($0.x, $0.y, $0.z) }), colorSource(colors)],
                                   elements: [element])
        let material = SCNMaterial()
        material.lightingModel = .constant
        material.diffuse.contents = NSColor.white
        material.blendMode = .add
        material.writesToDepthBuffer = false
        geometry.materials = [material]
        return geometry
    }

    /// Three sizes of stars on a far sphere, denser along a tilted band like the Milky Way.
    static func stars(radius: Float) -> [SCNGeometry] {
        var dice = Dice(state: 42)
        let tilt = simd_quatf(angle: 0.5, axis: simd_normalize(SIMD3<Float>(1, 0, 0.35)))
        let layers: [(count: Int, size: CGFloat, light: ClosedRange<Float>)] = [(3200, 0.8, 0.2...0.75), (620, 1.3, 0.5...1.3), (80, 2.0, 1.2...2.6)]
        return layers.map { layer in
            var positions: [SIMD3<Float>] = [], colors: [SIMD4<Float>] = []
            for _ in 0..<layer.count {
                let angle = dice.roll() * 2 * .pi
                var y = dice.roll() * 2 - 1
                if dice.roll() < 0.45 { y *= 0.22 * dice.roll() + 0.05 }
                let flat = sqrt(max(0, 1 - y * y))
                positions.append(tilt.act(SIMD3(cos(angle) * flat, y, sin(angle) * flat)) * radius)
                let light = layer.light.lowerBound + (layer.light.upperBound - layer.light.lowerBound) * pow(dice.roll(), 2)
                let warm = dice.roll()
                colors.append(SIMD4(light * (0.75 + 0.3 * warm), light * (0.85 + 0.05 * warm), light * (1.1 - 0.35 * warm), 1))
            }
            return points(positions, colors, size: layer.size...layer.size, world: 1)
        }
    }

    /// Fine dust between two radii in the plane of the orbits.
    static func dust(count: Int, inner: Float, outer: Float, thickness: Float) -> SCNGeometry {
        var dice = Dice(state: 7)
        var positions: [SIMD3<Float>] = [], colors: [SIMD4<Float>] = []
        for _ in 0..<count {
            let angle = dice.roll() * 2 * .pi
            let spread = (dice.roll() + dice.roll()) / 2
            let r = inner + (outer - inner) * spread
            positions.append(SIMD3(cos(angle) * r, (dice.roll() + dice.roll() - 1) * thickness, sin(angle) * r))
            let light = 0.05 + 0.25 * pow(dice.roll(), 3)
            colors.append(SIMD4(light * 1.1, light * 0.95, light * 0.8, 1))
        }
        return points(positions, colors, size: 0.5...1.6, world: 0.04)
    }

    /// The sky behind the stars: faint clouds of gas, small and soft enough to compute at launch.
    static let nebula: CGImage? = {
        let width = 1024, height = 512
        func hash(_ x: Int, _ y: Int, _ z: Int) -> Float {
            var h = UInt32(truncatingIfNeeded: x &* 374_761_393 &+ y &* 668_265_263 &+ z &* 1_274_126_177)
            h = (h ^ (h >> 13)) &* 1_103_515_245
            return Float((h ^ (h >> 16)) & 0xFFFF) / 65535
        }
        func noise(_ p: SIMD3<Float>) -> Float {
            let i = p.rounded(.down)
            var f = p - i
            f = f * f * (3 - 2 * f)
            let (x, y, z) = (Int(i.x), Int(i.y), Int(i.z))
            func mix(_ a: Float, _ b: Float, _ t: Float) -> Float { a + (b - a) * t }
            func plane(_ z: Int) -> Float {
                mix(mix(hash(x, y, z), hash(x + 1, y, z), f.x), mix(hash(x, y + 1, z), hash(x + 1, y + 1, z), f.x), f.y)
            }
            return mix(plane(z), plane(z + 1), f.z)
        }
        func fbm(_ p: SIMD3<Float>) -> Float {
            var sum: Float = 0, amp: Float = 0.5, p = p
            for _ in 0..<5 { sum += noise(p) * amp; p = p * 2.03 + 5.7; amp *= 0.5 }
            return sum
        }
        let tilt = simd_quatf(angle: 0.5, axis: simd_normalize(SIMD3<Float>(1, 0, 0.35))).inverse
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        pixels.withUnsafeMutableBufferPointer { buffer in
            let out = UncheckedPixels(base: buffer.baseAddress!)
            DispatchQueue.concurrentPerform(iterations: height) { y in
                let polar = (Float(y) + 0.5) / Float(height) * .pi
                for x in 0..<width {
                    let around = (Float(x) + 0.5) / Float(width) * 2 * .pi
                    let p = SIMD3(sin(polar) * cos(around), cos(polar), sin(polar) * sin(around))
                    let band = tilt.act(p).y
                    let warp = fbm(p * 2 + 11)
                    let bent = p * 2.2 + SIMD3(warp, fbm(p * 2.4 + 3), fbm(p * 2.2 + 19)) * 2.4
                    let gas = pow(max(0, fbm(bent) - 0.36) * 2.1, 1.7) * (0.35 + 0.9 * exp(-band * band * 7))
                    let hue = fbm(p * 1.7 + 31)
                    let violet = SIMD3<Float>(0.36, 0.14, 0.62), teal = SIMD3<Float>(0.05, 0.36, 0.50), rose = SIMD3<Float>(0.62, 0.16, 0.30)
                    var color = violet + (teal - violet) * min(max((hue - 0.38) * 5, 0), 1)
                    color += (rose - color) * min(max((warp - 0.52) * 4, 0), 1) * 0.6
                    color = color * gas * 0.95 + SIMD3(0.016, 0.019, 0.042)
                    // Dithered, so the slow gradients don't show steps.
                    let grain = (hash(x, y, 9) - 0.5) / 255
                    for c in 0..<3 { out.base[(y * width + x) * 4 + c] = UInt8(min(max((color[c] + grain) * 255, 0), 255)) }
                }
            }
        }
        guard let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }()

    /// Rows are written by several threads at once, each to its own part.
    private struct UncheckedPixels: @unchecked Sendable { let base: UnsafeMutablePointer<UInt8> }

    /// A soft round spark for particles.
    static let spark: CGImage? = draw(size: CGSize(width: 32, height: 32), scale: 1) { context, size in
        let colors = [CGColor(gray: 1, alpha: 1), CGColor(gray: 1, alpha: 0.35), CGColor(gray: 1, alpha: 0)] as CFArray
        guard let gradient = CGGradient(colorsSpace: nil, colors: colors, locations: [0, 0.3, 1]) else { return }
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        context.drawRadialGradient(gradient, startCenter: center, startRadius: 0, endCenter: center, endRadius: size.width / 2, options: [])
    }

    // MARK: Flat drawings for the overlay

    static func draw(size: CGSize, scale: CGFloat, _ body: (CGContext, CGSize) -> Void) -> CGImage? {
        let width = Int((size.width * scale).rounded(.up)), height = Int((size.height * scale).rounded(.up))
        guard width > 0, height > 0,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.scaleBy(x: scale, y: scale)
        body(context, size)
        return context.makeImage()
    }

    /// Two centered lines of text on a soft dark plate, so it reads over the sun as well as over black.
    static func label(title: String, caption: String, captionColor: NSColor, large: Bool, scale: CGFloat) -> (image: CGImage, size: CGSize)? {
        func line(_ text: String, _ font: NSFont, _ color: NSColor) -> CTLine {
            CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color]))
        }
        func short(_ text: String, _ limit: Int) -> String {
            text.count <= limit ? text : text.prefix(limit * 3 / 5) + "…" + text.suffix(limit * 2 / 5 - 1)
        }
        let size: CGFloat = large ? 12.5 : 11
        let top = line(short(title, large ? 30 : 24), .systemFont(ofSize: size, weight: .semibold), .white)
        let bottom = line(short(caption, 46), .monospacedDigitSystemFont(ofSize: size - 1.5, weight: .medium), captionColor)
        let widths = [top, bottom].map { CGFloat(CTLineGetTypographicBounds($0, nil, nil, nil)) }
        let box = CGSize(width: ceil((widths.max() ?? 0) + 14), height: large ? 35 : 31)
        let image = draw(size: box, scale: scale) { context, box in
            context.setFillColor(CGColor(srgbRed: 0.01, green: 0.02, blue: 0.05, alpha: 0.58))
            context.addPath(CGPath(roundedRect: CGRect(origin: .zero, size: box), cornerWidth: 7, cornerHeight: 7, transform: nil))
            context.fillPath()
            context.textPosition = CGPoint(x: (box.width - widths[0]) / 2, y: large ? 19.5 : 17.5)
            CTLineDraw(top, context)
            context.textPosition = CGPoint(x: (box.width - widths[1]) / 2, y: 5.5)
            CTLineDraw(bottom, context)
        }
        return image.map { ($0, box) }
    }

    /// Corner brackets around a targeted piece of junk.
    static func reticle(_ color: NSColor, scale: CGFloat) -> CGImage? {
        draw(size: CGSize(width: 48, height: 48), scale: scale) { context, size in
            context.setStrokeColor(color.cgColor)
            context.setLineWidth(2)
            context.setLineCap(.round)
            context.setLineJoin(.round)
            let (low, high, arm): (CGFloat, CGFloat, CGFloat) = (3, size.width - 3, 11)
            for (x, dx) in [(low, arm), (high, -arm)] {
                for (y, dy) in [(low, arm), (high, -arm)] {
                    context.move(to: CGPoint(x: x + dx, y: y))
                    context.addLine(to: CGPoint(x: x, y: y))
                    context.addLine(to: CGPoint(x: x, y: y + dy))
                }
            }
            context.strokePath()
        }
    }

    static func padlock(scale: CGFloat) -> CGImage? {
        draw(size: CGSize(width: 18, height: 18), scale: scale) { context, _ in
            context.setFillColor(CGColor(srgbRed: 0.05, green: 0.07, blue: 0.12, alpha: 0.85))
            context.fillEllipse(in: CGRect(x: 0, y: 0, width: 18, height: 18))
            context.setFillColor(CGColor(gray: 0.86, alpha: 1))
            context.setStrokeColor(CGColor(gray: 0.86, alpha: 1))
            context.addPath(CGPath(roundedRect: CGRect(x: 5, y: 4.5, width: 8, height: 5.5), cornerWidth: 1, cornerHeight: 1, transform: nil))
            context.fillPath()
            context.setLineWidth(1.4)
            context.addArc(center: CGPoint(x: 9, y: 10), radius: 2.6, startAngle: 0, endAngle: .pi, clockwise: false)
            context.strokePath()
        }
    }
}
