import Foundation

/// Inclusive pixel bounds of the uniformly coloured run that crosses a point,
/// horizontally (minX...maxX) and vertically (minY...maxY).
public struct EdgeBox: Equatable {
    public let minX: Int, maxX: Int, minY: Int, maxY: Int
    public var width: Int { maxX - minX + 1 }
    public var height: Int { maxY - minY + 1 }
}

/// PixelSnap-style measuring: from a point, walk left/right/up/down until the
/// colour changes by more than `tolerance` (sum of absolute RGB channel deltas).
public enum EdgeScanner {
    public static func box(in buf: PixelBuffer, x: Int, y: Int, tolerance: Int = 30) -> EdgeBox? {
        guard x >= 0, y >= 0, x < buf.width, y < buf.height else { return nil }
        let w = buf.width, h = buf.height
        return buf.data.withUnsafeBufferPointer { d -> EdgeBox in
            let ref = (y * w + x) * 4
            let r0 = Int(d[ref]), g0 = Int(d[ref + 1]), b0 = Int(d[ref + 2])
            @inline(__always) func similar(_ px: Int, _ py: Int) -> Bool {
                let i = (py * w + px) * 4
                return abs(Int(d[i]) - r0) + abs(Int(d[i + 1]) - g0) + abs(Int(d[i + 2]) - b0) <= tolerance
            }
            var l = x; while l > 0 && similar(l - 1, y) { l -= 1 }
            var r = x; while r < w - 1 && similar(r + 1, y) { r += 1 }
            var t = y; while t > 0 && similar(x, t - 1) { t -= 1 }
            var b = y; while b < h - 1 && similar(x, b + 1) { b += 1 }
            return EdgeBox(minX: l, maxX: r, minY: t, maxY: b)
        }
    }
}
