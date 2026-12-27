import AppKit
import SceneKit
import SpriteKit
import simd

/// Something in the scene that can be pointed at.
enum SpaceTarget: Hashable {
    /// A category's planet, or `SpaceWorld.trashID` for the sun and the trash around it.
    case planet(String)
    case junk(URL)
}

/// Builds and animates the 3D scene.
///
/// SceneKit calls `advance` on its render thread before each frame, and only there are nodes
/// touched. The main thread leaves messages in `inbox` and reads where things are on screen from
/// `spots`; both are behind one lock. SwiftUI is never updated per frame.
final class SpaceEngine: NSObject, SCNSceneRendererDelegate, @unchecked Sendable {
    let scene = SCNScene()
    let cameraNode = SCNNode()
    let overlay = SKScene(size: CGSize(width: 800, height: 600))

    // MARK: Talking to the main thread

    struct Inbox {
        var world: SpaceWorld?
        var size = CGSize(width: 800, height: 600)
        var scale: CGFloat = 2
        /// Space the HUD covers.
        var insets = NSEdgeInsets()
        var pointedAt: SpaceTarget?
        var reduceMotion = false
        /// Nobody can see it. Moving anything would make SceneKit draw another frame, so nothing moves.
        var paused = false
        var drag = SIMD2<Float>.zero
        var zoom: Float = 0
    }

    /// Where something is on screen, in points from the bottom left.
    struct Spot {
        let target: SpaceTarget
        let center: CGPoint
        let radius: CGFloat
        let depth: Float
        let label: CGRect?
    }

    private let lock = NSLock()
    private var inbox = Inbox()
    private var spots: [Spot] = []

    func post(_ change: (inout Inbox) -> Void) {
        lock.lock()
        defer { lock.unlock() }
        change(&inbox)
    }

    /// What's under the pointer: the nearest thing it's on, or a label it's on.
    func target(at point: CGPoint) -> SpaceTarget? {
        lock.lock()
        defer { lock.unlock() }
        let hits = spots.filter { hypot($0.center.x - point.x, $0.center.y - point.y) <= max($0.radius, 11) + 3 }
        if let hit = hits.min(by: { $0.depth < $1.depth }) { return hit.target }
        return spots.first { $0.label?.contains(point) == true }?.target
    }

    func spot(of target: SpaceTarget) -> Spot? {
        lock.lock()
        defer { lock.unlock() }
        return spots.first { $0.target == target }
    }

    // MARK: State (render thread only)

    private final class Planet {
        let id: String
        let node = SCNNode()
        let ball: SCNNode
        let surface: SCNMaterial
        let halo: SCNNode
        let haloSurface: SCNMaterial
        var ring: SCNNode?
        var look: SpaceLook?
        var slot: SpaceLayout.Slot
        var info: SpaceWorld.Planet
        var radius: Float = 0.01
        var orbitRadius: Float
        var angle: Float
        var flash: Float = 0
        var position = SIMD3<Float>.zero

        init(info: SpaceWorld.Planet, slot: SpaceLayout.Slot, ball: SCNGeometry) {
            id = info.id
            self.info = info
            self.slot = slot
            orbitRadius = slot.orbitRadius
            angle = slot.angle
            // Copies share the mesh; only the material differs.
            surface = SpaceShaders.material(.planet)
            let ballGeometry = ball.copy() as! SCNGeometry
            ballGeometry.materials = [surface]
            self.ball = SCNNode(geometry: ballGeometry)
            haloSurface = SpaceShaders.material(.atmosphere)
            let haloGeometry = ball.copy() as! SCNGeometry
            haloGeometry.materials = [haloSurface]
            halo = SCNNode(geometry: haloGeometry)
            halo.renderingOrder = 20
            node.addChildNode(self.ball)
            node.addChildNode(halo)
        }
    }

    private final class Junk {
        var info: SpaceWorld.Junk
        let node: SCNNode
        let shape: Int
        let slot: Int
        let axis: SIMD3<Float>
        let speed: Float
        /// 0 hidden, 1 fully there.
        var presence: Float = 0
        var leaving = false
        /// Waiting for its explosion: stays until then, whatever the results say.
        var doomed = false
        var shownState: Float = -1
        var position = SIMD3<Float>.zero

        init(info: SpaceWorld.Junk, slot: Int, shape: Int, node: SCNNode) {
            self.info = info
            self.slot = slot
            self.shape = shape
            self.node = node
            let seed = SpaceLayout.seed(info.id.absoluteString)
            axis = simd_normalize(SIMD3(Float(seed % 97) - 48, Float(seed % 89) - 40.5, Float(seed % 83) - 41))
            speed = 0.12 + Float(seed % 31) / 100
        }
    }

    private struct Blast {
        let junk: Junk
        let start: Double
        let removes: Bool
        var shock: SCNNode?
        var beam: SCNNode?
        var sparks: SCNNode?
    }

    /// Camera position as an angle and distance from what it looks at.
    private struct Pose {
        var target = SIMD3<Float>.zero
        var distance: Float = 60
        var yaw: Float = 0
        var pitch: Float = 0.5
    }

    private var world = SpaceWorld()
    private var settings = Inbox()
    private var planets: [String: Planet] = [:]
    private var junk: [URL: Junk] = [:]
    private var leaving: [Junk] = []
    private var junkSlots: [SpaceLayout.JunkSlot] = []
    private var trash: [(node: SCNNode, slot: SpaceLayout.JunkSlot, axis: SIMD3<Float>)] = []
    private var orbits: [SCNNode] = []
    private var blasts: [Blast] = []
    private var playedOutcome: UUID?

    private var lastTime: Double?
    private var now: Double = 0
    /// Moves the planets along their orbits; stands still while visiting one.
    private var orbitClock: Float = 0
    private var orbitSpeed: Float = 1
    /// Drives surfaces and spinning.
    private var clock: Float = 0
    private var place: String?
    private var pose = Pose()
    private var flight: (from: Pose, start: Double, duration: Double)?
    private var look = SIMD2<Float>.zero
    private var zoom: Float = 0
    private var hasPose = false
    /// Reduce Motion: the picture dips to black, the camera jumps, and the picture returns.
    private var dip: (start: Double, place: String?, jumped: Bool)?
    private let fieldOfView: Float = 38 * .pi / 180

    // Shared nodes and geometry.
    private let ballGeometry = SpaceMeshes.sphere()
    private let ringGeometry = SpaceMeshes.annulus(inner: SpaceLook.ringInner / SpaceLook.ringOuter)
    private let junkGeometry: [[SCNGeometry]]
    private let junkMaterials: [SCNMaterial]
    private let sunMaterial = SpaceShaders.material(.sun)
    private let coronaMaterial = SpaceShaders.material(.corona)
    private let gaugeMaterial = SpaceShaders.material(.gauge)
    private let corona = SCNNode()
    private let gauge = SCNNode()
    private let sky = SCNNode()
    private let dust = SCNNode()
    private let orbitGeometry = SpaceMeshes.orbit()
    private let shockGeometry = SpaceMeshes.plane()
    private let labels = SpaceLabels()

    private static let gaugeOuter: Float = 1.42
    private static let coronaSize: Float = 6.4

    override init() {
        let materials = (0..<4).map { state -> SCNMaterial in
            let material = SpaceShaders.material(.junk)
            material.set("state", Float(state))
            material.set("clock", 0)
            return material
        }
        junkMaterials = materials
        junkGeometry = SpaceMeshes.junk().map { shape in
            materials.map { material in
                let copy = shape.copy() as! SCNGeometry
                copy.materials = [material]
                return copy
            }
        }
        super.init()
        buildScene()
    }

    private func buildScene() {
        scene.background.contents = NSColor.black
        let camera = SCNCamera()
        camera.fieldOfView = CGFloat(fieldOfView * 180 / .pi)
        camera.projectionDirection = .vertical
        camera.zNear = 0.1
        camera.zFar = 3000
        camera.wantsHDR = true
        camera.wantsExposureAdaptation = false
        camera.bloomIntensity = 0.85
        camera.bloomThreshold = 0.85
        camera.bloomBlurRadius = 16
        camera.vignettingIntensity = 0.5
        camera.vignettingPower = 0.6
        cameraNode.camera = camera
        scene.rootNode.addChildNode(cameraNode)

        // Stars and gas move with the camera, so they stay infinitely far away.
        for geometry in SpaceMeshes.stars(radius: 900) { sky.addChildNode(SCNNode(geometry: geometry)) }
        let gas = SCNMaterial()
        gas.lightingModel = .constant
        gas.diffuse.contents = SpaceMeshes.nebula
        gas.diffuse.wrapS = .repeat
        gas.cullMode = .front
        gas.writesToDepthBuffer = false
        let gasGeometry = ballGeometry.copy() as! SCNGeometry
        gasGeometry.materials = [gas]
        let gasNode = SCNNode(geometry: gasGeometry)
        gasNode.simdScale = SIMD3(repeating: 1500)
        gasNode.renderingOrder = -20
        sky.addChildNode(gasNode)
        scene.rootNode.addChildNode(sky)

        let sunGeometry = ballGeometry.copy() as! SCNGeometry
        sunGeometry.materials = [sunMaterial]
        let sun = SCNNode(geometry: sunGeometry)
        sun.simdScale = SIMD3(repeating: SpaceLayout.sunRadius)
        scene.rootNode.addChildNode(sun)

        let coronaGeometry = SpaceMeshes.plane()
        coronaGeometry.materials = [coronaMaterial]
        corona.geometry = coronaGeometry
        corona.simdScale = SIMD3(repeating: SpaceLayout.sunRadius * Self.coronaSize)
        corona.renderingOrder = 5
        coronaMaterial.set("core", 2 / Self.coronaSize)
        scene.rootNode.addChildNode(corona)

        let gaugeInner = (Self.gaugeOuter - 0.11) / Self.gaugeOuter
        let gaugeGeometry = SpaceMeshes.annulus(inner: gaugeInner)
        gaugeGeometry.materials = [gaugeMaterial]
        gauge.geometry = gaugeGeometry
        gauge.simdScale = SIMD3(repeating: SpaceLayout.sunRadius * Self.gaugeOuter)
        gauge.renderingOrder = 6
        gaugeMaterial.set("inner", gaugeInner)
        gaugeMaterial.set("used", 0)
        scene.rootNode.addChildNode(gauge)

        dust.geometry = SpaceMeshes.dust(count: 1500, inner: 0.93, outer: 1.09, thickness: 0.012)
        dust.isHidden = true
        scene.rootNode.addChildNode(dust)

        let line = SCNMaterial()
        line.lightingModel = .constant
        line.diffuse.contents = NSColor(srgbRed: 0.36, green: 0.50, blue: 0.80, alpha: 1)
        line.transparency = 0.34
        line.blendMode = .add
        line.writesToDepthBuffer = false
        orbitGeometry.materials = [line]

        overlay.scaleMode = .resizeFill
        overlay.backgroundColor = .clear
        overlay.isUserInteractionEnabled = false
        overlay.addChild(labels.root)
    }

    func renderer(_ renderer: SCNSceneRenderer, updateAtTime time: TimeInterval) { advance(to: time) }

    // MARK: Each frame

    func advance(to time: Double) {
        lock.lock()
        guard !inbox.paused else { lock.unlock(); return }
        settings = inbox
        inbox.world = nil
        inbox.drag = .zero
        inbox.zoom = 0
        lock.unlock()

        // A pause (hidden window) doesn't fast-forward the animation.
        let step = min(max(time - (lastTime ?? time), 0), 0.05)
        lastTime = time
        now += step
        let dt = Float(step)
        let still = settings.reduceMotion

        if let next = settings.world { apply(next) }
        if !still { clock += dt }
        let wantsSpeed: Float = place == nil && !still ? 1 : 0
        orbitSpeed += (wantsSpeed - orbitSpeed) * min(1, dt * 2.5)
        if still { orbitSpeed = 0 }
        orbitClock += dt * orbitSpeed * 0.022

        movePlanets(dt, still: still)
        moveCamera(dt)
        moveJunk(dt, still: still)
        playBlasts()
        updateMaterials()
        updateOverlay(dt)
    }

    /// Eases a value toward its goal at the same pace whatever the frame rate.
    private func ease(_ value: Float, to goal: Float, _ dt: Float, rate: Float = 4) -> Float {
        settings.reduceMotion || !hasPose ? goal : value + (goal - value) * (1 - exp(-dt * rate))
    }

    private func movePlanets(_ dt: Float, still: Bool) {
        for planet in planets.values {
            planet.orbitRadius = ease(planet.orbitRadius, to: planet.slot.orbitRadius, dt, rate: 2.5)
            planet.angle += shortest(planet.slot.angle - planet.angle) * (still || !hasPose ? 1 : 1 - exp(-dt * 2.5))
            planet.radius = ease(planet.radius, to: planet.slot.radius, dt, rate: 2.5)
            planet.position = SpaceLayout.position(orbitRadius: planet.orbitRadius,
                                                   angle: planet.angle + orbitClock * orbitPace(planet.slot.orbit))
            planet.node.simdPosition = planet.position
            planet.node.simdScale = SIMD3(repeating: planet.radius)
            let seed = SpaceLayout.seed(planet.id)
            let tilt = simd_quatf(angle: 0.16 + Float(seed % 40) / 100, axis: simd_normalize(SIMD3(Float(seed % 7) - 3, 0, 2)))
            let spin = simd_quatf(angle: clock * (0.05 + Float(seed % 5) / 100) + Float(seed % 628) / 100, axis: [0, 1, 0])
            planet.ball.simdOrientation = tilt * spin
            planet.ring?.simdOrientation = tilt
            planet.flash = max(0, planet.flash - dt * 0.8)
        }
        let radii = Dictionary(grouping: planets.values, by: \.slot.orbit)
        for (index, orbit) in orbits.enumerated() {
            guard let radius = radii[index]?.first?.orbitRadius else { continue }
            orbit.simdScale = SIMD3(repeating: radius)
        }
        // Dust lies on the outermost orbit.
        if let outer = planets.values.max(by: { $0.orbitRadius < $1.orbitRadius }) {
            dust.isHidden = false
            dust.simdScale = SIMD3(repeating: outer.orbitRadius)
            dust.simdOrientation = simd_quatf(angle: -orbitClock * 0.4, axis: [0, 1, 0])
        }
    }

    /// Inner orbits turn faster, as they do around a real sun.
    private func orbitPace(_ orbit: Int) -> Float { 1.6 / (1 + Float(orbit) * 0.55) }

    private func shortest(_ angle: Float) -> Float {
        let turn = angle.truncatingRemainder(dividingBy: 2 * .pi)
        return turn > .pi ? turn - 2 * .pi : turn < -.pi ? turn + 2 * .pi : turn
    }

    // MARK: Camera

    private var freeWidth: Float { max(0.25, 1 - Float((settings.insets.left + settings.insets.right) / max(settings.size.width, 1))) }
    private var freeHeight: Float { max(0.25, 1 - Float((settings.insets.top + settings.insets.bottom) / max(settings.size.height, 1))) }
    private var tangentV: Float { tan(fieldOfView / 2) }
    private var tangentH: Float { tangentV * Float(settings.size.width / max(settings.size.height, 1)) }

    /// Where the camera belongs for a place, given the window's shape and the part the HUD leaves free.
    private func home(for place: String?) -> Pose {
        let across = tangentH * freeWidth, down = tangentV * freeHeight
        guard let place else {
            // A tall window looks down more steeply, so the orbits fill it.
            let pitch = min(max(0.50 + (down / across - 0.72) * 0.9, 0.50), 0.85)
            let edge = planets.values.filter(\.info.isPlanet).map { $0.slot.orbitRadius + $0.slot.envelope }.max()
                ?? planets.values.map { $0.slot.orbitRadius + $0.slot.envelope }.max() ?? 12
            let wide = edge * sqrt(1 + 1 / (across * across)) * 1.04
            let tall = edge * sin(pitch) / down + edge * cos(pitch)
            return Pose(target: .zero, distance: max(wide, tall), yaw: 0.35, pitch: pitch)
        }
        let isSun = place == SpaceWorld.trashID
        let planet = planets[place]
        let radius = isSun ? SpaceLayout.sunRadius : planet?.slot.radius ?? 1
        let center = isSun ? SIMD3<Float>.zero : planet?.position ?? .zero
        let distance = max(2.72 * radius / across, 1.62 * radius / down) + radius
        // From the side, so there is a bright half, a dark half and an edge between them.
        let yaw = isSun ? pose.yaw : atan2(-center.x, -center.z) + 1.0
        return Pose(target: center, distance: distance, yaw: yaw, pitch: 0.36)
    }

    private func moveCamera(_ dt: Float) {
        var goal = home(for: place)
        if place == SpaceWorld.trashID, let flight { goal.yaw = flight.from.yaw }
        if let current = flight {
            let t = Float(min(1, (now - current.start) / current.duration))
            let s = t * t * t * (t * (t * 6 - 15) + 10)
            pose.target = current.from.target + (goal.target - current.from.target) * s
            pose.distance = exp(log(current.from.distance) + (log(goal.distance) - log(current.from.distance)) * s) * (1 + 0.16 * sin(.pi * t))
            pose.yaw = current.from.yaw + shortest(goal.yaw - current.from.yaw) * s
            pose.pitch = current.from.pitch + (goal.pitch - current.from.pitch) * s
            if t >= 1 { flight = nil }
        } else if hasPose {
            pose.target = goal.target
            pose.distance = ease(pose.distance, to: goal.distance, dt, rate: 6)
            pose.yaw += shortest(goal.yaw - pose.yaw) * (1 - exp(-dt * 6))
            pose.pitch = ease(pose.pitch, to: goal.pitch, dt, rate: 6)
        } else {
            pose = goal
            hasPose = !planets.isEmpty
        }

        look.x += settings.drag.x
        look.y = min(max(look.y + settings.drag.y, -0.22 - pose.pitch * 0.4), 1.35 - pose.pitch)
        zoom = min(max(zoom + settings.zoom, -0.75), 0.6)

        let yaw = pose.yaw + look.x, pitch = pose.pitch + look.y
        let distance = pose.distance * exp(zoom)
        let back = SIMD3(cos(pitch) * sin(yaw), sin(pitch), cos(pitch) * cos(yaw))
        let right = SIMD3(cos(yaw), 0, -sin(yaw))
        let up = simd_cross(back, right)
        // Slides sideways so the subject sits in the middle of the part the HUD leaves free.
        let slideX = Float((settings.insets.right - settings.insets.left) / max(settings.size.width, 1)) * tangentH * distance
        // The near half of the orbits looks bigger, so the whole system sits a little above the middle.
        let raise: Float = place == nil ? 0.10 : 0
        let slideY = (Float((settings.insets.top - settings.insets.bottom) / max(settings.size.height, 1)) - raise) * tangentV * distance
        let position = pose.target + back * distance + right * slideX + up * slideY
        cameraNode.simdTransform = simd_float4x4(SIMD4(right, 0), SIMD4(up, 0), SIMD4(back, 0), SIMD4(position, 1))
        sky.simdPosition = position
        corona.simdOrientation = cameraNode.simdOrientation
    }

    /// A point on screen in points from the bottom left, and how far away it is; nil behind the camera.
    private func project(_ point: SIMD3<Float>) -> (point: CGPoint, depth: Float)? {
        let local = cameraNode.simdTransform.inverse * SIMD4(point, 1)
        let depth = -local.z
        guard depth > 0.1 else { return nil }
        let x = local.x / (depth * tangentH), y = local.y / (depth * tangentV)
        return (CGPoint(x: CGFloat(x + 1) / 2 * settings.size.width, y: CGFloat(y + 1) / 2 * settings.size.height), depth)
    }

    private func pixels(_ radius: Float, at depth: Float) -> CGFloat {
        CGFloat(radius / (depth * tangentV)) * settings.size.height / 2
    }

    // MARK: Applying changes

    private func apply(_ next: SpaceWorld) {
        let previous = world
        world = next
        updatePlanets()
        updateTrash()

        if next.place != previous.place || !hasPose && next.place != nil {
            if settings.reduceMotion && hasPose {
                dip = (now, next.place, false)
            } else {
                travel(to: next.place, instantly: !hasPose)
            }
        } else if dip == nil {
            updateJunk()
        }
        if let outcome = next.outcome, outcome.id != playedOutcome {
            // One that was already there when the page opened isn't news.
            if hasPose { play(outcome) }
            playedOutcome = outcome.id
        }
    }

    private func travel(to destination: String?, instantly: Bool) {
        place = destination
        for piece in junk.values { piece.leaving = true }
        leaving += junk.values
        junk = [:]
        junkSlots = []
        let here = pose, turned = look
        look = .zero
        zoom = 0
        if instantly {
            flight = nil
            if hasPose { pose = home(for: destination) }
        } else {
            var from = here
            from.yaw += turned.x
            from.pitch += turned.y
            flight = (from, now, destination == nil ? 1.5 : 1.8)
        }
        updateJunk()
    }

    private func updatePlanets() {
        let bodies = world.planets.map { info -> SpaceLayout.Body in
            let look = SpaceLook.of(info)
            let radius = info.isPlanet ? SpaceLayout.planetRadius(bytes: info.bytes) * (look.ring ? 0.82 : 1) : SpaceLayout.outerWorldRadius
            return SpaceLayout.Body(id: info.id, radius: radius, envelope: look.ring && info.isPlanet ? radius * SpaceLook.ringOuter : radius,
                                    isPlanet: info.isPlanet)
        }
        let slots = SpaceLayout.slots(for: bodies)
        let infos = Dictionary(uniqueKeysWithValues: world.planets.map { ($0.id, $0) })
        for slot in slots {
            guard let info = infos[slot.id] else { continue }
            let planet = planets[slot.id] ?? {
                let planet = Planet(info: info, slot: slot, ball: ballGeometry)
                planets[slot.id] = planet
                scene.rootNode.addChildNode(planet.node)
                return planet
            }()
            planet.slot = slot
            dress(planet, as: info)
            planet.info = info
        }
        for (id, planet) in planets where infos[id] == nil {
            planet.node.removeFromParentNode()
            planets[id] = nil
        }
        let count = (slots.map(\.orbit).max() ?? -1) + 1
        while orbits.count > count { orbits.removeLast().removeFromParentNode() }
        while orbits.count < count {
            let node = SCNNode(geometry: orbitGeometry)
            node.renderingOrder = -10   // first, so planets always cover the lines
            orbits.append(node)
            scene.rootNode.addChildNode(node)
        }
    }

    private func dress(_ planet: Planet, as info: SpaceWorld.Planet) {
        let look = SpaceLook.of(info)
        guard look != planet.look else { return }
        // Light up when a survey ends or a world is cleaned.
        if planet.look != nil && look.surface != .scanning { planet.flash = 0.8 }
        planet.look = look
        planet.surface.set("style", look.surface.rawValue)
        planet.surface.set("seed", Float(SpaceLayout.seed(planet.id) % 1000) / 37)
        planet.surface.set("colorA", look.a)
        planet.surface.set("colorB", look.b)
        planet.surface.set("colorC", look.c)
        planet.surface.set("air", look.air)
        planet.surface.set("flash", planet.flash)
        planet.surface.set("clock", clock)
        let shell: Float = 1.16
        planet.halo.simdScale = SIMD3(repeating: shell)
        planet.haloSurface.set("shell", shell)
        planet.haloSurface.set("air", look.air)
        planet.haloSurface.set("strength", look.surface == .uncharted || look.surface == .scanning ? 0.8 : 1)
        planet.ring?.removeFromParentNode()
        planet.ring = nil
        if look.ring && info.isPlanet {
            let geometry = ringGeometry.copy() as! SCNGeometry
            let material = SpaceShaders.material(.ring)
            material.set("seed", Float(SpaceLayout.seed(planet.id) % 100))
            material.set("inner", SpaceLook.ringInner / SpaceLook.ringOuter)
            material.set("colorA", look.a)
            material.set("colorB", look.b)
            geometry.materials = [material]
            let ring = SCNNode(geometry: geometry)
            ring.simdScale = SIMD3(repeating: SpaceLook.ringOuter)
            ring.renderingOrder = 10
            planet.node.addChildNode(ring)
            planet.ring = ring
        }
    }

    /// The loose trash around the sun is only a picture of how much there is; visiting it shows the items.
    private func updateTrash() {
        let count = SpaceLayout.trashPieces(bytes: world.trashBytes)
        while trash.count > count { trash.removeLast().node.removeFromParentNode() }
        while trash.count < count {
            let index = trash.count
            let node = SCNNode(geometry: junkGeometry[index % junkGeometry.count][0])
            // Golden-angle steps spread any number of pieces evenly.
            let slot = SpaceLayout.JunkSlot(distance: 1.75 + Float((index * 5) % 7) / 10, angle: Float(index) * 2.399963, height: (Float((index * 3) % 5) / 4 - 0.5) * 0.24)
            trash.append((node, slot, simd_normalize(SIMD3(Float(index % 5) - 2, 1, Float(index % 3) - 1))))
            scene.rootNode.addChildNode(node)
        }
        gaugeMaterial.set("used", Float(world.diskUsed))
    }

    private func updateJunk() {
        let wanted = place == world.place ? world.junk : []
        let ids = Set(wanted.map(\.id))
        let removed = world.outcome.flatMap { $0.simulated || $0.id == playedOutcome ? nil : $0.removed } ?? []
        for (id, piece) in junk where !ids.contains(id) && !piece.doomed {
            // What a clean removed explodes; what merely went away fades.
            if removed.contains(id) && !settings.reduceMotion { piece.doomed = true; continue }
            piece.leaving = true
            leaving.append(piece)
            junk[id] = nil
        }
        let total = max(wanted.count, junk.count)
        if junkSlots.count < total || junk.isEmpty {
            let ringed = place.flatMap { planets[$0]?.ring } != nil
            junkSlots = SpaceLayout.junkSlots(count: total, belt: ringed ? 2.12...2.6 : SpaceLayout.trashBelt)
        }
        var taken = Set(junk.values.map(\.slot))
        for info in wanted {
            if let piece = junk[info.id] {
                piece.info = info
                continue
            }
            guard let slot = junkSlots.indices.first(where: { !taken.contains($0) }) else { break }
            taken.insert(slot)
            let shape = Int(SpaceLayout.seed(info.id.lastPathComponent) % UInt32(junkGeometry.count))
            let node = SCNNode(geometry: junkGeometry[shape][0])
            let piece = Junk(info: info, slot: slot, shape: shape, node: node)
            junk[info.id] = piece
            scene.rootNode.addChildNode(node)
        }
    }

    // MARK: Junk

    private func moveJunk(_ dt: Float, still: Bool) {
        let isSun = place == SpaceWorld.trashID
        let center = isSun ? SIMD3<Float>.zero : place.flatMap { planets[$0]?.position } ?? .zero
        let radius = isSun ? SpaceLayout.sunRadius : place.flatMap { planets[$0]?.radius } ?? 1
        // Pieces show up once the camera is most of the way there.
        let arrived = flight.map { now - $0.start > $0.duration * 0.45 } ?? true
        let front = home(for: place).yaw
        for piece in junk.values {
            piece.presence = still ? 1 : min(1, piece.presence + (arrived ? dt * 1.6 : 0))
            guard piece.slot < junkSlots.count else { continue }
            let slot = junkSlots[piece.slot]
            let angle = front + slot.angle + clock * 0.018
            let bob = still ? 0 : sin(clock * 0.5 + Float(piece.slot)) * 0.02
            let away = slot.distance * (1 + (1 - smooth(piece.presence)) * 0.6)
            piece.position = center + SIMD3(sin(angle) * away, slot.height + bob, cos(angle) * away) * radius
            place(piece, scale: smooth(piece.presence) * SpaceLayout.junkRadius(bytes: piece.info.bytes) * radius * (isSun ? 0.8 : 1))
        }
        leaving.removeAll { piece in
            piece.presence -= still ? 1 : dt * 2.8
            if piece.presence <= 0 { piece.node.removeFromParentNode(); return true }
            piece.node.simdScale *= SIMD3(repeating: exp(-dt * 7))
            return false
        }
        for (index, piece) in trash.enumerated() {
            // Up close it would be mistaken for the planet's own junk.
            piece.node.isHidden = place != nil && (!isSun || !junk.isEmpty) && arrived
            let angle = piece.slot.angle + orbitClock * 2.6
            piece.node.simdPosition = SIMD3(cos(angle) * piece.slot.distance, piece.slot.height, sin(angle) * piece.slot.distance) * SpaceLayout.sunRadius
            piece.node.simdOrientation = simd_quatf(angle: clock * 0.3 + Float(index), axis: piece.axis)
            piece.node.simdScale = SIMD3(repeating: 0.20 + Float(index % 4) * 0.045)
        }
    }

    private func smooth(_ t: Float) -> Float { t * t * (3 - 2 * t) }

    private func place(_ piece: Junk, scale: Float) {
        piece.node.simdPosition = piece.position
        piece.node.simdOrientation = simd_quatf(angle: clock * piece.speed + Float(piece.slot), axis: piece.axis)
        piece.node.simdScale = SIMD3(repeating: max(scale, 0.0001))
        let pointed = settings.pointedAt == .junk(piece.info.id) && piece.info.state != .locked
        let state: Float = pointed ? 3 : piece.info.state == .locked ? 2 : piece.info.state == .targeted ? 1 : 0
        if state != piece.shownState {
            piece.shownState = state
            piece.node.geometry = junkGeometry[piece.shape][Int(state)]
        }
    }

    // MARK: Cleaning effects

    /// Only pieces the report says were removed explode. A simulation just pings what was targeted.
    private func play(_ outcome: SpaceWorld.Outcome) {
        let hit = junk.values.filter { outcome.simulated ? $0.info.state == .targeted : outcome.removed.contains($0.info.id) }
            .sorted { $0.slot < $1.slot }
        guard !settings.reduceMotion else { return }
        // The whole show takes about the same time for 3 pieces or 36.
        let pause = min(0.22, 1.5 / Double(max(1, hit.count)))
        for (index, piece) in hit.enumerated() {
            if !outcome.simulated { piece.doomed = true }
            blasts.append(Blast(junk: piece, start: now + 0.15 + Double(index) * pause, removes: !outcome.simulated))
        }
    }

    /// How long the show for this many removed pieces lasts, for holding back the report.
    static func showLength(pieces: Int) -> Double {
        pieces == 0 ? 0 : 1.3 + min(0.22, 1.5 / Double(pieces)) * Double(min(pieces, SpaceLayout.maxJunk))
    }

    private func playBlasts() {
        let beamTime = 0.16, shockTime = 0.75
        for index in blasts.indices {
            let age = now - blasts[index].start
            guard age >= 0 else { continue }
            let piece = blasts[index].junk
            let size = SpaceLayout.junkRadius(bytes: piece.info.bytes) * (place == SpaceWorld.trashID ? SpaceLayout.sunRadius : planets[place ?? ""]?.radius ?? 1)
            if blasts[index].removes {
                if blasts[index].beam == nil && age < beamTime { blasts[index].beam = beam(to: piece.position, width: size * 0.07) }
                if let beam = blasts[index].beam {
                    beam.geometry?.firstMaterial?.set("strength", Float(max(0, 1 - age / (beamTime * 1.7))))
                    if age > beamTime * 1.7 { beam.removeFromParentNode() }
                }
            }
            let since = age - (blasts[index].removes ? beamTime * 0.6 : 0)
            guard since >= 0 else { continue }
            if blasts[index].shock == nil {
                let geometry = shockGeometry.copy() as! SCNGeometry
                let material = SpaceShaders.material(.shock)
                material.set("tint", blasts[index].removes ? SIMD3(1.0, 0.55, 0.20) : SIMD3(0.20, 0.75, 1.0))
                geometry.materials = [material]
                let node = SCNNode(geometry: geometry)
                node.simdPosition = piece.position
                node.simdScale = SIMD3(repeating: size * (blasts[index].removes ? 13 : 7))
                node.renderingOrder = 30
                scene.rootNode.addChildNode(node)
                blasts[index].shock = node
                if blasts[index].removes {
                    let sparks = SCNNode()
                    sparks.simdPosition = piece.position
                    sparks.addParticleSystem(Self.sparks(size: size))
                    scene.rootNode.addChildNode(sparks)
                    blasts[index].sparks = sparks
                    piece.node.removeFromParentNode()
                    if junk[piece.info.id] === piece { junk[piece.info.id] = nil }
                }
            }
            if let shock = blasts[index].shock {
                shock.simdOrientation = cameraNode.simdOrientation
                shock.geometry?.firstMaterial?.set("progress", Float(min(1, since / shockTime)))
                shock.isHidden = since > shockTime
            }
        }
        blasts.removeAll { blast in
            guard now - blast.start > 2.2 else { return false }
            [blast.shock, blast.beam, blast.sparks].forEach { $0?.removeFromParentNode() }
            return true
        }
    }

    private func beam(to point: SIMD3<Float>, width: Float) -> SCNNode {
        // From just below the camera, as if fired from your own ship.
        let camera = cameraNode.simdTransform
        let up = SIMD3(camera.columns.1.x, camera.columns.1.y, camera.columns.1.z)
        let from = cameraNode.simdPosition - up * simd_length(cameraNode.simdPosition - point) * 0.45
        let along = point - from
        let geometry = SCNCylinder(radius: 1, height: 1)
        geometry.radialSegmentCount = 12
        let material = SpaceShaders.material(.beam)
        material.set("tint", SIMD3(0.35, 0.85, 1.0))
        geometry.materials = [material]
        let node = SCNNode(geometry: geometry)
        node.simdPosition = from + along / 2
        node.simdOrientation = simd_quatf(from: [0, 1, 0], to: simd_normalize(along))
        node.simdScale = SIMD3(width, simd_length(along), width)
        node.renderingOrder = 29
        scene.rootNode.addChildNode(node)
        return node
    }

    private static func sparks(size: Float) -> SCNParticleSystem {
        let system = SCNParticleSystem()
        system.particleImage = SpaceMeshes.spark
        system.loops = false
        system.birthRate = 2000
        system.emissionDuration = 0.05
        system.particleLifeSpan = 0.75
        system.particleLifeSpanVariation = 0.5
        system.emitterShape = SCNSphere(radius: CGFloat(size * 0.5))
        system.birthDirection = .random
        system.spreadingAngle = 180
        system.particleVelocity = CGFloat(size * 6)
        system.particleVelocityVariation = CGFloat(size * 5)
        system.dampingFactor = 1.6
        system.particleSize = CGFloat(size * 0.075)
        system.particleSizeVariation = CGFloat(size * 0.06)
        system.blendMode = .additive
        system.isLightingEnabled = false
        let color = CAKeyframeAnimation()
        color.values = [NSColor(srgbRed: 1, green: 0.95, blue: 0.8, alpha: 1), NSColor(srgbRed: 1, green: 0.55, blue: 0.15, alpha: 1),
                        NSColor(srgbRed: 0.8, green: 0.15, blue: 0.05, alpha: 0.6), NSColor(srgbRed: 0.2, green: 0.03, blue: 0.02, alpha: 0)]
        color.keyTimes = [0, 0.25, 0.6, 1]
        system.propertyControllers = [.color: SCNParticlePropertyController(animation: color)]
        return system
    }

    private func updateMaterials() {
        sunMaterial.set("clock", clock)
        coronaMaterial.set("clock", clock)
        junkMaterials[1].set("clock", clock)
        for planet in planets.values {
            // Rock and ice stand still.
            if let surface = planet.look?.surface, surface != .rock, surface != .ice { planet.surface.set("clock", clock) }
            planet.surface.set("flash", planet.flash)
        }
    }

    // MARK: Labels and brackets

    private func updateOverlay(_ dt: Float) {
        let size = settings.size
        if overlay.size != size { overlay.size = size }
        labels.begin(scale: settings.scale, free: CGRect(x: settings.insets.left, y: settings.insets.bottom,
                                                         width: size.width - settings.insets.left - settings.insets.right,
                                                         height: size.height - settings.insets.top - settings.insets.bottom))
        var found: [Spot] = []
        let flying = flight != nil
        if place == nil {
            var wanted: [(target: SpaceTarget, name: String, caption: String, color: NSColor, at: CGPoint, radius: CGFloat, depth: Float, rank: Float, big: Bool)] = []
            for planet in planets.values {
                guard let (point, depth) = project(planet.position) else { continue }
                let color: NSColor
                switch planet.info.state {
                case .uncharted: color = NSColor(srgbRed: 0.55, green: 0.82, blue: 1, alpha: 1)
                case .scanning: color = NSColor(srgbRed: 0.45, green: 1, blue: 0.9, alpha: 1)
                case .clear: color = NSColor(srgbRed: 0.5, green: 0.95, blue: 0.6, alpha: 1)
                case .littered: color = NSColor(srgbRed: 1, green: 0.78, blue: 0.45, alpha: 1)
                }
                wanted.append((.planet(planet.id), planet.info.name, planet.info.caption, color, point, pixels(planet.radius, at: depth), depth,
                               planet.info.isPlanet ? 100 + planet.slot.radius : 1 - depth / 1000, planet.info.isPlanet))
            }
            if let (point, depth) = project(.zero) {
                wanted.append((.planet(SpaceWorld.trashID), world.diskName, world.diskCaption, NSColor(srgbRed: 1, green: 0.85, blue: 0.6, alpha: 1),
                               point, pixels(SpaceLayout.sunRadius * 1.25, at: depth), depth, 200, true))
            }
            wanted.sort { ($0.target == settings.pointedAt ? 1000 : $0.rank, $0.name) > ($1.target == settings.pointedAt ? 1000 : $1.rank, $1.name) }
            labels.avoid(wanted.map { ($0.target, $0.at, $0.radius) })
            for body in wanted {
                let pointed = body.target == settings.pointedAt
                let isSun = body.target == .planet(SpaceWorld.trashID)
                let name = pointed && isSun ? world.trashName : body.name
                let caption = pointed && isSun ? world.trashCaption : body.caption
                let rect = flying ? nil : labels.place(body.target, title: name, caption: caption, color: body.color,
                                                       below: body.at, clear: body.radius + 5, large: body.big || pointed, mustShow: body.big || pointed)
                if pointed && !flying { labels.point(at: body.at, radius: max(body.radius * 1.22, 13)) }
                found.append(Spot(target: body.target, center: body.at, radius: body.radius, depth: body.depth, label: rect))
            }
        } else {
            let isSun = place == SpaceWorld.trashID
            let center = isSun ? SIMD3<Float>.zero : planets[place ?? ""]?.position ?? .zero
            let planetRadius = isSun ? SpaceLayout.sunRadius : planets[place ?? ""]?.radius ?? 1
            let disc = project(center).map { (point: $0.point, depth: $0.depth, radius: pixels(planetRadius, at: $0.depth)) }
            let pieces = junk.values.filter { !$0.doomed }.sorted {
                let (a, b) = (settings.pointedAt == .junk($0.info.id), settings.pointedAt == .junk($1.info.id))
                return a != b ? a : $0.slot < $1.slot
            }
            labels.avoid(pieces.compactMap { piece in
                guard piece.presence > 0.6, let (point, depth) = project(piece.position) else { return nil }
                return (.junk(piece.info.id), point, pixels(SpaceLayout.junkRadius(bytes: piece.info.bytes) * planetRadius, at: depth))
            })
            for piece in pieces {
                guard piece.presence > 0.6, let (point, depth) = project(piece.position) else { continue }
                // Behind the planet: can't be seen, so can't be clicked.
                if let disc, depth > disc.depth, hypot(point.x - disc.point.x, point.y - disc.point.y) < disc.radius * 0.97 { continue }
                let radius = pixels(SpaceLayout.junkRadius(bytes: piece.info.bytes) * planetRadius * (isSun ? 0.8 : 1), at: depth)
                let pointed = settings.pointedAt == .junk(piece.info.id)
                switch piece.info.state {
                case .targeted: labels.bracket(piece.info.id, at: point, radius: radius * 1.25 + 4)
                case .locked: labels.lock(piece.info.id, at: CGPoint(x: point.x + radius * 0.8, y: point.y + radius * 0.8))
                case .idle: break
                }
                if pointed { labels.point(at: point, radius: radius * 1.35 + 7) }
                let color = piece.info.state == .targeted ? NSColor(srgbRed: 1, green: 0.66, blue: 0.36, alpha: 1)
                    : piece.info.state == .locked ? NSColor(srgbRed: 0.72, green: 0.78, blue: 0.9, alpha: 1) : NSColor(srgbRed: 0.7, green: 0.85, blue: 1, alpha: 1)
                // Behind the planet's plane only the pointed-at piece is named, to keep the view calm.
                let named = pointed || depth < (disc?.depth ?? 0) + planetRadius * 0.6
                let rect = named && !flying ? labels.place(.junk(piece.info.id), title: piece.info.name, caption: piece.info.caption, color: color,
                                                           below: point, clear: radius * 1.25 + 7, large: false, mustShow: pointed) : nil
                found.append(Spot(target: .junk(piece.info.id), center: point, radius: radius * 1.2, depth: depth, label: rect))
            }
        }
        labels.end(dt, instantly: settings.reduceMotion)
        updateDip(size)

        lock.lock()
        spots = flying || dip != nil ? [] : found
        lock.unlock()
    }

    private func updateDip(_ size: CGSize) {
        guard let current = dip else { return labels.dim(0, size) }
        let age = now - current.start
        if age >= 0.2 && !current.jumped {
            dip?.jumped = true
            // Wherever the user wanted to be by now, not where they wanted to be when it started.
            travel(to: world.place, instantly: true)
        }
        labels.dim(age < 0.2 ? age / 0.2 : max(0, 1 - (age - 0.2) / 0.3), size)
        if age > 0.5 {
            dip = nil
            if place != world.place { dip = (now, world.place, false) }
        }
    }
}
