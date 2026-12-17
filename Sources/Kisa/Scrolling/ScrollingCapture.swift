import AppKit
import ApplicationServices
import ScreenCaptureKit
import KisaCore
import SwiftUI

final class ScrollSessionModel: ObservableObject {
    @Published var heightPoints = 0
    @Published var status = "Scroll down slowly…"
    @Published var autoScrolling = false
    @Published var preview: NSImage?
}

/// Scrolling capture: repeatedly grabs a region while the user (or auto-scroll) scrolls,
/// and stitches the frames into one tall image.
@MainActor
final class ScrollingCaptureController {
    private static var current: ScrollingCaptureController?
    static var isActive: Bool { current != nil }

    private let screen: NSScreen
    private let localRect: CGRect
    private let model = ScrollSessionModel()
    private let stitcher = ScrollStitcher(maxHeight: 30_000)
    private var border: RegionBorderWindow?
    private var panel: NSPanel?
    private var loopTask: Task<Void, Never>?
    private var running = false
    private var unchangedStreak = 0
    private var cancelled = false

    static func start(screen: NSScreen, localRect: CGRect) {
        guard current == nil else { return }
        let c = ScrollingCaptureController(screen: screen, localRect: localRect)
        current = c
        c.begin()
    }

    /// The hotkey pressed again during a session finishes it.
    static func finishCurrent() {
        current?.finish()
    }

    private init(screen: NSScreen, localRect: CGRect) {
        self.screen = screen
        self.localRect = localRect
    }

    private func begin() {
        let global = screen.globalRect(fromLocal: localRect)
        let b = RegionBorderWindow(globalRect: global, color: .systemBlue, dashed: true)
        b.orderFrontRegardless()
        border = b
        showPanel(near: global)
        running = true
        loopTask = Task { await self.loop() }
    }

    private func showPanel(near region: CGRect) {
        let size = CGSize(width: 430, height: 64)
        let vf = screen.visibleFrame
        var origin = CGPoint(x: region.midX - size.width / 2, y: region.minY - size.height - 14)
        if origin.y < vf.minY + 8 { origin.y = region.maxY + 14 }
        if origin.y + size.height > vf.maxY - 8 { origin.y = region.minY + 14 } // fall back to inside the region
        origin.x = min(max(origin.x, vf.minX + 8), vf.maxX - size.width - 8)

        let p = NSPanel(contentRect: CGRect(origin: origin, size: size), styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: false)
        p.level = .statusBar
        p.isFloatingPanel = true
        p.backgroundColor = .clear
        p.isOpaque = false
        p.hasShadow = true
        p.isReleasedWhenClosed = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.isMovableByWindowBackground = true
        p.contentView = NSHostingView(rootView: ScrollHUD(
            model: model,
            onAuto: { [weak self] in self?.toggleAutoScroll() },
            onCancel: { [weak self] in self?.cancel() },
            onDone: { [weak self] in self?.finish() }
        ))
        p.orderFrontRegardless()
        panel = p
    }

    // MARK: Capture loop

    private func loop() async {
        let filter: SCContentFilter
        do {
            let content = try await ScreenCapture.content()
            filter = try ScreenCapture.filter(for: screen, in: content)
        } catch {
            model.status = "Capture failed: \(error.localizedDescription)"
            return
        }
        let cfg = ScreenCapture.configuration(for: screen, localRect: localRect)
        let stitcher = self.stitcher

        while running {
            do {
                let img = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg)
                let result = await Task.detached(priority: .userInitiated) { () -> ScrollStitcher.AddResult in
                    guard let pb = PixelBuffer(image: img) else { return .noMatch }
                    return stitcher.add(pb)
                }.value
                handle(result)
            } catch {
                model.status = "Capture error: \(error.localizedDescription)"
            }
            guard running else { break }
            if model.autoScrolling {
                scrollStep()
                try? await Task.sleep(for: .milliseconds(320))
            } else {
                try? await Task.sleep(for: .milliseconds(90))
            }
        }
    }

    private func handle(_ result: ScrollStitcher.AddResult) {
        let scale = screen.backingScaleFactor
        model.heightPoints = Int(CGFloat(stitcher.height) / scale)
        switch result {
        case .first:
            model.status = model.autoScrolling ? "Auto-scrolling…" : "Scroll down slowly…"
        case .appended:
            unchangedStreak = 0
            model.status = model.autoScrolling ? "Auto-scrolling…" : "Capturing… keep scrolling"
        case .unchanged:
            unchangedStreak += 1
            if model.autoScrolling && unchangedStreak >= 4 {
                model.status = "Reached the end"
                finish()
            }
        case .noMatch:
            model.status = "Lost track – scroll back up a little, then slower"
        case .full:
            model.status = "Maximum height reached"
            finish()
        case .sizeMismatch:
            break
        }
    }

    // MARK: Auto-scroll

    private func toggleAutoScroll() {
        if !model.autoScrolling {
            let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            guard AXIsProcessTrustedWithOptions(opts) else {
                model.status = "Allow Kisa in Accessibility settings to auto-scroll"
                return
            }
        }
        model.autoScrolling.toggle()
        unchangedStreak = 0
        if model.autoScrolling {
            // Scroll events go to whatever is under the pointer.
            CGWarpMouseCursorPosition(screen.cgGlobalPoint(fromLocal: CGPoint(x: localRect.midX, y: localRect.midY)))
        }
    }

    private func scrollStep() {
        let amount = Int32(max(40, localRect.height * 0.45))
        let center = screen.cgGlobalPoint(fromLocal: CGPoint(x: localRect.midX, y: localRect.midY))
        guard let ev = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: -amount, wheel2: 0, wheel3: 0) else { return }
        ev.location = center
        ev.post(tap: .cghidEventTap)
    }

    // MARK: Finish

    private func cancel() {
        cancelled = true
        finish()
    }

    private func finish() {
        guard running else { return }
        running = false
        model.autoScrolling = false
        Task {
            await loopTask?.value
            border?.orderOut(nil)
            panel?.orderOut(nil)
            border = nil
            panel = nil
            ScrollingCaptureController.current = nil
            guard !cancelled else { return }
            let stitcher = self.stitcher
            let image = await Task.detached(priority: .userInitiated) { stitcher.makeImage() }.value
            if let image {
                AppDelegate.shared?.deliver(Capture(image: image, scale: screen.backingScaleFactor))
            }
        }
    }
}

struct ScrollHUD: View {
    @ObservedObject var model: ScrollSessionModel
    let onAuto: () -> Void
    let onCancel: () -> Void
    let onDone: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "arrow.down.doc")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(.white)
            VStack(alignment: .leading, spacing: 2) {
                Text(model.status)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Text("\(model.heightPoints) pt tall")
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.6))
            }
            Spacer(minLength: 4)
            Button(action: onAuto) {
                Image(systemName: model.autoScrolling ? "pause.fill" : "arrow.down.to.line")
            }
            .help(model.autoScrolling ? "Pause auto-scroll" : "Auto-scroll")
            Button("Cancel", action: onCancel)
            Button("Done", action: onDone).buttonStyle(.borderedProminent)
        }
        .controlSize(.regular)
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color(white: 0.1).opacity(0.92)))
        .environment(\.colorScheme, .dark)
    }
}
