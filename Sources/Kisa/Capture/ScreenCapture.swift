import AppKit
import ScreenCaptureKit

extension NSScreen {
    var displayID: CGDirectDisplayID {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
    }

    /// Converts a rect in this screen's local AppKit coordinates (origin bottom-left)
    /// to display-local ScreenCaptureKit coordinates (origin top-left).
    func displayRect(fromLocal r: CGRect) -> CGRect {
        CGRect(x: r.minX, y: frame.height - r.maxY, width: r.width, height: r.height)
    }

    /// Local (origin bottom-left of this screen) → global AppKit coordinates.
    func globalRect(fromLocal r: CGRect) -> CGRect {
        r.offsetBy(dx: frame.minX, dy: frame.minY)
    }

    /// Local point → global CoreGraphics coordinates (origin top-left of the primary display), used by CGEvent.
    func cgGlobalPoint(fromLocal p: CGPoint) -> CGPoint {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? frame.height
        return CGPoint(x: frame.minX + p.x, y: primaryHeight - (frame.minY + p.y))
    }
}

enum CaptureError: LocalizedError {
    case noDisplay, noWindow
    var errorDescription: String? {
        switch self {
        case .noDisplay: "Could not find the display to capture."
        case .noWindow: "Could not find the window to capture."
        }
    }
}

enum ScreenCapture {
    static func content() async throws -> SCShareableContent {
        try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
    }

    static func display(for screen: NSScreen, in content: SCShareableContent) -> SCDisplay? {
        content.displays.first { $0.displayID == screen.displayID }
    }

    /// A filter for the whole display that hides Kisa's own windows (overlays, thumbnails, HUDs).
    /// `showing` names Kisa windows that should appear anyway (e.g. the click overlay).
    static func filter(for screen: NSScreen, in content: SCShareableContent, showing windows: [NSWindow] = []) throws -> SCContentFilter {
        guard let display = display(for: screen, in: content) else { throw CaptureError.noDisplay }
        let own = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
        let ids = Set(windows.map { CGWindowID($0.windowNumber) })
        let shown = content.windows.filter { ids.contains($0.windowID) }
        return SCContentFilter(display: display, excludingApplications: own, exceptingWindows: shown)
    }

    /// Configuration capturing `localRect` (AppKit local coords) at native pixel resolution.
    static func configuration(for screen: NSScreen, localRect: CGRect?, showsCursor: Bool = false) -> SCStreamConfiguration {
        let cfg = SCStreamConfiguration()
        let scale = screen.backingScaleFactor
        let r = localRect ?? CGRect(origin: .zero, size: screen.frame.size)
        if localRect != nil { cfg.sourceRect = screen.displayRect(fromLocal: r) }
        cfg.width = max(1, Int((r.width * scale).rounded()))
        cfg.height = max(1, Int((r.height * scale).rounded()))
        cfg.showsCursor = showsCursor
        cfg.captureResolution = .best
        return cfg
    }

    static func capture(screen: NSScreen, content: SCShareableContent, localRect: CGRect? = nil) async throws -> CGImage {
        let filter = try filter(for: screen, in: content)
        let cfg = configuration(for: screen, localRect: localRect)
        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg)
    }

    /// One window on its own (even where other windows cover it), at its display's native resolution,
    /// cut to its frame: no shadow, transparent rounded corners.
    static func capture(windowID: CGWindowID) async throws -> Capture {
        let content = try await content()
        guard let window = content.windows.first(where: { $0.windowID == windowID }) else { throw CaptureError.noWindow }
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let cfg = SCStreamConfiguration()
        let scale = CGFloat(filter.pointPixelScale)
        cfg.width = max(1, Int((filter.contentRect.width * scale).rounded()))
        cfg.height = max(1, Int((filter.contentRect.height * scale).rounded()))
        cfg.ignoreShadowsSingleWindow = true
        cfg.backgroundColor = .clear
        cfg.showsCursor = false
        cfg.captureResolution = .best
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg)
        return Capture(image: image, scale: scale)
    }

    static var hasPermission: Bool { CGPreflightScreenCaptureAccess() }

    @MainActor
    static func showPermissionAlert(_ error: Error? = nil) {
        let alert = NSAlert()
        alert.messageText = "Kisa needs Screen Recording permission"
        alert.informativeText = """
        Enable Kisa in System Settings → Privacy & Security → Screen & System Audio Recording.

        macOS only applies the permission after Kisa restarts, so click “Quit & Reopen” once it is switched on.
        \(error.map { "\n(\($0.localizedDescription))" } ?? "")
        """
        alert.addButton(withTitle: "Open System Settings")
        alert.addButton(withTitle: "Quit & Reopen")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate()
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
        case .alertSecondButtonReturn:
            relaunch()
        default:
            break
        }
    }

    /// Starts a fresh copy of the app after this one has exited.
    @MainActor
    static func relaunch() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "sleep 0.7; /usr/bin/open \"$0\"", Bundle.main.bundlePath]
        try? p.run()
        NSApp.terminate(nil)
    }
}
