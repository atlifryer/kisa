import AppKit
import QuartzCore

/// Shows mouse clicks during a recording: a dot while the button is held (it follows drags)
/// and a ripple when it is released. It is a transparent, click-through window over the
/// recorded region; the recorder lets this one Kisa window into the video.
@MainActor
final class ClickOverlay {
    let window: NSWindow
    private let host: NSView
    private var monitor: Any?
    private var pressed: [Int: CAShapeLayer] = [:]   // by mouse button number

    static let radius: CGFloat = 20

    init(globalRect: CGRect, screen: NSScreen) {
        let w = NSWindow(contentRect: globalRect, styleMask: .borderless, backing: .buffered, defer: false)
        w.setFrame(globalRect, display: false)
        w.isOpaque = false
        w.backgroundColor = .clear
        w.ignoresMouseEvents = true
        w.hasShadow = false
        w.isReleasedWhenClosed = false
        w.level = .screenSaver
        w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        let v = NSView(frame: CGRect(origin: .zero, size: globalRect.size))
        v.wantsLayer = true
        v.layer?.contentsScale = screen.backingScaleFactor
        w.contentView = v
        window = w
        host = v
    }

    func start() {
        window.orderFrontRegardless()
        // Watching other apps' mouse events needs no extra permission (only key events do).
        monitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .leftMouseUp, .leftMouseDragged,
                       .rightMouseDown, .rightMouseUp, .rightMouseDragged,
                       .otherMouseDown, .otherMouseUp, .otherMouseDragged]
        ) { [weak self] event in
            let type = event.type
            let button = event.buttonNumber
            let point = NSEvent.mouseLocation
            MainActor.assumeIsolated { self?.handle(type, button: button, at: point) }
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        pressed.removeAll()
        window.orderOut(nil)
    }

    private func handle(_ type: NSEvent.EventType, button: Int, at global: CGPoint) {
        let p = CGPoint(x: global.x - window.frame.minX, y: global.y - window.frame.minY)
        switch type {
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            if let old = pressed.removeValue(forKey: button) { release(old) }
            guard host.bounds.insetBy(dx: -Self.radius, dy: -Self.radius).contains(p) else { return }
            let dot = makeDot(at: p, color: color(for: button))
            host.layer?.addSublayer(dot)
            pressed[button] = dot
            let pop = CASpringAnimation(keyPath: "transform.scale")
            pop.fromValue = 0.4
            pop.toValue = 1
            pop.damping = 14
            pop.initialVelocity = 8
            pop.duration = pop.settlingDuration
            dot.add(pop, forKey: "pop")
        case .leftMouseDragged, .rightMouseDragged, .otherMouseDragged:
            guard let dot = pressed[button] else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            dot.position = p
            CATransaction.commit()
        case .leftMouseUp, .rightMouseUp, .otherMouseUp:
            if let dot = pressed.removeValue(forKey: button) { release(dot) }
        default:
            break
        }
    }

    private func color(for button: Int) -> NSColor {
        switch button {
        case 0: .systemYellow
        case 1: .systemBlue
        default: .systemPurple
        }
    }

    private func makeDot(at p: CGPoint, color: NSColor) -> CAShapeLayer {
        let r = Self.radius
        let dot = CAShapeLayer()
        dot.contentsScale = host.layer?.contentsScale ?? 2
        dot.bounds = CGRect(x: 0, y: 0, width: r * 2, height: r * 2)
        dot.position = p
        dot.path = CGPath(ellipseIn: dot.bounds.insetBy(dx: 1.5, dy: 1.5), transform: nil)
        dot.fillColor = color.withAlphaComponent(0.35).cgColor
        dot.strokeColor = color.cgColor
        dot.lineWidth = 2.5
        // A dark halo keeps the ring visible on light and yellow backgrounds.
        dot.shadowColor = NSColor.black.cgColor
        dot.shadowOpacity = 0.45
        dot.shadowRadius = 2
        dot.shadowOffset = .zero
        return dot
    }

    /// Expands the dot into a fading ring, then removes it.
    private func release(_ dot: CAShapeLayer) {
        CATransaction.begin()
        CATransaction.setCompletionBlock { dot.removeFromSuperlayer() }
        let grow = CABasicAnimation(keyPath: "transform.scale")
        grow.fromValue = dot.presentation()?.value(forKeyPath: "transform.scale") ?? 1
        grow.toValue = 1.9
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1
        fade.toValue = 0
        let fill = CABasicAnimation(keyPath: "fillColor")
        fill.toValue = NSColor.clear.cgColor
        let group = CAAnimationGroup()
        group.animations = [grow, fade, fill]
        group.duration = 0.38
        group.timingFunction = CAMediaTimingFunction(name: .easeOut)
        group.fillMode = .forwards
        group.isRemovedOnCompletion = false
        dot.add(group, forKey: "release")
        CATransaction.commit()
    }
}
