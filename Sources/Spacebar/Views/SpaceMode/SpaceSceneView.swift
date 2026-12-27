import AppKit
import SceneKit
import SwiftUI

/// The 3D scene in SwiftUI. SwiftUI only hands over a new `SpaceWorld` when the model changes;
/// everything that moves is the engine's business.
struct SpaceSceneView: NSViewRepresentable {
    let world: SpaceWorld
    let insets: NSEdgeInsets
    let reduceMotion: Bool
    let pointedAt: SpaceTarget?
    /// The pointer moved onto something, or off it.
    let onPoint: (SpaceTarget?) -> Void
    let onPick: (SpaceTarget) -> Void
    let onKey: (Key) -> Void

    enum Key { case previous, next, open, toggle, back }

    func makeNSView(context: Context) -> SpaceSceneNSView {
        let view = SpaceSceneNSView()
        update(view)
        return view
    }

    func updateNSView(_ view: SpaceSceneNSView, context: Context) { update(view) }

    private func update(_ view: SpaceSceneNSView) {
        view.onPoint = onPoint
        view.onPick = onPick
        view.onKey = onKey
        view.show(world, insets: insets, reduceMotion: reduceMotion, pointedAt: pointedAt)
    }

    static func dismantleNSView(_ view: SpaceSceneNSView, coordinator: ()) { view.shutDown() }
}

final class SpaceSceneNSView: SCNView {
    var onPoint: (SpaceTarget?) -> Void = { _ in }
    var onPick: (SpaceTarget) -> Void = { _ in }
    var onKey: (SpaceSceneView.Key) -> Void = { _ in }

    private let engine = SpaceEngine()
    private var shown: SpaceWorld?
    private var observers: [NSObjectProtocol] = []
    /// Draw until then even in an inactive window, so it never stays black or out of date.
    private var settleUntil = Date.distantPast
    private var pressed: NSPoint?
    private var dragged = false

    init() {
        super.init(frame: .zero, options: [SCNView.Option.preferredRenderingAPI.rawValue: NSNumber(value: SCNRenderingAPI.metal.rawValue)])
        backgroundColor = .black
        scene = engine.scene
        pointOfView = engine.cameraNode
        overlaySKScene = engine.overlay
        delegate = engine
        antialiasingMode = .multisampling4X
        allowsCameraControl = false
        autoenablesDefaultLighting = false
        preferredFramesPerSecond = ProcessInfo.processInfo.isLowPowerModeEnabled ? 30 : 60
        setPlaying(false)
        // The list next to the scene says and does the same for VoiceOver.
        setAccessibilityElement(false)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    func show(_ world: SpaceWorld, insets: NSEdgeInsets, reduceMotion: Bool, pointedAt: SpaceTarget?) {
        let changed = world != shown
        shown = world
        engine.post {
            if changed { $0.world = world }
            $0.insets = insets
            $0.reduceMotion = reduceMotion
            $0.pointedAt = pointedAt
        }
        if changed { settle() }
    }

    // MARK: Drawing only while someone can see it

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        stopObserving()
        guard let window else { return setPlaying(false) }
        let center = NotificationCenter.default
        let changes: [(Notification.Name, Any?)] = [
            (NSWindow.didChangeOcclusionStateNotification, window), (NSWindow.didBecomeMainNotification, window),
            (NSWindow.didResignMainNotification, window), (NSWindow.didMiniaturizeNotification, window),
            (NSWindow.didDeminiaturizeNotification, window), (NSWindow.didChangeBackingPropertiesNotification, window),
            (NSApplication.didBecomeActiveNotification, nil), (NSApplication.didResignActiveNotification, nil),
        ]
        observers = changes.map { name, object in
            center.addObserver(forName: name, object: object, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.updatePlaying() }
            }
        }
        settle()
        // Coming here with the mouse, arrow keys should work right away. Walking through the
        // sidebar with the keyboard, focus stays there.
        if NSApp.currentEvent?.type == .leftMouseUp || NSApp.currentEvent?.type == .leftMouseDown {
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.window?.makeFirstResponder(self)
            }
        }
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        guard newSize.width > 0, newSize.height > 0 else { return }
        settle()
    }

    private func settle() {
        settleUntil = Date().addingTimeInterval(4)
        updatePlaying()
        DispatchQueue.main.asyncAfter(deadline: .now() + 4.1) { [weak self] in self?.updatePlaying() }
    }

    private func updatePlaying() {
        let size = bounds.size, scale = window?.backingScaleFactor ?? 2
        engine.post { $0.size = size; $0.scale = scale }
        guard let window, window.occlusionState.contains(.visible), !window.isMiniaturized else { return setPlaying(false) }
        // A confirmation on top of the window doesn't make it inactive.
        let active = NSApp.isActive && (window.isMainWindow || window.isKeyWindow || window.attachedSheet != nil)
        setPlaying(active || Date() < settleUntil)
    }

    private func setPlaying(_ playing: Bool) {
        guard rendersContinuously != playing || isPlaying != playing else { return }
        engine.post { $0.paused = !playing }
        scene?.isPaused = !playing
        rendersContinuously = playing
        isPlaying = playing
    }

    private func stopObserving() {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
    }

    /// Stops drawing and lets go of the scene as soon as the page closes.
    func shutDown() {
        setPlaying(false)
        stopObserving()
        delegate = nil
        overlaySKScene = nil
        scene = nil
        onPoint = { _ in }
        onPick = { _ in }
        onKey = { _ in }
    }

    // MARK: Mouse

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.filter { $0.owner === self }.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    private func target(of event: NSEvent) -> SpaceTarget? { engine.target(at: convert(event.locationInWindow, from: nil)) }

    override func mouseMoved(with event: NSEvent) {
        let target = target(of: event)
        (target == nil ? NSCursor.arrow : .pointingHand).set()
        onPoint(target)
    }

    override func mouseExited(with event: NSEvent) {
        NSCursor.arrow.set()
        onPoint(nil)
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        pressed = convert(event.locationInWindow, from: nil)
        dragged = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard let pressed else { return }
        let point = convert(event.locationInWindow, from: nil)
        // A shaky click is still a click.
        if !dragged && hypot(point.x - pressed.x, point.y - pressed.y) < 4 { return }
        dragged = true
        engine.post { $0.drag += SIMD2(-Float(event.deltaX), Float(event.deltaY)) * 0.006 }
    }

    override func mouseUp(with event: NSEvent) {
        defer { pressed = nil }
        guard pressed != nil, !dragged, let target = target(of: event) else { return }
        onPick(target)
    }

    override func scrollWheel(with event: NSEvent) {
        let step = Float(event.scrollingDeltaY) * (event.hasPreciseScrollingDeltas ? 0.004 : 0.05)
        engine.post { $0.zoom -= step }
    }

    override func magnify(with event: NSEvent) { engine.post { $0.zoom -= Float(event.magnification) } }

    // MARK: Keyboard. Nothing here can start a clean.

    override var acceptsFirstResponder: Bool { true }
    override var canBecomeKeyView: Bool { true }

    override func keyDown(with event: NSEvent) {
        guard event.modifierFlags.intersection([.command, .option, .control]).isEmpty else { return super.keyDown(with: event) }
        switch event.keyCode {
        case 126: onKey(.previous)
        case 125: onKey(.next)
        case 124, 36, 76: onKey(.open)
        case 49: onKey(.toggle)
        case 123, 53: onKey(.back)
        default: super.keyDown(with: event)
        }
    }
}
