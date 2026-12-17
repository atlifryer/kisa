import AppKit
import SwiftUI

/// Just for fun: after a screenshot, a cat pops up from the bottom of the screen and takes
/// a flash photo. It runs after the capture is already done, in a click-through window that
/// belongs to Kisa (which the capture filter excludes), so it never appears in images.
@MainActor
enum CatPhotographer {
    private static var windows: [NSWindow] = []
    static let duration: TimeInterval = 1.75
    nonisolated static let flashAt: TimeInterval = 0.6

    /// Returns false when the effect is off, so the caller can play the shutter sound itself.
    @discardableResult
    static func play(onFlash: @escaping @MainActor () -> Void) -> Bool {
        guard Prefs.catPhotographer, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return false }
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main ?? NSScreen.screens[0]

        let w = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        w.setFrame(screen.frame, display: false)
        w.isOpaque = false
        w.backgroundColor = .clear
        w.hasShadow = false
        w.ignoresMouseEvents = true
        w.isReleasedWhenClosed = false
        w.level = .screenSaver
        w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        // Pop in from a random edge, somewhere away from the corners.
        let host = NSHostingView(rootView: CatFlashView(start: Date(), edge: CatEdge.allCases.randomElement()!,
                                                        along: Double.random(in: 0.15...0.85)))
        host.frame = CGRect(origin: .zero, size: screen.frame.size)
        w.contentView = host
        w.orderFrontRegardless()
        windows.append(w)

        Task { @MainActor in
            try? await Task.sleep(for: .seconds(flashAt))
            onFlash()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + duration) {
            w.orderOut(nil)
            windows.removeAll { $0 === w }
        }
        return true
    }
}

/// Everything is derived from elapsed time, so the animation is deterministic.
private struct CatPose {
    var drop: Double     // 1 = hidden below the screen edge, 0 = fully up
    var flash: Double    // 0...1
    var eyeOpen: Bool
    var recoil: Double

    init(t: Double) {
        let rise = 0.38, sinkStart = 1.35, sinkLen = 0.35
        if t < rise {
            drop = 1 - Self.easeOutBack(t / rise)
        } else if t > sinkStart {
            let p = min(1, (t - sinkStart) / sinkLen)
            drop = p * p
        } else {
            drop = 0
        }
        let since = t - CatPhotographer.flashAt
        flash = since >= 0 ? exp(-since * 8) : 0
        eyeOpen = since > 0.15
        recoil = since >= 0 ? exp(-since * 14) : 0
    }

    private static func easeOutBack(_ x: Double) -> Double {
        let c1 = 1.6, c3 = c1 + 1
        return 1 + c3 * pow(x - 1, 3) + c1 * pow(x - 1, 2)
    }
}

private enum CatEdge: CaseIterable {
    case bottom, top, left, right

    /// Rotation that points the cat's bottom at this edge (positive = clockwise).
    var angle: Angle {
        switch self {
        case .bottom: .degrees(0)
        case .top: .degrees(180)
        case .left: .degrees(90)
        case .right: .degrees(-90)
        }
    }

    func point(along f: Double, in size: CGSize) -> CGPoint {
        switch self {
        case .bottom: CGPoint(x: size.width * f, y: size.height)
        case .top: CGPoint(x: size.width * f, y: 0)
        case .left: CGPoint(x: 0, y: size.height * f)
        case .right: CGPoint(x: size.width, y: size.height * f)
        }
    }
}

private struct CatFlashView: View {
    let start: Date
    let edge: CatEdge
    let along: Double

    var body: some View {
        GeometryReader { geo in
            TimelineView(.animation) { timeline in
                let pose = CatPose(t: timeline.date.timeIntervalSince(start))
                let e = edge.point(along: along, in: geo.size)
                let pad = CatCanvas.pad
                let w = CatCanvas.width + 2 * pad, h = CatCanvas.height + 2 * pad
                ZStack {
                    Color.white.opacity(0.38 * pose.flash)
                    CatCanvas(pose: pose)
                        .frame(width: w, height: h)
                        // Slide along the cat's own "down", then turn it to face the chosen edge
                        // around the bottom-centre of the cat, which sits exactly on the edge.
                        .offset(y: pose.drop * 240)
                        .rotationEffect(edge.angle, anchor: UnitPoint(x: 0.5, y: (pad + CatCanvas.height) / h))
                        .position(x: e.x, y: e.y - (pad + CatCanvas.height - h / 2))
                }
            }
        }
        .ignoresSafeArea()
    }
}

private struct CatCanvas: View {
    let pose: CatPose

    /// Design size of the cat; the canvas is padded so the flash glow can fade out without clipping.
    static let width: CGFloat = 240
    static let height: CGFloat = 210
    static let pad: CGFloat = 280

    private let fur = Color(red: 0.96, green: 0.65, blue: 0.35)
    private let furDark = Color(red: 0.78, green: 0.45, blue: 0.20)
    private let pink = Color(red: 1.0, green: 0.62, blue: 0.68)
    private let ink = Color(red: 0.20, green: 0.15, blue: 0.13)

    var body: some View {
        Canvas { ctx, _ in
            // Local design space is 240 × 210 inside the padding; the cat's bottom sits on the screen edge.
            ctx.translateBy(x: Self.pad, y: Self.pad)
            let line = StrokeStyle(lineWidth: 3.5, lineCap: .round, lineJoin: .round)

            // Body
            let body = Path(ellipseIn: CGRect(x: 40, y: 165, width: 160, height: 100))
            ctx.fill(body, with: .color(fur))
            ctx.stroke(body, with: .color(furDark), style: line)

            // Ears
            for flip in [false, true] {
                func x(_ v: CGFloat) -> CGFloat { flip ? 240 - v : v }
                var ear = Path()
                ear.move(to: CGPoint(x: x(62), y: 82))
                ear.addLine(to: CGPoint(x: x(66), y: 26))
                ear.addLine(to: CGPoint(x: x(106), y: 60))
                ear.closeSubpath()
                ctx.fill(ear, with: .color(fur))
                ctx.stroke(ear, with: .color(furDark), style: line)
                var inner = Path()
                inner.move(to: CGPoint(x: x(71), y: 72))
                inner.addLine(to: CGPoint(x: x(73), y: 42))
                inner.addLine(to: CGPoint(x: x(96), y: 62))
                inner.closeSubpath()
                ctx.fill(inner, with: .color(pink))
            }

            // Head
            let head = Path(ellipseIn: CGRect(x: 50, y: 50, width: 140, height: 120))
            ctx.fill(head, with: .color(fur))
            ctx.stroke(head, with: .color(furDark), style: line)

            // Forehead stripes
            var stripes = Path()
            for (x, len) in [(108.0, 16.0), (120.0, 20.0), (132.0, 16.0)] {
                stripes.move(to: CGPoint(x: x, y: 56))
                stripes.addLine(to: CGPoint(x: x, y: 56 + len))
            }
            ctx.stroke(stripes, with: .color(furDark), style: StrokeStyle(lineWidth: 4, lineCap: .round))

            // Visible eye (the other one is behind the viewfinder): squinting while aiming, then wide open.
            if pose.eyeOpen {
                ctx.fill(Path(ellipseIn: CGRect(x: 72, y: 96, width: 16, height: 19)), with: .color(ink))
                ctx.fill(Path(ellipseIn: CGRect(x: 77, y: 99, width: 5, height: 5)), with: .color(.white))
            } else {
                var squint = Path()
                squint.move(to: CGPoint(x: 70, y: 108))
                squint.addQuadCurve(to: CGPoint(x: 90, y: 108), control: CGPoint(x: 80, y: 99))
                ctx.stroke(squint, with: .color(ink), style: line)
            }

            // Whiskers (left side)
            var whiskers = Path()
            for (dy, ey) in [(-4.0, -12.0), (2.0, 2.0), (8.0, 16.0)] {
                whiskers.move(to: CGPoint(x: 66, y: 142 + dy))
                whiskers.addLine(to: CGPoint(x: 28, y: 142 + ey))
            }
            ctx.stroke(whiskers, with: .color(ink.opacity(0.7)), style: StrokeStyle(lineWidth: 2, lineCap: .round))

            // Nose and mouth, peeking out under the camera
            var nose = Path()
            nose.move(to: CGPoint(x: 74, y: 150))
            nose.addLine(to: CGPoint(x: 86, y: 150))
            nose.addLine(to: CGPoint(x: 80, y: 157))
            nose.closeSubpath()
            ctx.fill(nose, with: .color(pink))
            var mouth = Path()
            mouth.move(to: CGPoint(x: 80, y: 157))
            mouth.addQuadCurve(to: CGPoint(x: 72, y: 164), control: CGPoint(x: 78, y: 165))
            mouth.move(to: CGPoint(x: 80, y: 157))
            mouth.addQuadCurve(to: CGPoint(x: 88, y: 164), control: CGPoint(x: 82, y: 165))
            ctx.stroke(mouth, with: .color(ink), style: StrokeStyle(lineWidth: 2.5, lineCap: .round))

            // Camera (kicks back a little when the flash fires)
            var cam = ctx
            cam.translateBy(x: 0, y: -4 * pose.recoil)
            let body2 = Path(roundedRect: CGRect(x: 104, y: 98, width: 96, height: 60), cornerRadius: 11)
            let bump = Path(roundedRect: CGRect(x: 124, y: 86, width: 30, height: 16), cornerRadius: 4)
            cam.fill(bump, with: .color(Color(white: 0.22)))
            cam.fill(body2, with: .color(Color(white: 0.18)))
            cam.stroke(body2, with: .color(.black), style: StrokeStyle(lineWidth: 2.5))
            cam.fill(Path(CGRect(x: 104, y: 112, width: 96, height: 8)), with: .color(Color(white: 0.28)))
            // Lens
            cam.fill(Path(ellipseIn: CGRect(x: 133, y: 107, width: 44, height: 44)), with: .color(Color(white: 0.35)))
            cam.fill(Path(ellipseIn: CGRect(x: 140, y: 114, width: 30, height: 30)), with: .color(Color(red: 0.08, green: 0.1, blue: 0.16)))
            cam.fill(Path(ellipseIn: CGRect(x: 146, y: 119, width: 8, height: 8)), with: .color(.white.opacity(0.8)))
            // Shutter button
            cam.fill(Path(roundedRect: CGRect(x: 110, y: 91, width: 12, height: 8), cornerRadius: 2), with: .color(.red))
            // Flash unit
            let flashRect = CGRect(x: 172, y: 89, width: 24, height: 14)
            cam.fill(Path(roundedRect: flashRect, cornerRadius: 3), with: .color(Color(white: 0.85 + 0.15 * pose.flash)))
            cam.stroke(Path(roundedRect: flashRect, cornerRadius: 3), with: .color(.black), style: StrokeStyle(lineWidth: 2))

            // Paws holding the camera
            for c in [CGPoint(x: 104, y: 140), CGPoint(x: 200, y: 140)] {
                let paw = Path(ellipseIn: CGRect(x: c.x - 15, y: c.y - 13, width: 30, height: 26))
                cam.fill(paw, with: .color(fur))
                cam.stroke(paw, with: .color(furDark), style: StrokeStyle(lineWidth: 3))
                var toes = Path()
                toes.move(to: CGPoint(x: c.x - 5, y: c.y + 5)); toes.addLine(to: CGPoint(x: c.x - 5, y: c.y + 11))
                toes.move(to: CGPoint(x: c.x + 5, y: c.y + 5)); toes.addLine(to: CGPoint(x: c.x + 5, y: c.y + 11))
                cam.stroke(toes, with: .color(furDark), style: StrokeStyle(lineWidth: 2, lineCap: .round))
            }

            // Flash burst
            if pose.flash > 0.01 {
                let center = CGPoint(x: flashRect.midX, y: flashRect.midY - 4 * pose.recoil)
                // Soft glow that fades to fully transparent well inside the padded canvas.
                let r = 70 + 170 * (1 - pose.flash)
                let glow = Gradient(stops: [
                    .init(color: .white.opacity(pose.flash), location: 0),
                    .init(color: .white.opacity(0.55 * pose.flash), location: 0.25),
                    .init(color: .white.opacity(0.15 * pose.flash), location: 0.6),
                    .init(color: .white.opacity(0), location: 1),
                ])
                ctx.fill(Path(ellipseIn: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)),
                         with: .radialGradient(glow, center: center, startRadius: 0, endRadius: r))
                var rays = Path()
                for i in 0..<10 {
                    let a = Double(i) / 10 * 2 * .pi
                    let r0 = 16 + 20 * (1 - pose.flash), r1 = r0 + 26 * pose.flash + 8
                    rays.move(to: CGPoint(x: center.x + cos(a) * r0, y: center.y + sin(a) * r0))
                    rays.addLine(to: CGPoint(x: center.x + cos(a) * r1, y: center.y + sin(a) * r1))
                }
                ctx.stroke(rays, with: .color(Color(red: 1, green: 0.95, blue: 0.6).opacity(pose.flash)),
                           style: StrokeStyle(lineWidth: 3, lineCap: .round))
            }
        }
    }
}
