import Foundation

/// Kisa used to be called Shutter (bundle id local.shutter.app). On first launch, carry over its
/// settings, shortcuts and capture history so nothing is lost by the rename.
enum LegacyMigration {
    static func run() {
        let d = UserDefaults.standard
        guard !d.bool(forKey: "migratedFromShutter") else { return }
        defer { d.set(true, forKey: "migratedFromShutter") }

        if let old = d.persistentDomain(forName: "local.shutter.app") {
            for (key, value) in old where d.object(forKey: key) == nil && !key.hasPrefix("NSWindow Frame") {
                d.set(value, forKey: key)
            }
        }

        let fm = FileManager.default
        guard let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return }
        let oldDir = support.appendingPathComponent("Shutter", isDirectory: true)
        let newDir = support.appendingPathComponent("Kisa", isDirectory: true)
        if fm.fileExists(atPath: oldDir.path) && !fm.fileExists(atPath: newDir.path) {
            try? fm.moveItem(at: oldDir, to: newDir)
        }
    }
}
