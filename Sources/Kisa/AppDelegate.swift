import AppKit
import ScreenCaptureKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    static weak var shared: AppDelegate?

    private var statusItem: NSStatusItem!
    private let menu = NSMenu()
    private var recordTimer: Timer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        AppDelegate.shared = self
        LegacyMigration.run() // before anything reads settings or history
        setupStatusItem()
        registerHotKeys()
        _ = HistoryStore.shared // loads the index and prunes entries older than 30 days
        ScreenRecorder.shared.onStateChange = { [weak self] in self?.updateStatusItem() }
        UpdateChecker.shared.start()
        if !ScreenCapture.hasPermission {
            // Triggers the system prompt (or lists the app in System Settings).
            CGRequestScreenCaptureAccess()
        }
    }

    // MARK: Menu bar

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.image = NSImage(systemSymbolName: "camera.viewfinder", accessibilityDescription: "Kisa")
        menu.delegate = self
        statusItem.menu = menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let shortcuts = ShortcutStore.shared
        @discardableResult func item(_ title: String, _ action: Selector, shortcut: HotKeyAction? = nil,
                                     symbol: String? = nil) -> NSMenuItem {
            let i = NSMenuItem(title: title, action: action, keyEquivalent: "")
            if let shortcut, let combo = shortcuts.combo(shortcut), let key = combo.menuKeyEquivalent {
                i.keyEquivalent = key
                i.keyEquivalentModifierMask = combo.cocoaModifiers
            }
            i.target = self
            if let symbol { i.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
            menu.addItem(i)
            return i
        }
        if let update = UpdateChecker.shared.available {
            item("Update Available: Kisa \(update.version)…", #selector(showUpdate), symbol: "arrow.down.circle.fill")
            menu.addItem(.separator())
        }
        item("Capture Area", #selector(captureArea), shortcut: .captureArea, symbol: "rectangle.dashed")
        item("Capture Fullscreen", #selector(captureFullscreen), shortcut: .captureFullscreen, symbol: "display")
        item("Scrolling Capture", #selector(scrollingCapture), shortcut: .scrollingCapture, symbol: "arrow.down.doc")
        item(ScreenRecorder.shared.isRecording ? "Stop Recording" : "Record Screen", #selector(toggleRecording),
             shortcut: .record, symbol: "record.circle")
        item("Measure", #selector(measure), shortcut: .measure, symbol: "ruler")
        menu.addItem(.separator())
        item("Capture History…", #selector(showHistory), shortcut: .history, symbol: "clock.arrow.circlepath")
        item("Open Image in Editor…", #selector(openInEditor), symbol: "pencil.and.outline")
        menu.addItem(.separator())
        let settings = item("Settings…", #selector(showSettings), symbol: "gearshape")
        settings.keyEquivalent = ","
        settings.keyEquivalentModifierMask = .command
        item("Check for Updates…", #selector(checkForUpdates))
        let quit = item("Quit Kisa", #selector(quit))
        quit.keyEquivalent = "q"
        quit.keyEquivalentModifierMask = .command
    }

    private func updateStatusItem() {
        guard let button = statusItem.button else { return }
        recordTimer?.invalidate()
        if ScreenRecorder.shared.isRecording {
            statusItem.menu = nil
            button.target = self
            button.action = #selector(toggleRecording)
            button.image = NSImage(systemSymbolName: "stop.circle.fill", accessibilityDescription: "Stop recording")
            button.contentTintColor = .systemRed
            button.imagePosition = .imageLeading
            let tick = { [weak self] in
                guard let start = ScreenRecorder.shared.startDate else { return }
                let s = Int(Date().timeIntervalSince(start))
                self?.statusItem.button?.title = String(format: " %d:%02d", s / 60, s % 60)
            }
            tick()
            recordTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { _ in Task { @MainActor in tick() } }
        } else {
            button.title = ""
            button.contentTintColor = nil
            button.image = NSImage(systemSymbolName: "camera.viewfinder", accessibilityDescription: "Kisa")
            button.action = nil
            statusItem.menu = menu
        }
    }

    private func registerHotKeys() {
        let store = ShortcutStore.shared
        store.handlers = [
            .captureArea: { [weak self] in self?.captureArea() },
            .captureFullscreen: { [weak self] in self?.captureFullscreen() },
            .scrollingCapture: { [weak self] in self?.scrollingCapture() },
            .record: { [weak self] in self?.toggleRecording() },
            .measure: { [weak self] in self?.measure() },
            .history: { [weak self] in self?.showHistory() },
        ]
        store.apply()
    }

    // MARK: Capture flows

    private var busy: Bool { OverlayController.isActive || ScrollingCaptureController.isActive }

    /// Grabs every screen up front so selection happens on a frozen image (and so measuring has pixels).
    private func freezeScreens() async -> [FrozenScreen]? {
        do {
            let content = try await ScreenCapture.content()
            var out: [FrozenScreen] = []
            for screen in NSScreen.screens {
                let img = try await ScreenCapture.capture(screen: screen, content: content)
                out.append(FrozenScreen(screen: screen, image: img))
            }
            return out
        } catch {
            ScreenCapture.showPermissionAlert(error)
            return nil
        }
    }

    private func select(_ mode: OverlayMode, _ completion: @escaping (SelectionResult) -> Void) {
        guard !busy else { return }
        Task {
            guard let frozen = await freezeScreens() else { return }
            OverlayController.run(mode: mode, frozen: frozen) { result in
                if let result { completion(result) }
            }
        }
    }

    @objc func captureArea() {
        select(.screenshot) { [weak self] r in
            guard let img = r.croppedImage else { return }
            self?.deliver(Capture(image: img, scale: r.scale))
        }
    }

    @objc func measure() {
        // Measure mode; pressing M switches to capture, so a selection still produces a screenshot.
        select(.measure) { [weak self] r in
            guard let img = r.croppedImage else { return }
            self?.deliver(Capture(image: img, scale: r.scale))
        }
    }

    @objc func captureFullscreen() {
        guard !busy else { return }
        Task {
            let mouse = NSEvent.mouseLocation
            let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main ?? NSScreen.screens[0]
            do {
                let content = try await ScreenCapture.content()
                let img = try await ScreenCapture.capture(screen: screen, content: content)
                deliver(Capture(image: img, scale: CGFloat(img.width) / screen.frame.width))
            } catch {
                ScreenCapture.showPermissionAlert(error)
            }
        }
    }

    @objc func scrollingCapture() {
        if ScrollingCaptureController.isActive {
            ScrollingCaptureController.finishCurrent()
            return
        }
        select(.scrolling) { r in
            ScrollingCaptureController.start(screen: r.screen, localRect: r.rect)
        }
    }

    @objc func toggleRecording() {
        if ScreenRecorder.shared.isRecording {
            Task { await ScreenRecorder.shared.stop() }
            return
        }
        select(.record) { r in
            Task {
                do {
                    try await ScreenRecorder.shared.start(screen: r.screen, localRect: r.rect)
                } catch {
                    let alert = NSAlert(error: error)
                    alert.messageText = "Could not start recording"
                    alert.runModal()
                }
            }
        }
    }

    func deliver(_ capture: Capture) {
        // The cat shows up after the capture is taken; the shutter sound plays with its flash.
        if !CatPhotographer.play(onFlash: Output.playShutter) { Output.playShutter() }
        if Prefs.copyToClipboard { Output.copy(capture) }
        if Prefs.saveAfterCapture { Output.save(capture) }
        QuickAccessManager.shared.show(.image(capture))
        HistoryStore.shared.add(capture)
    }

    // MARK: Settings actions

    @objc private func openInEditor() { EditorWindowController.openFile() }
    @objc func showHistory() { HistoryWindowController.show() }
    @objc func showSettings() { SettingsWindowController.show() }
    @objc private func checkForUpdates() { Task { await UpdateChecker.shared.check(userInitiated: true) } }
    @objc private func showUpdate() {
        if let update = UpdateChecker.shared.available { UpdateChecker.shared.present(update) }
    }

    @objc private func quit() { NSApp.terminate(nil) }
}
