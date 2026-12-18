import AppKit
import KisaCore
import Metal
import SceneKit
import SwiftUI

/// Which cat pops up: the drawn one, or the 3D model bundled as `Cat.usdz` (see `CatModel`).
enum CatStyle: String, CaseIterable, Identifiable {
    case drawn
    case model3D = "3d"

    var id: Self { self }
    var title: String {
        switch self {
        case .drawn: "Drawn"
        case .model3D: "3D"
        }
    }
}

/// Just for fun: after a screenshot, a cat pops up from the bottom of the screen and takes
/// a flash photo. It runs after the capture is already done, in a click-through window that
/// belongs to Kisa (which the capture filter excludes), so it never appears in images.
@MainActor
enum CatPhotographer {
    private static var windows: [NSWindow] = []
    nonisolated static let flashAt: TimeInterval = 0.6

    /// Returns false when the effect is off, so the caller can play the shutter sound itself.
    @discardableResult
    /// `style` previews a particular cat (from Settings) even when the effect is off.
    static func play(style: CatStyle? = nil, onFlash: @escaping @MainActor () -> Void) -> Bool {
        guard style != nil || Prefs.catPhotographer,
              !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return false }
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
        let model = (style ?? Prefs.catStyle) == .model3D ? CatModel.prototype : nil
        let timing = model == nil ? CatTiming.drawn : CatTiming.squishy
        let host = NSHostingView(rootView: CatFlashView(start: Date(), edge: CatEdge.allCases.randomElement()!,
                                                        along: Double.random(in: 0.15...0.85), model: model,
                                                        timing: timing))
        host.frame = CGRect(origin: .zero, size: screen.frame.size)
        w.contentView = host
        w.orderFrontRegardless()
        windows.append(w)

        Task { @MainActor in
            try? await Task.sleep(for: .seconds(flashAt))
            onFlash()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + timing.duration) {
            w.orderOut(nil)
            windows.removeAll { $0 === w }
        }
        return true
    }
}

/// When the cat leaves. The 3D cat stays longer, so you can watch it slowly uncrumple after the squeeze.
private struct CatTiming {
    var sinkStart: Double
    var duration: Double { sinkStart + 0.4 }
    static let drawn = CatTiming(sinkStart: 1.35)
    static let squishy = CatTiming(sinkStart: 3.6)
}

/// Everything is derived from elapsed time, so the animation is deterministic.
private struct CatPose {
    var drop: Double     // 1 = hidden below the screen edge, 0 = fully up
    var flash: Double    // 0...1
    var eyeOpen: Bool
    var recoil: Double
    let t: Double
    let timing: CatTiming

    init(t: Double, timing: CatTiming = .drawn) {
        self.t = t
        self.timing = timing
        drop = Self.drop(at: t, timing: timing)
        let since = t - CatPhotographer.flashAt
        flash = since >= 0 ? exp(-since * 8) : 0
        eyeOpen = since > 0.15
        recoil = since >= 0 ? exp(-since * 14) : 0
    }

    static func drop(at t: Double, timing: CatTiming) -> Double {
        let rise = 0.38, sinkStart = timing.sinkStart, sinkLen = 0.35
        if t < rise { return 1 - easeOutBack(max(0, t) / rise) }
        if t > sinkStart { let p = min(1, (t - sinkStart) / sinkLen); return p * p }
        return 0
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
    let model: SCNNode?
    let timing: CatTiming

    var body: some View {
        GeometryReader { geo in
            TimelineView(.animation) { timeline in
                let pose = CatPose(t: timeline.date.timeIntervalSince(start), timing: timing)
                let e = edge.point(along: along, in: geo.size)
                let pad = CatCanvas.pad
                let w = CatCanvas.width + 2 * pad, h = CatCanvas.height + 2 * pad
                ZStack {
                    // The 3D cat's flash is a softer pop, so the squish is what you notice.
                    Color.white.opacity((model == nil ? 0.38 : 0.08) * pose.flash)
                    Group {
                        if let model {
                            ZStack {
                                Cat3DView(prototype: model, pose: pose)
                                Canvas { ctx, _ in
                                    ctx.translateBy(x: pad, y: pad)
                                    // Just above the cat's head.
                                    drawFlashBurst(in: &ctx, at: CGPoint(x: 120, y: 10), flash: pose.flash, soft: true)
                                }
                            }
                        } else {
                            CatCanvas(pose: pose)
                        }
                    }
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
            drawFlashBurst(in: &ctx, at: CGPoint(x: flashRect.midX, y: flashRect.midY - 4 * pose.recoil), flash: pose.flash)
        }
    }
}

/// The flash: a soft glow plus short rays around `center`, in the padded canvas's design space.
/// `soft` is a smaller, dimmer pop with fewer rays.
private func drawFlashBurst(in ctx: inout GraphicsContext, at center: CGPoint, flash: Double, soft: Bool = false) {
    guard flash > 0.01 else { return }
    let f = soft ? flash * flash : flash   // fades out faster
    // Soft glow that fades to fully transparent well inside the padded canvas.
    let r = soft ? 34 + 70 * (1 - flash) : 70 + 170 * (1 - flash)
    let peak = soft ? 0.6 : 1
    let glow = Gradient(stops: [
        .init(color: .white.opacity(peak * f), location: 0),
        .init(color: .white.opacity(0.55 * peak * f), location: 0.25),
        .init(color: .white.opacity(0.15 * peak * f), location: 0.6),
        .init(color: .white.opacity(0), location: 1),
    ])
    ctx.fill(Path(ellipseIn: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)),
             with: .radialGradient(glow, center: center, startRadius: 0, endRadius: r))
    var rays = Path()
    let count = soft ? 8 : 10
    for i in 0..<count {
        let a = Double(i) / Double(count) * 2 * .pi + (soft ? .pi / 8 : 0)
        let r0 = soft ? 12 + 12 * (1 - flash) : 16 + 20 * (1 - flash)
        let r1 = r0 + (soft ? 12 * flash + 4 : 26 * flash + 8)
        rays.move(to: CGPoint(x: center.x + cos(a) * r0, y: center.y + sin(a) * r0))
        rays.addLine(to: CGPoint(x: center.x + cos(a) * r1, y: center.y + sin(a) * r1))
    }
    ctx.stroke(rays, with: .color(Color(red: 1, green: 0.95, blue: 0.6).opacity(soft ? 0.7 * f : f)),
               style: StrokeStyle(lineWidth: soft ? 2.5 : 3, lineCap: .round))
}

/// How the 3D cat moves, on top of the shared rise and sink: a small squash and stretch from rising (a
/// heavily damped spring integrated from t = 0 each frame, so the result only depends on t). The crush at
/// the flash is baked, see `CatSquish`.
private struct SquishyMotion {
    var squash = 0.0    // even squash from the spring: > 0 flattens, < 0 stretches

    init(t: Double, timing: CatTiming) {
        let dt = 1.0 / 240
        // About 3.5 Hz and nearly critically damped: dough, not rubber.
        let omega: Double = 2 * .pi * 3.5
        let k: Double = omega * omega, c: Double = 2 * 0.85 * omega
        var s = 0.0, sv = 0.0
        var time = 0.0
        func lift(_ x: Double) -> Double { 1 - CatPose.drop(at: x, timing: timing) }
        while time < t {
            let h = min(dt, t - time)
            let e = 1.0 / 480
            // Stretches as it shoots up and squashes as it brakes (the force follows the lift's acceleration).
            let accel = (lift(time + e) - 2 * lift(time) + lift(time - e)) / (e * e)
            let sa: Double = -k * s - c * sv - 0.3 * accel
            sv += sa * h
            s += sv * h
            time += h
        }
        squash = max(-0.3, min(0.3, s))
    }
}

/// The crush at the flash, baked from a soft-body simulation (`CatSquish.bin` in the app's Resources): a
/// hand closes round the cat, holds it, and lets go, and like the memory-foam toy it slowly comes back
/// into shape over a few seconds. The simulation moves a coarse lattice the cat is embedded in; each
/// keyframe stores how far every lattice node moved. Coordinates are normalised to the cat: origin at the
/// bottom centre of its bounds, 1 = its height.
private struct CatSquish {
    let nx: Int, ny: Int, nz: Int
    let lo: SIMD3<Float>
    let cell: Float
    let times: [Double]
    /// Per keyframe, the displacement of every lattice node (zero where there is no cat).
    let frames: [[SIMD3<Float>]]

    static let url = Bundle.main.url(forResource: "CatSquish", withExtension: "bin")

    init?(data d: Data) {
        guard d.count > 40, String(decoding: d.prefix(4), as: UTF8.self) == "CSQ1" else { return nil }
        final class Reader {
            let d: Data
            var o = 4
            init(_ d: Data) { self.d = d }
            func bits<T: FixedWidthInteger>(_: T.Type) -> T {
                defer { o += MemoryLayout<T>.size }
                return T(littleEndian: d.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: o, as: T.self) })
            }
            func i32() -> Int { Int(Int32(bitPattern: bits(UInt32.self))) }
            func f32() -> Float { Float(bitPattern: bits(UInt32.self)) }
            func f16() -> Float { Half.float(fromBits: bits(UInt16.self)) }
        }
        let r = Reader(d)
        let nx = r.i32(), ny = r.i32(), nz = r.i32()
        let active = r.i32(), count = r.i32()
        guard nx > 1, ny > 1, nz > 1, active > 0, count > 1,
              d.count == 40 + active * 4 + count * 4 + count * active * 6 else { return nil }
        self.nx = nx; self.ny = ny; self.nz = nz
        lo = SIMD3(r.f32(), r.f32(), r.f32())
        cell = r.f32()
        let index = (0..<active).map { _ in r.i32() }
        times = (0..<count).map { _ in Double(r.f32()) }
        frames = (0..<count).map { _ in
            var grid = [SIMD3<Float>](repeating: .zero, count: nx * ny * nz)
            for i in index where i >= 0 && i < grid.count { grid[i] = SIMD3(r.f16(), r.f16(), r.f16()) }
            return grid
        }
    }

    /// Where the point `q` goes in keyframe `f`, and how the deformation bends a normal there.
    func deform(_ q: SIMD3<Float>, frame f: Int) -> (SIMD3<Float>, simd_float3x3) {
        let g = (q - lo) / cell
        let i = min(max(Int(g.x), 0), nx - 2), j = min(max(Int(g.y), 0), ny - 2), k = min(max(Int(g.z), 0), nz - 2)
        let u = g - SIMD3(Float(i), Float(j), Float(k))
        let grid = frames[f]
        var d = SIMD3<Float>.zero
        var dx = SIMD3<Float>.zero, dy = SIMD3<Float>.zero, dz = SIMD3<Float>.zero
        for c in 0..<8 {
            let a = c & 1, b = c >> 1 & 1, e = c >> 2 & 1
            let v = grid[((k + e) * ny + (j + b)) * nx + (i + a)]
            let wx = a == 1 ? u.x : 1 - u.x, wy = b == 1 ? u.y : 1 - u.y, wz = e == 1 ? u.z : 1 - u.z
            let sx: Float = a == 1 ? 1 : -1, sy: Float = b == 1 ? 1 : -1, sz: Float = e == 1 ? 1 : -1
            d += v * (wx * wy * wz)
            dx += v * (sx * wy * wz); dy += v * (wx * sy * wz); dz += v * (wx * wy * sz)
        }
        // Jacobian of q -> q + d(q); normals transform by its inverse transpose.
        let jacobian = simd_float3x3(columns: (SIMD3(1, 0, 0) + dx / cell, SIMD3(0, 1, 0) + dy / cell, SIMD3(0, 0, 1) + dz / cell))
        return (q + d, jacobian.inverse.transpose)
    }

    /// Morph-target weights at time `t` since the flash: the two keyframes around it. Target k is keyframe
    /// k + 1 (keyframe 0 is the cat at rest).
    func weights(at t: Double) -> [(Int, Double)] {
        guard t > 0 else { return [] }
        guard let next = times.firstIndex(where: { $0 > t }) else {
            // Past the end: let the last little bit fade out.
            return [(times.count - 2, exp(-(t - times[times.count - 1]) / 0.6))]
        }
        let prev = next - 1
        let f = (t - times[prev]) / (times[next] - times[prev])
        var w: [(Int, Double)] = [(next - 1, f)]
        if prev > 0 { w.append((prev - 1, 1 - f)) }
        return w
    }
}

/// The 3D cat: `Cat.usdz` in the app's Resources, e.g. a phone scan of a real (squishy) cat.
/// Any scale and origin works; the model is normalised to stand on y = 0 and fit the drawn cat's box.
/// It should be Y-up and face +Z (towards the viewer), which is what Object Capture scans give.
@MainActor
enum CatModel {
    static let url = Bundle.main.url(forResource: "Cat", withExtension: "usdz")
    static var isAvailable: Bool { url != nil }

    fileprivate static let squish: CatSquish? = CatSquish.url.flatMap { try? Data(contentsOf: $0) }.flatMap(CatSquish.init(data:))

    /// Loaded once. Wrapped in a pivot at the cat's bottom centre; every mesh gets the squash shader and,
    /// if there is a baked squish, one morph target per keyframe.
    static let prototype: SCNNode? = {
        guard let url, let scene = try? SCNScene(url: url) else { return nil }
        // Keep the scene's own hierarchy (flattening drops the meshes of some USDZ files) and measure all of it.
        let cat = SCNNode()
        for child in scene.rootNode.childNodes { cat.addChildNode(child) }
        let (lo, hi) = cat.boundingBox
        let size = SCNVector3(hi.x - lo.x, hi.y - lo.y, hi.z - lo.z)
        guard size.x > 0, size.y > 0 else { return nil }
        let bottom = SIMD3<Float>(Float(lo.x + size.x / 2), Float(lo.y), Float(lo.z + size.z / 2))
        let height = Float(size.y)
        // Fit within roughly the drawn cat's 240 × 210 box (scene units are points, see Cat3DView).
        let s = min(230 / size.x, 210 / size.y)
        cat.scale = SCNVector3(s, s, s)
        cat.position = SCNVector3(-(lo.x + size.x / 2) * s, -lo.y * s, -(lo.z + size.z / 2) * s)
        cat.enumerateHierarchy { node, _ in
            guard let geometry = node.geometry else { return }
            let toMesh = node.convertPosition(SCNVector3(lo.x + size.x / 2, lo.y, lo.z + size.z / 2), from: cat)
            let top = node.convertPosition(SCNVector3(0, hi.y, 0), from: cat)
            geometry.shaderModifiers = [.geometry: squashShader]
            geometry.setValue(NSValue(scnVector3: toMesh), forKey: "catBase")
            geometry.setValue(Float(top.y - toMesh.y), forKey: "catHeight")
            for m in geometry.materials {
                // Scans carry their lighting in the texture: keep it, and let the lights add shape and a
                // soft sheen, like the toy's satiny skin.
                m.lightingModel = .blinn
                m.specular.contents = NSColor(white: 0.22, alpha: 1)
                m.shininess = 0.18
                m.normal.intensity = 0.7
            }
            if let squish {
                let morpher = SCNMorpher()
                morpher.calculationMode = .normalized
                morpher.targets = morphTargets(for: geometry, of: node, in: cat, bottom: bottom, height: height, squish: squish)
                node.morpher = morpher
            }
        }
        let pivot = SCNNode()
        pivot.addChildNode(cat)
        return pivot
    }()

    /// One copy of `geometry`'s positions and normals per keyframe, moved by the baked squish.
    private static func morphTargets(for geometry: SCNGeometry, of node: SCNNode, in cat: SCNNode,
                                     bottom: SIMD3<Float>, height: Float, squish: CatSquish) -> [SCNGeometry] {
        guard let vs = geometry.sources(for: .vertex).first, let ns = geometry.sources(for: .normal).first else { return [] }
        func read(_ s: SCNGeometrySource) -> [SIMD3<Float>] {
            guard s.usesFloatComponents, s.bytesPerComponent == 4 else { return [] }
            return s.data.withUnsafeBytes { raw in
                (0..<s.vectorCount).map { i in
                    let o = s.dataOffset + i * s.dataStride
                    return SIMD3(raw.loadUnaligned(fromByteOffset: o, as: Float.self),
                                 raw.loadUnaligned(fromByteOffset: o + 4, as: Float.self),
                                 raw.loadUnaligned(fromByteOffset: o + 8, as: Float.self))
                }
            }
        }
        let positions = read(vs), normals = read(ns)
        guard !positions.isEmpty, positions.count == normals.count else { return [] }
        // Into the cat's normalised space and back.
        let toCat = node.simdConvertTransform(matrix_identity_float4x4, to: cat)
        let fromCat = toCat.inverse
        let q = positions.map { p -> SIMD3<Float> in
            let c = toCat * SIMD4(p, 1)
            return (SIMD3(c.x, c.y, c.z) - bottom) / height
        }
        return (1..<squish.frames.count).map { f in
            var moved: [SIMD3<Float>] = [], bent: [SIMD3<Float>] = []
            moved.reserveCapacity(q.count); bent.reserveCapacity(q.count)
            for i in q.indices {
                let (p, normalMatrix) = squish.deform(q[i], frame: f)
                let c = fromCat * SIMD4(bottom + p * height, 1)
                moved.append(SIMD3(c.x, c.y, c.z))
                bent.append(simd_normalize(normalMatrix * normals[i]))
            }
            let flat = { (v: [SIMD3<Float>]) in v.map { SCNVector3($0.x, $0.y, $0.z) } }
            return SCNGeometry(sources: [SCNGeometrySource(vertices: flat(moved)), SCNGeometrySource(normals: flat(bent))],
                               elements: geometry.elements)
        }
    }

    /// The small even squash and stretch from the motion, with the base planted.
    private static let squashShader = """
    #pragma arguments
    float3 catBase;
    float catHeight;
    float squash;
    #pragma body
    float3 p = _geometry.position.xyz - catBase;
    float sy = 1.0 - squash;
    float sr = 1.0 + squash * 0.5;
    p.y *= sy;
    p.xz *= sr;
    _geometry.position.xyz = p + catBase;
    _geometry.normal = normalize(float3(_geometry.normal.x / sr, _geometry.normal.y / sy, _geometry.normal.z / sr));
    """
}

/// Renders the 3D cat into the same padded canvas as `CatCanvas`. The camera is a long lens far away, set
/// so that on the plane through the cat one scene unit is one point, and the cat's bottom centre lands
/// where the drawn cat's does, with just enough perspective to feel solid.
private struct Cat3DView: NSViewRepresentable {
    let prototype: SCNNode
    let pose: CatPose

    final class Coordinator {
        var geometries: [SCNGeometry] = []
        var morphers: [SCNMorpher] = []
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> SCNView {
        let size = CGSize(width: CatCanvas.width + 2 * CatCanvas.pad, height: CatCanvas.height + 2 * CatCanvas.pad)
        let view = SCNView(frame: CGRect(origin: .zero, size: size))
        view.backgroundColor = .clear
        view.antialiasingMode = .multisampling4X
        view.rendersContinuously = true

        let (scene, cameraNode) = Self.makeScene(prototype: prototype, size: size, coordinator: context.coordinator)
        view.scene = scene
        view.pointOfView = cameraNode
        apply(pose, context.coordinator)
        return view
    }

    /// The scene: camera, lights and this cat's own copy of the model. Also used for the Settings thumbnail.
    static func makeScene(prototype: SCNNode, size: CGSize, coordinator: Coordinator) -> (SCNScene, SCNNode) {
        let scene = SCNScene()
        let camera = SCNCamera()
        let fov = 18.0
        camera.fieldOfView = fov
        camera.projectionDirection = .vertical
        let distance = Double(size.height / 2) / tan(fov / 2 * .pi / 180)
        camera.zNear = 100
        camera.zFar = distance + 2000
        let cameraNode = SCNNode()
        cameraNode.camera = camera
        cameraNode.position = SCNVector3(0, 0, distance)
        scene.rootNode.addChildNode(cameraNode)

        func light(_ type: SCNLight.LightType, _ intensity: CGFloat, _ angles: SCNVector3 = SCNVector3Zero, shadow: Bool = false) {
            let l = SCNLight()
            l.type = type
            l.intensity = intensity
            if shadow {
                // Soft self-shadowing, so dents and folds read as real shapes.
                l.castsShadow = true
                l.shadowMode = .forward
                l.shadowSampleCount = 16
                l.shadowRadius = 6
                l.shadowColor = NSColor(white: 0, alpha: 0.45)
                l.orthographicScale = 260
                l.shadowMapSize = CGSize(width: 2048, height: 2048)
                l.zNear = 10
                l.zFar = 4000
            }
            let node = SCNNode()
            node.light = l
            node.eulerAngles = angles
            if shadow { node.position = SCNVector3(0, 0, 0) }
            scene.rootNode.addChildNode(node)
        }
        light(.ambient, 480)
        light(.directional, 820, SCNVector3(-0.55, -0.45, 0), shadow: true)  // key: from above, front-left
        light(.directional, 220, SCNVector3(-0.1, 0.7, 0))                   // fill from the right
        light(.directional, 320, SCNVector3(-0.2, .pi - 0.6, 0))             // rim from behind

        // Each cat gets its own copies of the geometry and morpher, so its squish is its own.
        let cat = prototype.clone()
        cat.enumerateHierarchy { node, _ in
            guard let g = node.geometry?.copy() as? SCNGeometry else { return }
            node.geometry = g
            coordinator.geometries.append(g)
            if let shared = node.morpher {
                let m = SCNMorpher()
                m.calculationMode = shared.calculationMode
                m.targets = shared.targets
                node.morpher = m
                coordinator.morphers.append(m)
            }
        }
        // The drawn cat's bottom centre is at (120, 210) in its design space; the canvas centre is the origin.
        // The 3D cat sits 24 points lower, so it peeks over the edge and its base stays mostly out of sight.
        cat.position = SCNVector3(0, -(CatCanvas.height / 2) - 24, 0)
        // Tipped forward a little so it looks at you rather than over your head.
        cat.eulerAngles = SCNVector3(-0.12, 0, 0)
        scene.rootNode.addChildNode(cat)

        return (scene, cameraNode)
    }

    func updateNSView(_ view: SCNView, context: Context) {
        apply(pose, context.coordinator)
    }

    private func apply(_ pose: CatPose, _ c: Coordinator) {
        let m = SquishyMotion(t: pose.t, timing: pose.timing)
        for g in c.geometries { g.setValue(Float(m.squash), forKey: "squash") }
        guard let squish = CatModel.squish else { return }
        let weights = squish.weights(at: pose.t - CatPhotographer.flashAt)
        for morpher in c.morphers {
            for k in 0..<morpher.targets.count { morpher.setWeight(0, forTargetAt: k) }
            for (k, w) in weights where k < morpher.targets.count { morpher.setWeight(CGFloat(w), forTargetAt: k) }
        }
    }
}

// MARK: - Settings: choosing a cat

/// The choices in Settings' cat picker. "None" is the `catPhotographer` switch being off.
enum CatChoice: String, CaseIterable, Identifiable {
    case none, drawn, squishy
    var id: Self { self }

    @MainActor static var available: [CatChoice] { CatModel.isAvailable ? allCases : [.none, .drawn] }

    var name: String {
        switch self {
        case .none: "No Cat"
        case .drawn: "Classic"
        case .squishy: "Squishy"
        }
    }
    var blurb: String {
        switch self {
        case .none: "Just the shutter"
        case .drawn: "The hand-drawn original"
        case .squishy: "3D scan, by Atli"
        }
    }
    var style: CatStyle? {
        switch self {
        case .none: nil
        case .drawn: .drawn
        case .squishy: .model3D
        }
    }
}

/// A cat peeking up from the bottom of a small stage, as it does from the screen edge.
/// The drawn cat comes alive while `animating` (hover); the 3D cat is a still render.
struct CatStagePreview: View {
    let choice: CatChoice
    let animating: Bool

    /// The part of the padded cat canvas the stage shows: the cat plus a little room, its base on the edge.
    private static let crop = CGRect(x: CatCanvas.pad - 60, y: CatCanvas.pad - 75,
                                     width: CatCanvas.width + 120, height: CatCanvas.height + 75)
    private static var canvasSize: CGSize {
        CGSize(width: CatCanvas.width + 2 * CatCanvas.pad, height: CatCanvas.height + 2 * CatCanvas.pad)
    }

    var body: some View {
        GeometryReader { geo in
            let scale = min(geo.size.width / Self.crop.width, geo.size.height / Self.crop.height)
            Group {
                switch choice {
                case .none:
                    EmptyView()
                case .drawn:
                    if animating {
                        TimelineView(.animation) { tl in
                            // Loop the whole pop-up, flash and all, with a short pause hidden below the edge.
                            let t = tl.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 2.2)
                            cropped(CatCanvas(pose: CatPose(t: t)))
                        }
                    } else {
                        cropped(CatCanvas(pose: CatPose(t: 0.5)))
                    }
                case .squishy:
                    if let image = CatSnapshot.squishy {
                        cropped(Image(nsImage: image).resizable())
                    } else {
                        ProgressView().controlSize(.small)
                    }
                }
            }
            .scaleEffect(scale, anchor: .topLeading)
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
            .offset(x: (geo.size.width - Self.crop.width * scale) / 2,
                    y: geo.size.height - Self.crop.height * scale)
        }
        .clipped()
    }

    /// Lays a full padded canvas out so that `crop` sits at the origin, `crop`-sized.
    private func cropped(_ content: some View) -> some View {
        content
            .frame(width: Self.canvasSize.width, height: Self.canvasSize.height)
            .offset(x: -Self.crop.minX, y: -Self.crop.minY)
            .frame(width: Self.crop.width, height: Self.crop.height, alignment: .topLeading)
            .clipped()
    }
}

/// A still of the 3D cat at rest, rendered once off screen for the Settings picker.
@MainActor
enum CatSnapshot {
    static let squishy: NSImage? = {
        guard let prototype = CatModel.prototype else { return nil }
        let size = CGSize(width: CatCanvas.width + 2 * CatCanvas.pad, height: CatCanvas.height + 2 * CatCanvas.pad)
        let (scene, camera) = Cat3DView.makeScene(prototype: prototype, size: size, coordinator: Cat3DView.Coordinator())
        scene.background.contents = NSColor.clear
        let renderer = SCNRenderer(device: MTLCreateSystemDefaultDevice(), options: nil)
        renderer.scene = scene
        renderer.pointOfView = camera
        let image = renderer.snapshot(atTime: 0, with: CGSize(width: size.width * 2, height: size.height * 2),
                                      antialiasingMode: .multisampling4X)
        image.size = size
        return image
    }()
}
