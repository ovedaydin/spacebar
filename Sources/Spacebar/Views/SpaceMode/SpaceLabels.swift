import AppKit
import SpriteKit

/// Names, brackets and locks drawn flat over the 3D scene, at the same crisp size near or far.
/// Used on the render thread only. Labels that would cover another one step aside.
final class SpaceLabels {
    let root = SKNode()

    private final class Label {
        let node = SKSpriteNode()
        var text = ""
        var size = CGSize.zero
        /// There was room for it in this frame.
        var wanted = false
        /// Its body is on screen. Then its picture is kept even when there's no room, since drawing text is slow.
        var asked = false
    }

    private var labels: [SpaceTarget: Label] = [:]
    private var brackets: [URL: SKSpriteNode] = [:]
    private var locks: [URL: SKSpriteNode] = [:]
    private var usedBrackets: Set<URL> = []
    private var usedLocks: Set<URL> = []
    private let pointer = SKSpriteNode()
    private let curtain = SKSpriteNode(color: .black, size: .zero)
    private var placed: [CGRect] = []
    private var bodies: [(target: SpaceTarget, center: CGPoint, radius: CGFloat)] = []
    private var free = CGRect.zero
    private var scale: CGFloat = 0
    private var bracketTexture: SKTexture?
    private var lockTexture: SKTexture?

    init() {
        pointer.zPosition = 5
        pointer.isHidden = true
        curtain.zPosition = 100
        curtain.anchorPoint = .zero
        curtain.isHidden = true
        root.addChild(pointer)
        root.addChild(curtain)
    }

    func begin(scale: CGFloat, free: CGRect) {
        if scale != self.scale {
            self.scale = scale
            func texture(_ image: CGImage?) -> SKTexture? { image.map { SKTexture(cgImage: $0) } }
            bracketTexture = texture(SpaceMeshes.reticle(NSColor(srgbRed: 1, green: 0.5, blue: 0.16, alpha: 1), scale: scale))
            lockTexture = texture(SpaceMeshes.padlock(scale: scale))
            pointer.texture = texture(SpaceMeshes.reticle(NSColor(srgbRed: 0.6, green: 0.9, blue: 1, alpha: 1), scale: scale))
            for label in labels.values { label.text = "" }
        }
        self.free = free
        placed = []
        bodies = []
        usedBrackets = []
        usedLocks = []
        pointer.isHidden = true
        for label in labels.values { label.wanted = false; label.asked = false }
    }

    /// Planets that labels shouldn't cover (other than their own).
    func avoid(_ bodies: [(SpaceTarget, CGPoint, CGFloat)]) { self.bodies = bodies.map { ($0, $1, $2) } }

    /// Puts a label next to a body and returns where, or nil when there's no room.
    /// One that must show may cover part of a planet, but never another label.
    func place(_ target: SpaceTarget, title: String, caption: String, color: NSColor, below point: CGPoint, clear: CGFloat, large: Bool,
               mustShow: Bool) -> CGRect? {
        let label = labels[target] ?? {
            let label = Label()
            label.node.alpha = 0
            labels[target] = label
            root.addChild(label.node)
            return label
        }()
        label.asked = true
        let text = "\(title)\n\(caption)\n\(large)"
        if label.text != text {
            guard let drawn = SpaceMeshes.label(title: title, caption: caption, captionColor: color, large: large, scale: scale) else { return nil }
            label.text = text
            label.size = drawn.size
            label.node.texture = SKTexture(cgImage: drawn.image)
            label.node.size = drawn.size
        }
        let size = label.size
        // One that's already showing keeps its place a little longer, so labels don't flicker.
        let slack: CGFloat = label.node.alpha > 0.5 ? -1 : 4
        // Under it, over it, or beside it; pushed back in at the edges of the free area.
        let middle = min(max(point.x - size.width / 2, free.minX), max(free.minX, free.maxX - size.width))
        let corners = [CGPoint(x: middle, y: point.y - clear - size.height), CGPoint(x: middle, y: point.y + clear),
                       CGPoint(x: point.x + clear, y: point.y - size.height / 2), CGPoint(x: point.x - clear - size.width, y: point.y - size.height / 2)]
        let spots = free.insetBy(dx: -clear, dy: -clear).contains(point) ? corners.map {
            CGRect(x: $0.x.rounded(), y: $0.y.rounded(), width: size.width, height: size.height)
        }.filter { rect in
            free.insetBy(dx: -1, dy: -1).contains(rect) && !placed.contains { $0.insetBy(dx: -slack, dy: -slack).intersects(rect) }
        } : []
        /// How far the label reaches into another body, in points.
        func overlap(_ rect: CGRect) -> CGFloat {
            bodies.reduce(0) { most, body in
                guard body.target != target else { return most }
                let x = min(max(body.center.x, rect.minX), rect.maxX), y = min(max(body.center.y, rect.minY), rect.maxY)
                return max(most, body.radius - hypot(body.center.x - x, body.center.y - y))
            }
        }
        // The least covering spot when none is clear: text over the bright sun is hard to read.
        guard let rect = spots.first(where: { overlap($0) <= 0 }) ?? (mustShow ? spots.min { overlap($0) < overlap($1) } : nil)
        else { return nil }
        placed.append(rect)
        label.node.position = CGPoint(x: rect.midX, y: rect.midY)
        label.wanted = true
        return rect
    }

    func bracket(_ id: URL, at point: CGPoint, radius: CGFloat) {
        let node = brackets[id] ?? {
            let node = SKSpriteNode(texture: bracketTexture)
            brackets[id] = node
            root.addChild(node)
            return node
        }()
        usedBrackets.insert(id)
        node.position = point
        node.size = CGSize(width: radius * 2, height: radius * 2)
    }

    func lock(_ id: URL, at point: CGPoint) {
        let node = locks[id] ?? {
            let node = SKSpriteNode(texture: lockTexture)
            node.size = CGSize(width: 15, height: 15)
            locks[id] = node
            root.addChild(node)
            return node
        }()
        usedLocks.insert(id)
        node.position = point
    }

    func point(at point: CGPoint, radius: CGFloat) {
        pointer.isHidden = false
        pointer.position = point
        pointer.size = CGSize(width: radius * 2, height: radius * 2)
    }

    func end(_ dt: Float, instantly: Bool) {
        for (target, label) in labels {
            let goal: CGFloat = label.wanted ? 1 : 0
            label.node.alpha = instantly ? goal : label.node.alpha + (goal - label.node.alpha) * CGFloat(1 - exp(-dt * 11))
            if !label.asked && label.node.alpha < 0.02 {
                label.node.removeFromParent()
                labels[target] = nil
            }
        }
        for (id, node) in brackets where !usedBrackets.contains(id) { node.removeFromParent(); brackets[id] = nil }
        for (id, node) in locks where !usedLocks.contains(id) { node.removeFromParent(); locks[id] = nil }
    }

    /// Covers the scene in black, 0 to 1.
    func dim(_ amount: Double, _ size: CGSize) {
        curtain.isHidden = amount <= 0
        curtain.size = size
        curtain.alpha = amount
    }
}
