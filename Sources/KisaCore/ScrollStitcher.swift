import CoreGraphics
import Foundation

/// Stitches successive captures of the same screen region, taken while the
/// content underneath scrolls, into one tall image.
///
/// For every new frame it:
///  1. detects rows that did not move (sticky headers / footers),
///  2. finds the vertical shift of the scrolling middle part using a cheap
///     coarse row signature, then verifies the best candidates on sampled pixels,
///  3. appends only the newly revealed rows (keeping the footer at the bottom).
public final class ScrollStitcher {
    public enum AddResult: Equatable {
        case first
        case appended(rows: Int)
        case unchanged
        case noMatch
        case sizeMismatch
        case full
    }

    public let maxHeight: Int
    public private(set) var width = 0
    public private(set) var height = 0
    public private(set) var frameHeight = 0

    private var output: [UInt8] = []
    private var last: Features?
    private var colorSpace: CGColorSpace = PixelBuffer.sRGB

    /// Average gray difference per sampled pixel under which two rows count as equal.
    var sameRowThreshold = 2
    /// Average gray difference per sampled pixel under which an overlap is accepted.
    var acceptThreshold = 4.0

    public init(maxHeight: Int = 40_000) {
        self.maxHeight = maxHeight
    }

    // MARK: Features

    struct Features {
        static let segments = 8
        let rows: Int
        let samples: Int
        let gray: [UInt8]      // rows * samples
        let coarse: [Float]    // rows * segments (mean gray per horizontal segment)
    }

    static func features(_ f: PixelBuffer) -> Features {
        let s = min(f.width, 256)
        let segs = Features.segments
        var cols = [Int](repeating: 0, count: s)
        for i in 0..<s { cols[i] = min(f.width - 1, ((2 * i + 1) * f.width) / (2 * s)) }
        var segCount = [Float](repeating: 0, count: segs)
        for i in 0..<s { segCount[i * segs / s] += 1 }

        var gray = [UInt8](repeating: 0, count: s * f.height)
        var coarse = [Float](repeating: 0, count: segs * f.height)
        f.data.withUnsafeBufferPointer { d in
            var sums = [Float](repeating: 0, count: segs)
            for r in 0..<f.height {
                let rowBase = r * f.width * 4
                for q in 0..<segs { sums[q] = 0 }
                for i in 0..<s {
                    let p = rowBase + cols[i] * 4
                    let g = (Int(d[p]) * 77 + Int(d[p + 1]) * 150 + Int(d[p + 2]) * 29) >> 8
                    gray[r * s + i] = UInt8(truncatingIfNeeded: g)
                    sums[i * segs / s] += Float(g)
                }
                for q in 0..<segs { coarse[r * segs + q] = sums[q] / max(segCount[q], 1) }
            }
        }
        return Features(rows: f.height, samples: s, gray: gray, coarse: coarse)
    }

    // MARK: Offset search

    enum Offset: Equatable {
        case unchanged
        case none
        case shift(dy: Int, top: Int, bottom: Int)
    }

    static func rowDiff(_ a: UnsafeBufferPointer<UInt8>, _ ra: Int, _ b: UnsafeBufferPointer<UInt8>, _ rb: Int, _ s: Int) -> Int {
        var sum = 0
        let oa = ra * s, ob = rb * s
        for i in 0..<s { sum += abs(Int(a[oa + i]) - Int(b[ob + i])) }
        return sum
    }

    func findOffset(prev: Features, cur: Features) -> Offset {
        let h = prev.rows, s = prev.samples
        let segs = Features.segments
        let same = s * sameRowThreshold

        return prev.gray.withUnsafeBufferPointer { a in
            cur.gray.withUnsafeBufferPointer { b in
                // Nothing moved at all?
                var sameRows = 0
                for r in 0..<h where Self.rowDiff(a, r, b, r, s) <= same { sameRows += 1 }
                if sameRows >= h - max(1, h / 200) { return .unchanged }

                // Sticky header / footer: rows identical at the same position.
                var top = 0
                while top < h / 3 && Self.rowDiff(a, top, b, top, s) <= same { top += 1 }
                var bottom = 0
                while bottom < h / 3 && Self.rowDiff(a, h - 1 - bottom, b, h - 1 - bottom, s) <= same { bottom += 1 }

                let lo = top, hi = h - bottom, n = hi - lo
                guard n >= 16 else { return .none }
                let minOverlap = max(8, n / 10)
                let maxDy = n - minOverlap
                guard maxDy >= 1 else { return .none }

                // Coarse pass on per-row segment means.
                var scores = [(dy: Int, score: Float)]()
                scores.reserveCapacity(maxDy)
                prev.coarse.withUnsafeBufferPointer { pc in
                    cur.coarse.withUnsafeBufferPointer { cc in
                        for dy in 1...maxDy {
                            var sum: Float = 0
                            for r in lo..<(hi - dy) {
                                let pa = (r + dy) * segs, pb = r * segs
                                for q in 0..<segs { sum += abs(pc[pa + q] - cc[pb + q]) }
                            }
                            scores.append((dy, sum / Float(hi - dy - lo)))
                        }
                    }
                }
                scores.sort { $0.score < $1.score }

                // Fine pass on sampled gray values for the best candidates.
                func fineScore(_ dy: Int) -> Double {
                    var sum = 0
                    for r in lo..<(hi - dy) { sum += Self.rowDiff(a, r + dy, b, r, s) }
                    return Double(sum) / Double((hi - dy - lo) * s)
                }
                var best: (dy: Int, score: Double)?
                for c in scores.prefix(16) {
                    let sc = fineScore(c.dy)
                    if best == nil || sc < best!.score || (sc == best!.score && c.dy < best!.dy) {
                        best = (c.dy, sc)
                    }
                }
                guard let best, best.score < acceptThreshold else { return .none }

                // If "not moving" explains the frame at least as well, treat it as unchanged
                // (protects against blank areas matching any offset).
                var zero = 0
                for r in lo..<hi { zero += Self.rowDiff(a, r, b, r, s) }
                let zeroScore = Double(zero) / Double(n * s)
                if zeroScore <= best.score { return .unchanged }

                return .shift(dy: best.dy, top: top, bottom: bottom)
            }
        }
    }

    // MARK: Public API

    @discardableResult
    public func add(_ frame: PixelBuffer) -> AddResult {
        let f = Self.features(frame)
        guard let prev = last else {
            width = frame.width
            frameHeight = frame.height
            height = frame.height
            output = frame.data
            colorSpace = frame.colorSpace
            last = f
            return .first
        }
        guard frame.width == width, frame.height == frameHeight else { return .sizeMismatch }
        guard height < maxHeight else { return .full }

        switch findOffset(prev: prev, cur: f) {
        case .unchanged:
            return .unchanged
        case .none:
            return .noMatch
        case let .shift(dy, _, bottom):
            let rowBytes = width * 4
            let hi = frameHeight - bottom
            // Output always ends with the previous frame's footer; replace it with
            // the newly revealed rows followed by the (identical) footer.
            output.removeLast(bottom * rowBytes)
            output.append(contentsOf: frame.data[((hi - dy) * rowBytes)..<(frameHeight * rowBytes)])
            height = output.count / rowBytes
            last = f
            return height >= maxHeight ? .full : .appended(rows: dy)
        }
    }

    public func makeImage() -> CGImage? {
        guard height > 0 else { return nil }
        return PixelBuffer(width: width, height: height, data: output, colorSpace: colorSpace).makeImage()
    }

    public func makeBuffer() -> PixelBuffer? {
        guard height > 0 else { return nil }
        return PixelBuffer(width: width, height: height, data: output, colorSpace: colorSpace)
    }
}
