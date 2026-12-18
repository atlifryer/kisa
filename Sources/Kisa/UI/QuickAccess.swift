import AppKit
import AVFoundation
import SwiftUI

enum QuickItem {
    case image(Capture)
    case video(URL)
}

/// Floating thumbnails in the bottom-left corner after each capture (CleanShot's "Quick Access Overlay").
@MainActor
final class QuickAccessManager {
    static let shared = QuickAccessManager()
    private var panels: [QuickAccessPanel] = []
    static let size = CGSize(width: 240, height: 156)

    func show(_ item: QuickItem) {
        let p = QuickAccessPanel(item: item, manager: self)
        panels.append(p)
        if panels.count > 5, let oldest = panels.first { close(oldest) }
        layout(animated: false)
        p.alphaValue = 0
        p.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.2
            p.animator().alphaValue = 1
        }
    }

    /// Opens the newest screenshot thumbnail in the editor and dismisses it. False if there's none.
    func editNewest() -> Bool {
        guard let p = panels.last(where: { if case .image = $0.item { true } else { false } }) else { return false }
        p.edit()
        return true
    }

    func close(_ p: QuickAccessPanel) {
        panels.removeAll { $0 === p }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.15
            p.animator().alphaValue = 0
        }, completionHandler: {
            p.orderOut(nil)
        })
        layout(animated: true)
    }

    private func layout(animated: Bool) {
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main ?? NSScreen.screens[0]
        let vf = screen.visibleFrame
        var y = vf.minY + 20
        // Newest at the bottom.
        for p in panels.reversed() {
            let frame = CGRect(x: vf.minX + 20, y: y, width: Self.size.width, height: Self.size.height)
            p.setFrame(frame, display: true, animate: animated)
            y += Self.size.height + 12
        }
    }
}

final class QuickAccessModel: ObservableObject {
    @Published var hovering = false
    @Published var thumbnail: NSImage?
    @Published var subtitle: String = ""
}

final class QuickAccessPanel: NSPanel {
    let item: QuickItem
    private weak var manager: QuickAccessManager?
    private let model = QuickAccessModel()
    private var dismissTimer: Timer?
    private var dragFile: URL?

    init(item: QuickItem, manager: QuickAccessManager) {
        self.item = item
        self.manager = manager
        super.init(contentRect: CGRect(origin: .zero, size: QuickAccessManager.size),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isFloatingPanel = true
        level = .floating
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        switch item {
        case let .image(c):
            model.thumbnail = c.nsImage
            model.subtitle = "\(c.image.width) × \(c.image.height)"
        case let .video(url):
            model.subtitle = url.lastPathComponent
            Task { @MainActor [model] in
                let gen = AVAssetImageGenerator(asset: AVURLAsset(url: url))
                gen.appliesPreferredTrackTransform = true
                gen.maximumSize = CGSize(width: 600, height: 600)
                if let img = try? await gen.image(at: .zero).image {
                    model.thumbnail = NSImage(cgImage: img, size: .zero)
                }
            }
        }

        let isVideo: Bool = { if case .video = item { return true } else { return false } }()
        let view = QuickAccessView(
            model: model,
            isVideo: isVideo,
            onCopy: { [weak self] in self?.copy() },
            onSave: { [weak self] in self?.save() },
            onEdit: { [weak self] in self?.edit() },
            onClose: { [weak self] in self?.dismiss() },
            dragProvider: { [weak self] in self?.dragItem() ?? NSItemProvider() }
        )
        let hosting = NSHostingView(rootView: view)
        let container = HoverView(frame: CGRect(origin: .zero, size: QuickAccessManager.size))
        container.onHover = { [weak self] inside in
            self?.model.hovering = inside
            if inside { self?.dismissTimer?.invalidate() } else { self?.scheduleDismiss() }
        }
        hosting.frame = container.bounds
        hosting.autoresizingMask = [.width, .height]
        container.addSubview(hosting)
        contentView = container
        scheduleDismiss()
    }

    override var canBecomeKey: Bool { true }

    private func scheduleDismiss() {
        dismissTimer?.invalidate()
        dismissTimer = Timer.scheduledTimer(withTimeInterval: 15, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.dismiss() }
        }
    }

    private func dismiss() {
        dismissTimer?.invalidate()
        manager?.close(self)
    }

    private func copy() {
        switch item {
        case let .image(c): Output.copy(c)
        case let .video(url): Output.copyFile(url)
        }
        dismiss()
    }

    private func save() {
        switch item {
        case let .image(c):
            if let url = Output.save(c) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
        case let .video(url):
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }
        dismiss()
    }

    func edit() {
        switch item {
        case let .image(c): EditorWindowController.open(c)
        case let .video(url): NSWorkspace.shared.open(url)
        }
        dismiss()
    }

    private func dragItem() -> NSItemProvider {
        switch item {
        case let .image(c):
            if dragFile == nil { dragFile = Output.tempFile(c) }
            if let f = dragFile, let p = NSItemProvider(contentsOf: f) { return p }
            return NSItemProvider(object: c.nsImage)
        case let .video(url):
            return NSItemProvider(contentsOf: url) ?? NSItemProvider()
        }
    }
}

/// Hover tracking that works even though the panel is never key.
final class HoverView: NSView {
    var onHover: ((Bool) -> Void)?
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { onHover?(true) }
    override func mouseExited(with event: NSEvent) { onHover?(false) }
}

struct QuickAccessView: View {
    @ObservedObject var model: QuickAccessModel
    let isVideo: Bool
    let onCopy: () -> Void
    let onSave: () -> Void
    let onEdit: () -> Void
    let onClose: () -> Void
    let dragProvider: () -> NSItemProvider

    var body: some View {
        ZStack {
            Color(white: 0.12)
            if let img = model.thumbnail {
                Image(nsImage: img)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .padding(6)
            }
            if isVideo && !model.hovering {
                Image(systemName: "play.circle.fill")
                    .font(.system(size: 34))
                    .foregroundStyle(.white.opacity(0.85))
                    .shadow(radius: 4)
            }
            if model.hovering {
                Color.black.opacity(0.5)
                VStack(spacing: 8) {
                    pill(isVideo ? "Copy File" : "Copy", action: onCopy)
                    pill(isVideo ? "Show in Finder" : "Save", action: onSave)
                }
                VStack {
                    HStack {
                        circleButton("xmark", action: onClose)
                        Spacer()
                        circleButton(isVideo ? "play.fill" : "pencil", action: onEdit)
                    }
                    Spacer()
                    Text(model.subtitle)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.white.opacity(0.7))
                        .lineLimit(1)
                }
                .padding(8)
            }
        }
        .frame(width: QuickAccessManager.size.width, height: QuickAccessManager.size.height)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.white.opacity(0.18)))
        .animation(.easeOut(duration: 0.12), value: model.hovering)
        .onDrag(dragProvider)
    }

    private func pill(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.black)
                .frame(width: 120, height: 28)
                .background(Capsule().fill(.white))
        }
        .buttonStyle(.plain)
    }

    private func circleButton(_ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(.black)
                .frame(width: 22, height: 22)
                .background(Circle().fill(.white))
        }
        .buttonStyle(.plain)
    }
}
