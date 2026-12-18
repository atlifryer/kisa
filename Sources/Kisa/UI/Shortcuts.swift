import AppKit
import Carbon.HIToolbox

enum HotKeyAction: String, CaseIterable, Identifiable {
    case captureArea, repeatArea, captureWindow, captureFullscreen, scrollingCapture, record, measure, editLast, history
    var id: String { rawValue }

    var title: String {
        switch self {
        case .captureArea: "Capture Area"
        case .repeatArea: "Repeat Last Area"
        case .captureWindow: "Capture Window"
        case .captureFullscreen: "Capture Fullscreen"
        case .scrollingCapture: "Scrolling Capture"
        case .record: "Record Screen"
        case .measure: "Measure"
        case .editLast: "Edit Last Capture"
        case .history: "Capture History"
        }
    }

    var symbol: String {
        switch self {
        case .captureArea: "rectangle.dashed"
        case .repeatArea: "arrow.counterclockwise"
        case .captureWindow: "macwindow"
        case .captureFullscreen: "display"
        case .scrollingCapture: "arrow.down.doc"
        case .record: "record.circle"
        case .measure: "ruler"
        case .editLast: "pencil.and.outline"
        case .history: "clock.arrow.circlepath"
        }
    }

    var defaultCombo: KeyCombo {
        let m = controlKey | shiftKey
        switch self {
        case .captureArea: return KeyCombo(keyCode: kVK_ANSI_4, modifiers: m)
        case .repeatArea: return KeyCombo(keyCode: kVK_ANSI_1, modifiers: m)
        case .captureWindow: return KeyCombo(keyCode: kVK_ANSI_2, modifiers: m)
        case .captureFullscreen: return KeyCombo(keyCode: kVK_ANSI_3, modifiers: m)
        case .scrollingCapture: return KeyCombo(keyCode: kVK_ANSI_5, modifiers: m)
        case .record: return KeyCombo(keyCode: kVK_ANSI_6, modifiers: m)
        case .measure: return KeyCombo(keyCode: kVK_ANSI_7, modifiers: m)
        case .editLast: return KeyCombo(keyCode: kVK_ANSI_E, modifiers: m)
        case .history: return KeyCombo(keyCode: kVK_ANSI_H, modifiers: m)
        }
    }
}

/// User-configurable global shortcuts: persistence, validation, registration and recording.
@MainActor
final class ShortcutStore: ObservableObject {
    static let shared = ShortcutStore()

    /// nil value = shortcut deliberately cleared.
    @Published private(set) var combos: [HotKeyAction: KeyCombo?] = [:]
    /// Per-action problems: registration failures or a rejected recording.
    @Published private(set) var messages: [HotKeyAction: String] = [:]
    @Published private(set) var recording: HotKeyAction?

    var handlers: [HotKeyAction: () -> Void] = [:]
    private var monitor: Any?
    private let defaultsKey = "shortcuts"

    private init() { load() }

    func combo(_ a: HotKeyAction) -> KeyCombo? {
        if let stored = combos[a] { return stored }
        return a.defaultCombo
    }

    // MARK: Registration

    func apply() {
        let hk = HotKeyCenter.shared
        hk.unregisterAll()
        var msgs: [HotKeyAction: String] = [:]
        for a in HotKeyAction.allCases {
            guard let c = combo(a), let h = handlers[a] else { continue }
            let status = hk.register(c, h)
            if status == OSStatus(eventHotKeyExistsErr) {
                msgs[a] = "\(c.display) is already used by another app."
            } else if status != noErr {
                msgs[a] = "Couldn't register \(c.display) (error \(status))."
            } else if c.clashesWithSystemScreenshot {
                msgs[a] = "macOS uses \(c.display) for screenshots. Turn it off in System Settings → Keyboard → Keyboard Shortcuts → Screenshots."
            }
        }
        messages = msgs
    }

    // MARK: Editing

    func set(_ a: HotKeyAction, _ c: KeyCombo?) {
        combos[a] = .some(c)
        save()
        apply()
    }

    func resetAll() {
        combos = [:]
        save()
        apply()
    }

    var isCustomized: Bool { HotKeyAction.allCases.contains { combo($0) != $0.defaultCombo } }

    // MARK: Recording

    func beginRecording(_ a: HotKeyAction) {
        endRecording()
        recording = a
        messages[a] = nil
        // Release our own hotkeys so pressing the current combo is recorded instead of triggering it.
        HotKeyCenter.shared.unregisterAll()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, let a = self.recording else { return event }
            self.handle(event, for: a)
            return nil
        }
    }

    func endRecording() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        guard recording != nil else { return }
        recording = nil
        apply()
    }

    private func handle(_ event: NSEvent, for a: HotKeyAction) {
        let c = KeyCombo(event: event)
        if c.modifiers == 0 && c.keyCode == kVK_Escape {
            endRecording()
            return
        }
        if c.modifiers == 0 && (c.keyCode == kVK_Delete || c.keyCode == kVK_ForwardDelete) {
            combos[a] = .some(nil)
            save()
            endRecording()
            return
        }
        guard c.isUsable else {
            messages[a] = "Include ⌘ or ⌃. macOS ignores global shortcuts that only use ⌥ or ⇧."
            return
        }
        if let other = HotKeyAction.allCases.first(where: { $0 != a && combo($0) == c }) {
            messages[a] = "\(c.display) is already used for \(other.title)."
            return
        }
        combos[a] = .some(c)
        save()
        endRecording()
    }

    // MARK: Persistence

    private func load() {
        guard let data = UserDefaults.standard.data(forKey: defaultsKey),
              let raw = try? JSONDecoder().decode([String: KeyCombo?].self, from: data) else { return }
        var out: [HotKeyAction: KeyCombo?] = [:]
        for (k, v) in raw { if let a = HotKeyAction(rawValue: k) { out[a] = .some(v) } }
        combos = out
    }

    private func save() {
        var raw: [String: KeyCombo?] = [:]
        for (a, v) in combos { raw[a.rawValue] = .some(v) }
        if let data = try? JSONEncoder().encode(raw) { UserDefaults.standard.set(data, forKey: defaultsKey) }
    }
}
