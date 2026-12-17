import AppKit
import Carbon.HIToolbox

/// Global keyboard shortcuts via Carbon's RegisterEventHotKey (needs no extra permission).
final class HotKeyCenter {
    static let shared = HotKeyCenter()

    private var handlers: [UInt32: () -> Void] = [:]
    private var refs: [EventHotKeyRef] = []
    private var nextID: UInt32 = 1
    private var installed = false

    @discardableResult
    func register(_ combo: KeyCombo, _ handler: @escaping () -> Void) -> OSStatus {
        installIfNeeded()
        let id = nextID
        nextID += 1
        var ref: EventHotKeyRef?
        let hkID = EventHotKeyID(signature: OSType(0x4B49_5341) /* 'KISA' */, id: id)
        let status = RegisterEventHotKey(UInt32(combo.keyCode), UInt32(combo.modifiers), hkID, GetApplicationEventTarget(), 0, &ref)
        if status == noErr, let ref {
            refs.append(ref)
            handlers[id] = handler
        }
        return status
    }

    func unregisterAll() {
        refs.forEach { UnregisterEventHotKey($0) }
        refs.removeAll()
        handlers.removeAll()
    }

    fileprivate func fire(_ id: UInt32) {
        guard let h = handlers[id] else { return }
        DispatchQueue.main.async { h() }
    }

    private func installIfNeeded() {
        guard !installed else { return }
        installed = true
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ -> OSStatus in
            var hkID = EventHotKeyID()
            let err = GetEventParameter(
                event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                nil, MemoryLayout<EventHotKeyID>.size, nil, &hkID
            )
            if err == noErr { HotKeyCenter.shared.fire(hkID.id) }
            return noErr
        }, 1, &spec, nil, nil)
    }
}

/// A key plus Carbon modifier mask (cmdKey, shiftKey, optionKey, controlKey).
struct KeyCombo: Codable, Hashable {
    var keyCode: Int
    var modifiers: Int

    init(keyCode: Int, modifiers: Int) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    init(event: NSEvent) {
        keyCode = Int(event.keyCode)
        let f = event.modifierFlags
        var m = 0
        if f.contains(.command) { m |= cmdKey }
        if f.contains(.shift) { m |= shiftKey }
        if f.contains(.option) { m |= optionKey }
        if f.contains(.control) { m |= controlKey }
        modifiers = m
    }

    var hasCommandOrControl: Bool { modifiers & (cmdKey | controlKey) != 0 }
    var isFunctionKey: Bool { KeyNames.functionKeys.keys.contains(keyCode) }

    /// macOS 15+ silently drops global shortcuts that only use ⌥ / ⇧ (they register fine but never fire),
    /// so require ⌘ or ⌃. Bare function keys work too.
    var isUsable: Bool { hasCommandOrControl || isFunctionKey }

    var modifierSymbols: String {
        var s = ""
        if modifiers & controlKey != 0 { s += "⌃" }
        if modifiers & optionKey != 0 { s += "⌥" }
        if modifiers & shiftKey != 0 { s += "⇧" }
        if modifiers & cmdKey != 0 { s += "⌘" }
        return s
    }

    var display: String { modifierSymbols + KeyNames.name(for: keyCode) }

    var cocoaModifiers: NSEvent.ModifierFlags {
        var f: NSEvent.ModifierFlags = []
        if modifiers & cmdKey != 0 { f.insert(.command) }
        if modifiers & shiftKey != 0 { f.insert(.shift) }
        if modifiers & optionKey != 0 { f.insert(.option) }
        if modifiers & controlKey != 0 { f.insert(.control) }
        return f
    }

    /// For showing the shortcut next to a menu item (only keys that produce a character).
    var menuKeyEquivalent: String? {
        guard KeyNames.functionKeys[keyCode] == nil, KeyNames.special[keyCode] == nil else { return nil }
        let n = KeyNames.name(for: keyCode)
        return n.count == 1 ? n.lowercased() : nil
    }

    /// Shortcuts macOS itself uses for screenshots; they win over ours unless turned off.
    var clashesWithSystemScreenshot: Bool {
        [kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5].contains(keyCode)
            && (modifiers == cmdKey | shiftKey || modifiers == cmdKey | shiftKey | controlKey)
    }
}

enum KeyNames {
    static let functionKeys: [Int: String] = [
        kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6",
        kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12",
        kVK_F13: "F13", kVK_F14: "F14", kVK_F15: "F15", kVK_F16: "F16", kVK_F17: "F17",
        kVK_F18: "F18", kVK_F19: "F19", kVK_F20: "F20",
    ]

    static let special: [Int: String] = [
        kVK_Return: "↩", kVK_Tab: "⇥", kVK_Space: "Space", kVK_Delete: "⌫", kVK_Escape: "⎋",
        kVK_ForwardDelete: "⌦", kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_DownArrow: "↓",
        kVK_UpArrow: "↑", kVK_Home: "↖", kVK_End: "↘", kVK_PageUp: "⇞", kVK_PageDown: "⇟",
        kVK_ANSI_KeypadEnter: "⌤",
    ]

    /// The key's label in the current keyboard layout (so it shows the right letter on non-US layouts).
    static func name(for keyCode: Int) -> String {
        if let f = functionKeys[keyCode] { return f }
        if let s = special[keyCode] { return s }
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let ptr = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return "#\(keyCode)" }
        let data = Unmanaged<CFData>.fromOpaque(ptr).takeUnretainedValue() as Data
        var dead: UInt32 = 0
        var chars = [UniChar](repeating: 0, count: 4)
        var length = 0
        let status = data.withUnsafeBytes { raw -> OSStatus in
            guard let layout = raw.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return -1 }
            return UCKeyTranslate(layout, UInt16(keyCode), UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
                                  OptionBits(kUCKeyTranslateNoDeadKeysBit), &dead, chars.count, &length, &chars)
        }
        guard status == noErr, length > 0 else { return "#\(keyCode)" }
        return String(utf16CodeUnits: chars, count: length).uppercased()
    }
}
