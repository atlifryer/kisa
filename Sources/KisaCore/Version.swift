import Foundation

/// Dotted version numbers such as "0.1.1" or "v1.2", compared part by part ("0.10" > "0.9").
public enum Version {
    public static func parts(_ s: String) -> [Int] {
        var t = s.trimmingCharacters(in: .whitespaces)
        if t.first == "v" || t.first == "V" { t.removeFirst() }
        // Ignore suffixes like "-beta" or "+3".
        let core = t.prefix { $0.isNumber || $0 == "." }
        return core.split(separator: ".").map { Int($0) ?? 0 }
    }

    public static func isNewer(_ candidate: String, than current: String) -> Bool {
        let a = parts(candidate), b = parts(current)
        guard !a.isEmpty else { return false }
        for i in 0..<max(a.count, b.count) {
            let x = i < a.count ? a[i] : 0, y = i < b.count ? b[i] : 0
            if x != y { return x > y }
        }
        return false
    }

    /// The "What's new" part of a release's Markdown notes, as short plain text for an alert.
    public static func summary(ofNotes body: String, limit: Int = 600) -> String {
        var lines: [String] = []
        var inWhatsNew = false
        let all = body.components(separatedBy: .newlines)
        let hasSection = all.contains { $0.lowercased().hasPrefix("## what") }
        for raw in all {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("#") {
                if hasSection {
                    inWhatsNew = line.lowercased().hasPrefix("## what")
                    continue
                }
                if !lines.isEmpty { break }
                continue
            }
            if hasSection && !inWhatsNew { continue }
            var l = line.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "")
            if l.hasPrefix("- ") || l.hasPrefix("* ") { l = "• " + l.dropFirst(2) }
            if l.isEmpty && (lines.last?.isEmpty ?? true) { continue }
            lines.append(l)
        }
        var text = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        if text.count > limit { text = String(text.prefix(limit)).trimmingCharacters(in: .whitespaces) + "…" }
        return text
    }
}
