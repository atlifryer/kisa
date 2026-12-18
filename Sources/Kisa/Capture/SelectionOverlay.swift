import AppKit
import KisaCore

enum OverlayMode {
    case screenshot, record, scrolling, measure
    /// Like `.screenshot`, but starts out picking a window.
    case window
}

/// A window that can be picked in the overlay: its ID, owner and frame in global CoreGraphics
/// coordinates (origin top-left of the primary display), front to back.
struct PickableWindow {
    let id: CGWindowID
    let owner: String
    let cgFrame: CGRect

    /// Normal app windows on screen, frontmost first (not Kisa's own, the menu bar, the Dock or the desktop).
    static func onScreen() -> [PickableWindow] {
        let own = ProcessInfo.processInfo.processIdentifier
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return [] }
        return list.compactMap { info in
            guard (info[kCGWindowLayer as String] as? Int) == 0,
                  (info[kCGWindowOwnerPID as String] as? Int32) != own,
                  (info[kCGWindowAlpha as String] as? Double ?? 1) > 0.01,
                  let number = info[kCGWindowNumber as String] as? Int,
                  let bounds = info[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds),
                  frame.width >= 40, frame.height >= 40 else { return nil }
            return PickableWindow(id: CGWindowID(number), owner: info[kCGWindowOwnerName as String] as? String ?? "",
                                  cgFrame: frame)
        }
    }

    /// The frame in `screen`'s local AppKit coordinates (origin bottom-left of that screen).
    func localRect(on screen: NSScreen) -> CGRect {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? screen.frame.height
        let global = CGRect(x: cgFrame.minX, y: primaryHeight - cgFrame.maxY, width: cgFrame.width, height: cgFrame.height)
        return global.offsetBy(dx: -screen.frame.minX, dy: -screen.frame.minY)
    }
}

struct FrozenScreen {
    let screen: NSScreen
    let image: CGImage
}

struct SelectionResult {
    let screen: NSScreen
    /// Selected rect in the screen's local AppKit coordinates (points, origin bottom-left).
    let rect: CGRect
    let frozen: CGImage
    /// Set when a window was picked rather than an area.
    var windowID: CGWindowID? = nil

    var scale: CGFloat { CGFloat(frozen.width) / screen.frame.width }

    var croppedImage: CGImage? {
        let s = scale
        let px = CGRect(x: rect.minX * s, y: (screen.frame.height - rect.maxY) * s,
                        width: rect.width * s, height: rect.height * s).integral
        return frozen.cropping(to: px)
    }
}

/// Shows a borderless window per screen displaying a frozen screenshot, and lets the
/// user drag a selection, or measure distances on screen.
@MainActor
final class OverlayController {
    private static var current: OverlayController?
    static var isActive: Bool { current != nil }

    private var windows: [OverlayWindow] = []
    private let completion: (SelectionResult?) -> Void

    static func run(mode: OverlayMode, frozen: [FrozenScreen], completion: @escaping (SelectionResult?) -> Void) {
        guard current == nil, !frozen.isEmpty else { return }
        let c = OverlayController(mode: mode, frozen: frozen, completion: completion)
        current = c
        c.show()
    }

    private init(mode: OverlayMode, frozen: [FrozenScreen], completion: @escaping (SelectionResult?) -> Void) {
        self.completion = completion
        // Listed before the overlay goes up, so it never includes the overlay itself.
        let pickable = PickableWindow.onScreen()
        windows = frozen.map { fs in
            let w = OverlayWindow(screen: fs.screen)
            let v = OverlayView(frame: CGRect(origin: .zero, size: fs.screen.frame.size), frozen: fs, mode: mode)
            v.windowTargets = pickable.map { ($0, $0.localRect(on: fs.screen)) }
            v.onFinish = { [weak self] r in self?.finish(r) }
            v.onRepeat = { [weak self, weak v] in
                if self?.repeatLastArea() == false { v?.showToast("No previous area yet") }
            }
            w.contentView = v
            return w
        }
    }

    private func show() {
        NSApp.activate()
        let mouse = NSEvent.mouseLocation
        for w in windows { w.orderFrontRegardless() }
        let key = windows.first { $0.frame.contains(mouse) } ?? windows.first
        key?.makeKey()
        if let key, let v = key.contentView as? OverlayView {
            key.makeFirstResponder(v)
            v.setMouse(CGPoint(x: mouse.x - key.frame.minX, y: mouse.y - key.frame.minY))
        }
        NSCursor.crosshair.set()
    }

    /// Finishes with the last selected area (R), on whichever screen it was. False if there isn't one.
    private func repeatLastArea() -> Bool {
        guard let last = Prefs.lastArea,
              let v = windows.compactMap({ $0.contentView as? OverlayView }).first(where: { $0.frozen.screen.displayID == last.displayID })
        else { return false }
        let rect = last.rect.intersection(v.bounds)
        guard rect.width >= 2, rect.height >= 2 else { return false }
        finish(SelectionResult(screen: v.frozen.screen, rect: rect, frozen: v.frozen.image))
        return true
    }

    private func finish(_ r: SelectionResult?) {
        // Remember areas (not picked windows) for Repeat Last Area.
        if let r, r.windowID == nil { Prefs.lastArea = (r.screen.displayID, r.rect) }
        for w in windows { w.orderOut(nil) }
        windows = []
        OverlayController.current = nil
        NSCursor.arrow.set()
        completion(r)
    }
}

final class OverlayWindow: NSWindow {
    init(screen: NSScreen) {
        super.init(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        setFrame(screen.frame, display: false)
        level = .screenSaver
        isOpaque = true
        backgroundColor = .black
        hasShadow = false
        isReleasedWhenClosed = false
        acceptsMouseMovedEvents = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

final class OverlayView: NSView {
    let frozen: FrozenScreen
    let mode: OverlayMode
    var onFinish: ((SelectionResult?) -> Void)?
    var onRepeat: (() -> Void)?
    /// Windows that can be picked, frontmost first, with their frames in this screen's local coordinates.
    var windowTargets: [(window: PickableWindow, rect: CGRect)] = []

    private var measuring: Bool
    /// Picking a window instead of dragging an area (Space switches).
    private var pickingWindow: Bool
    private var pixels: PixelBuffer?
    private var mouse: CGPoint?
    private var dragStart: CGPoint?
    private var dragEnd: CGPoint?
    private var ruler: (CGPoint, CGPoint)?
    private var toast: String?
    private var toastWork: DispatchWorkItem?
    private let imgScale: CGFloat

    private let accent = NSColor(srgbRed: 1, green: 0.18, blue: 0.55, alpha: 1)

    init(frame: CGRect, frozen: FrozenScreen, mode: OverlayMode) {
        self.frozen = frozen
        self.mode = mode
        self.measuring = mode == .measure
        self.pickingWindow = mode == .window
        self.imgScale = CGFloat(frozen.image.width) / max(frame.width, 1)
        super.init(frame: frame)
        let img = frozen.image
        DispatchQueue.global(qos: .userInteractive).async { [weak self] in
            let pb = PixelBuffer(image: img)
            DispatchQueue.main.async { [weak self] in
                self?.pixels = pb
                self?.needsDisplay = true
            }
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero,
                                       options: [.mouseMoved, .activeAlways, .inVisibleRect, .mouseEnteredAndExited, .cursorUpdate],
                                       owner: self))
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }
    override func cursorUpdate(with event: NSEvent) { NSCursor.crosshair.set() }

    // MARK: Coordinates

    private func point(_ e: NSEvent) -> CGPoint {
        let p = convert(e.locationInWindow, from: nil)
        return CGPoint(x: min(max(p.x, 0), bounds.width), y: min(max(p.y, 0), bounds.height))
    }

    /// View point → pixel (column, row-from-top) in the frozen image.
    private func pixel(_ p: CGPoint) -> (x: Int, y: Int) {
        let x = Int(p.x * imgScale), y = Int((bounds.height - p.y) * imgScale)
        return (min(max(x, 0), frozen.image.width - 1), min(max(y, 0), frozen.image.height - 1))
    }

    private func pixelAligned(_ r: CGRect) -> CGRect {
        let s = imgScale
        let x0 = (r.minX * s).rounded() / s, y0 = (r.minY * s).rounded() / s
        let x1 = (r.maxX * s).rounded() / s, y1 = (r.maxY * s).rounded() / s
        return CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
    }

    /// The frontmost window under the pointer, when picking windows.
    private var hoveredWindow: (window: PickableWindow, rect: CGRect)? {
        guard pickingWindow, !measuring, let m = mouse else { return nil }
        return windowTargets.first { $0.rect.contains(m) }
    }

    private var selectionRect: CGRect? {
        guard !measuring, !pickingWindow, let a = dragStart, let b = dragEnd else { return nil }
        let r = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
        return pixelAligned(r.intersection(bounds))
    }

    // MARK: Events

    func setMouse(_ p: CGPoint) {
        mouse = p
        needsDisplay = true
    }

    override func mouseEntered(with event: NSEvent) {
        window?.makeKey()
        window?.makeFirstResponder(self)
    }

    override func mouseExited(with event: NSEvent) {
        mouse = nil
        needsDisplay = true
    }

    override func mouseMoved(with event: NSEvent) {
        mouse = point(event)
        NSCursor.crosshair.set()
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        let p = point(event)
        dragStart = p
        dragEnd = p
        ruler = nil
        mouse = p
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard let a = dragStart else { return }
        var p = point(event)
        // Dragging while picking a window selects an area after all.
        if pickingWindow && hypot(p.x - a.x, p.y - a.y) > 3 { pickingWindow = false }
        if event.modifierFlags.contains(.shift) {
            if measuring {
                // Snap the ruler to horizontal / vertical.
                if abs(p.x - a.x) > abs(p.y - a.y) { p.y = a.y } else { p.x = a.x }
            } else {
                // Square selection.
                let side = max(abs(p.x - a.x), abs(p.y - a.y))
                p = CGPoint(x: a.x + (p.x >= a.x ? side : -side), y: a.y + (p.y >= a.y ? side : -side))
            }
        }
        dragEnd = p
        mouse = p
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard let a = dragStart, let b = dragEnd else { return }
        let moved = hypot(b.x - a.x, b.y - a.y) > 3
        if measuring {
            if moved {
                ruler = (a, b)
            } else if let text = edgeMeasurementText(at: a) {
                copyString(text)
                showToast("Copied \(text)")
            }
            dragStart = nil
            dragEnd = nil
            needsDisplay = true
            return
        }
        if pickingWindow {
            dragStart = nil
            dragEnd = nil
            guard let target = hoveredWindow else { return }
            let rect = target.rect.intersection(bounds)
            guard rect.width >= 2, rect.height >= 2 else { return }
            onFinish?(SelectionResult(screen: frozen.screen, rect: rect, frozen: frozen.image, windowID: target.window.id))
            return
        }
        let rect = moved ? (selectionRect ?? bounds) : bounds
        dragStart = nil
        dragEnd = nil
        guard rect.width >= 2, rect.height >= 2 else { needsDisplay = true; return }
        onFinish?(SelectionResult(screen: frozen.screen, rect: rect, frozen: frozen.image))
    }

    override func rightMouseDown(with event: NSEvent) { onFinish?(nil) }

    override func keyDown(with event: NSEvent) {
        switch Int(event.keyCode) {
        case 53: // esc
            if measuring && ruler != nil { ruler = nil; needsDisplay = true } else { onFinish?(nil) }
        case 15: // R: the last area again
            onRepeat?()
        case 49: // Space: switch between dragging an area and picking a window
            if (mode == .screenshot || mode == .window) && !measuring && dragStart == nil {
                pickingWindow.toggle()
                needsDisplay = true
            }
        case 46: // M
            if mode == .screenshot || mode == .measure || mode == .window {
                pickingWindow = false
                measuring.toggle()
                ruler = nil
                dragStart = nil
                dragEnd = nil
                needsDisplay = true
            }
        case 8 where event.modifierFlags.contains(.command): // ⌘C copies current measurement
            if measuring, let m = mouse, let text = edgeMeasurementText(at: m) {
                copyString(text)
                showToast("Copied \(text)")
            }
        default:
            super.keyDown(with: event)
        }
    }

    // MARK: Measurement helpers

    private func fmt(_ v: CGFloat) -> String {
        abs(v - v.rounded()) < 0.05 ? "\(Int(v.rounded()))" : String(format: "%.1f", v)
    }

    private func edgeBox(at p: CGPoint) -> EdgeBox? {
        guard let pixels else { return nil }
        let (x, y) = pixel(p)
        return EdgeScanner.box(in: pixels, x: x, y: y)
    }

    private func edgeMeasurementText(at p: CGPoint) -> String? {
        guard let box = edgeBox(at: p) else { return nil }
        return "\(fmt(CGFloat(box.width) / imgScale)) × \(fmt(CGFloat(box.height) / imgScale))"
    }

    private func copyString(_ s: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
    }

    func showToast(_ s: String) {
        toast = s
        toastWork?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.toast = nil; self?.needsDisplay = true }
        toastWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4, execute: w)
        needsDisplay = true
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.interpolationQuality = .high
        ctx.draw(frozen.image, in: bounds)

        if measuring {
            drawMeasure(ctx)
        } else if pickingWindow {
            drawWindowPick(ctx)
        } else {
            drawSelection(ctx)
        }
        drawHint(ctx)
        if let toast {
            drawPill(toast, center: CGPoint(x: bounds.midX, y: bounds.midY), font: .systemFont(ofSize: 15, weight: .semibold))
        }
    }

    private func drawSelection(_ ctx: CGContext) {
        if let r = selectionRect, r.width > 0, r.height > 0 {
            ctx.setFillColor(NSColor.black.withAlphaComponent(0.4).cgColor)
            ctx.addRect(bounds)
            ctx.addRect(r)
            ctx.fillPath(using: .evenOdd)
            ctx.setStrokeColor(NSColor.white.cgColor)
            ctx.setLineWidth(1)
            ctx.stroke(r.insetBy(dx: -0.5, dy: -0.5))

            let label = "\(fmt(r.width)) × \(fmt(r.height))"
            var c = CGPoint(x: r.maxX - 40, y: r.minY - 18)
            if c.y < 16 { c.y = r.minY + 18 }
            drawPill(label, center: c)
            if let m = mouse { drawLoupe(ctx, at: m) }
        } else {
            ctx.setFillColor(NSColor.black.withAlphaComponent(0.12).cgColor)
            ctx.fill(bounds)
            if let m = mouse {
                ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.55).cgColor)
                ctx.setLineWidth(1)
                ctx.setLineDash(phase: 0, lengths: [4, 4])
                ctx.strokeLineSegments(between: [
                    CGPoint(x: 0, y: m.y.rounded() + 0.5), CGPoint(x: bounds.width, y: m.y.rounded() + 0.5),
                    CGPoint(x: m.x.rounded() + 0.5, y: 0), CGPoint(x: m.x.rounded() + 0.5, y: bounds.height),
                ])
                ctx.setLineDash(phase: 0, lengths: [])
                drawLoupe(ctx, at: m)
            }
        }
    }

    private func drawWindowPick(_ ctx: CGContext) {
        ctx.setFillColor(NSColor.black.withAlphaComponent(0.35).cgColor)
        guard let target = hoveredWindow else {
            ctx.fill(bounds)
            return
        }
        let r = target.rect
        ctx.addRect(bounds)
        ctx.addRect(r)
        ctx.fillPath(using: .evenOdd)
        ctx.setFillColor(accent.withAlphaComponent(0.12).cgColor)
        ctx.fill(r)
        ctx.setStrokeColor(accent.cgColor)
        ctx.setLineWidth(3)
        ctx.stroke(r.insetBy(dx: 1.5, dy: 1.5))
        let label = target.window.owner.isEmpty ? "\(fmt(r.width)) × \(fmt(r.height))"
            : "\(target.window.owner)  ·  \(fmt(r.width)) × \(fmt(r.height))"
        drawPill(label, center: clampedLabel(CGPoint(x: r.midX, y: r.midY)), background: accent.withAlphaComponent(0.95))
    }

    private func drawMeasure(_ ctx: CGContext) {
        let color = accent.cgColor
        if let m = mouse, dragStart == nil, let box = edgeBox(at: m) {
            let s = imgScale
            let left = CGFloat(box.minX) / s, right = CGFloat(box.maxX + 1) / s
            let top = bounds.height - CGFloat(box.minY) / s, bottom = bounds.height - CGFloat(box.maxY + 1) / s
            let y = (m.y * s).rounded(.down) / s + 0.5 / s, x = (m.x * s).rounded(.down) / s + 0.5 / s
            ctx.setStrokeColor(color)
            ctx.setLineWidth(1)
            ctx.strokeLineSegments(between: [
                CGPoint(x: left, y: y), CGPoint(x: right, y: y),
                CGPoint(x: x, y: bottom), CGPoint(x: x, y: top),
                // End ticks
                CGPoint(x: left + 0.5, y: y - 5), CGPoint(x: left + 0.5, y: y + 5),
                CGPoint(x: right - 0.5, y: y - 5), CGPoint(x: right - 0.5, y: y + 5),
                CGPoint(x: x - 5, y: bottom + 0.5), CGPoint(x: x + 5, y: bottom + 0.5),
                CGPoint(x: x - 5, y: top - 0.5), CGPoint(x: x + 5, y: top - 0.5),
            ])
            let w = CGFloat(box.width) / s, h = CGFloat(box.height) / s
            drawPill("\(fmt(w)) × \(fmt(h))", center: clampedLabel(CGPoint(x: m.x + 50, y: m.y - 22)),
                     background: accent.withAlphaComponent(0.95))
            drawLoupe(ctx, at: m)
        }

        let line: (CGPoint, CGPoint)? = ruler ?? {
            if let a = dragStart, let b = dragEnd { return (a, b) }
            return nil
        }()
        if let (a, b) = line {
            ctx.setStrokeColor(color)
            ctx.setLineWidth(1.5)
            ctx.strokeLineSegments(between: [a, b])
            ctx.setFillColor(color)
            for p in [a, b] { ctx.fillEllipse(in: CGRect(x: p.x - 3, y: p.y - 3, width: 6, height: 6)) }
            let dx = abs(b.x - a.x), dy = abs(b.y - a.y), len = hypot(dx, dy)
            var text = "\(fmt(len)) pt"
            if dx > 1 && dy > 1 { text += "  ·  \(fmt(dx)) × \(fmt(dy))" }
            drawPill(text, center: clampedLabel(CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2 + 18)),
                     background: accent.withAlphaComponent(0.95))
        }
    }

    private func clampedLabel(_ p: CGPoint) -> CGPoint {
        CGPoint(x: min(max(p.x, 70), bounds.width - 70), y: min(max(p.y, 16), bounds.height - 16))
    }

    private func drawLoupe(_ ctx: CGContext, at m: CGPoint) {
        let cells = 15
        let size: CGFloat = 120
        let cell = size / CGFloat(cells)
        let (px, py) = pixel(m)
        let half = cells / 2
        let src = CGRect(x: px - half, y: py - half, width: cells, height: cells)
        let imageRect = CGRect(x: 0, y: 0, width: frozen.image.width, height: frozen.image.height)
        let clipped = src.intersection(imageRect)

        var origin = CGPoint(x: m.x + 24, y: m.y - 24 - size)
        if origin.x + size > bounds.width - 8 { origin.x = m.x - 24 - size }
        if origin.y < 40 { origin.y = m.y + 24 }
        let lr = CGRect(origin: origin, size: CGSize(width: size, height: size))
        let shape = CGPath(roundedRect: lr, cornerWidth: 10, cornerHeight: 10, transform: nil)

        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -2), blur: 8, color: NSColor.black.withAlphaComponent(0.5).cgColor)
        ctx.addPath(shape)
        ctx.setFillColor(NSColor.black.cgColor)
        ctx.fillPath()
        ctx.restoreGState()

        ctx.saveGState()
        ctx.addPath(shape)
        ctx.clip()
        ctx.interpolationQuality = .none
        if !clipped.isNull, let sub = frozen.image.cropping(to: clipped) {
            let dx = (clipped.minX - src.minX) * cell
            let dTop = (clipped.minY - src.minY) * cell
            let dest = CGRect(x: lr.minX + dx, y: lr.maxY - dTop - clipped.height * cell,
                              width: clipped.width * cell, height: clipped.height * cell)
            ctx.draw(sub, in: dest)
        }
        // Pixel grid
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.08).cgColor)
        ctx.setLineWidth(0.5)
        for i in 1..<cells {
            let o = CGFloat(i) * cell
            ctx.strokeLineSegments(between: [CGPoint(x: lr.minX + o, y: lr.minY), CGPoint(x: lr.minX + o, y: lr.maxY),
                                             CGPoint(x: lr.minX, y: lr.minY + o), CGPoint(x: lr.maxX, y: lr.minY + o)])
        }
        let center = CGRect(x: lr.minX + CGFloat(half) * cell, y: lr.minY + CGFloat(half) * cell, width: cell, height: cell)
        ctx.setStrokeColor(NSColor.black.cgColor)
        ctx.setLineWidth(2)
        ctx.stroke(center.insetBy(dx: -1, dy: -1))
        ctx.setStrokeColor(NSColor.white.cgColor)
        ctx.setLineWidth(1)
        ctx.stroke(center)
        ctx.restoreGState()

        ctx.addPath(shape)
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.9).cgColor)
        ctx.setLineWidth(1.5)
        ctx.strokePath()

        // Coordinates (points, origin top-left of this screen) and colour under cursor.
        var info = "\(Int(m.x)), \(Int(bounds.height - m.y))"
        if let pixels {
            let c = pixels.rgb(x: px, y: py)
            info += "   #" + String(format: "%02X%02X%02X", c.r, c.g, c.b)
        }
        drawPill(info, center: CGPoint(x: lr.midX, y: lr.minY - 14), font: .monospacedDigitSystemFont(ofSize: 11, weight: .medium))
    }

    private func drawHint(_ ctx: CGContext) {
        // Only on the screen the mouse is on.
        guard mouse != nil || dragStart != nil else { return }
        let text: String
        switch (mode, measuring) {
        case (_, true):
            text = "Hover to measure  ·  Drag for a ruler (⇧ to snap)  ·  Click to copy" + (mode == .screenshot || mode == .measure ? "  ·  M capture" : "") + "  ·  Esc"
        case (.screenshot, _) where pickingWindow, (.window, _) where pickingWindow, (.measure, _) where pickingWindow:
            text = "Click a window to capture it  ·  Drag for an area  ·  Space area  ·  R last area  ·  Esc"
        case (.screenshot, _), (.measure, _), (.window, _):
            text = "Drag to capture  ·  Click for full screen  ·  ⇧ square  ·  Space window  ·  R last area  ·  M measure  ·  Esc"
        case (.record, _):
            text = "Drag to select the recording area  ·  Click for full screen  ·  R last area  ·  Esc"
        case (.scrolling, _):
            text = "Drag over the content you want to scroll  ·  R last area  ·  Esc"
        }
        drawPill(text, center: CGPoint(x: bounds.midX, y: bounds.height - 60), font: .systemFont(ofSize: 13, weight: .medium))
    }

    private func drawPill(_ text: String, center: CGPoint, font: NSFont = .systemFont(ofSize: 12, weight: .semibold),
                          background: NSColor = NSColor.black.withAlphaComponent(0.75)) {
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.white]
        let size = (text as NSString).size(withAttributes: attrs)
        let pad = CGSize(width: 10, height: 5)
        var r = CGRect(x: center.x - size.width / 2 - pad.width, y: center.y - size.height / 2 - pad.height,
                       width: size.width + pad.width * 2, height: size.height + pad.height * 2)
        r.origin.x = min(max(r.origin.x, 4), bounds.width - r.width - 4)
        r.origin.y = min(max(r.origin.y, 4), bounds.height - r.height - 4)
        let path = NSBezierPath(roundedRect: r, xRadius: r.height / 2, yRadius: r.height / 2)
        background.setFill()
        path.fill()
        (text as NSString).draw(at: CGPoint(x: r.minX + pad.width, y: r.minY + pad.height), withAttributes: attrs)
    }
}
