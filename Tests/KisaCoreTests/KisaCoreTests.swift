import XCTest
@testable import KisaCore

final class ScrollStitcherTests: XCTestCase {
    /// Deterministic "page" content: blocky noise with a blank band, like text + whitespace.
    private func makePage(width: Int, height: Int, seed: UInt64) -> [UInt8] {
        var data = [UInt8](repeating: 255, count: width * height * 4)
        var state = seed
        func next() -> UInt8 {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return UInt8(truncatingIfNeeded: state >> 33)
        }
        for by in stride(from: 0, to: height, by: 3) {
            // Blank band in the middle of the page.
            if by > height / 2 && by < height / 2 + 60 { continue }
            for bx in stride(from: 0, to: width, by: 3) {
                let r = next(), g = next(), b = next()
                for y in by..<min(by + 3, height) {
                    for x in bx..<min(bx + 3, width) {
                        let i = (y * width + x) * 4
                        data[i] = r; data[i + 1] = g; data[i + 2] = b; data[i + 3] = 255
                    }
                }
            }
        }
        return data
    }

    private func solid(width: Int, rows: Int, r: UInt8, g: UInt8, b: UInt8) -> [UInt8] {
        var d = [UInt8](repeating: 255, count: width * rows * 4)
        for i in stride(from: 0, to: d.count, by: 4) {
            // A little stripe so the header has structure.
            let x = (i / 4) % width
            d[i] = x % 20 < 10 ? r : r / 2; d[i + 1] = g; d[i + 2] = b
        }
        return d
    }

    func testStitchesWithStickyHeaderAndFooter() {
        let w = 160, viewH = 300, header = 36, footer = 24, pageH = 2000
        let page = makePage(width: w, height: pageH, seed: 42)
        let head = solid(width: w, rows: header, r: 40, g: 120, b: 200)
        let foot = solid(width: w, rows: footer, r: 200, g: 60, b: 60)
        let contentRows = viewH - header - footer
        let rowBytes = w * 4

        func frame(at offset: Int) -> PixelBuffer {
            var d = head
            d += page[(offset * rowBytes)..<((offset + contentRows) * rowBytes)]
            d += foot
            return PixelBuffer(width: w, height: viewH, data: d)
        }

        let offsets = [0, 0, 57, 120, 120, 330, 400, 401, 590, 800, 1000, 1200, 1400, 1600, pageH - contentRows]
        let stitcher = ScrollStitcher()
        var results: [ScrollStitcher.AddResult] = []
        for o in offsets { results.append(stitcher.add(frame(at: o))) }

        XCTAssertEqual(results[0], .first)
        XCTAssertEqual(results[1], .unchanged)
        XCTAssertEqual(results[2], .appended(rows: 57))
        XCTAssertEqual(results[4], .unchanged)
        XCTAssertEqual(results[7], .appended(rows: 1))

        let expected = head + page[0..<(pageH * rowBytes)] + foot
        XCTAssertEqual(stitcher.height, header + pageH + footer)
        XCTAssertEqual(stitcher.makeBuffer()?.data, expected)
    }

    func testRejectsJumpLargerThanView() {
        let w = 100, h = 200
        let page = makePage(width: w, height: 2000, seed: 7)
        let rowBytes = w * 4
        func frame(_ o: Int) -> PixelBuffer {
            PixelBuffer(width: w, height: h, data: Array(page[(o * rowBytes)..<((o + h) * rowBytes)]))
        }
        let s = ScrollStitcher()
        XCTAssertEqual(s.add(frame(0)), .first)
        XCTAssertEqual(s.add(frame(600)), .noMatch)
        XCTAssertEqual(s.add(frame(150)), .appended(rows: 150))
        XCTAssertEqual(s.height, 350)
    }
}

final class EdgeScannerTests: XCTestCase {
    func testFindsBoxEdges() {
        let w = 50, h = 40
        var d = [UInt8](repeating: 255, count: w * h * 4)
        // Dark rectangle from x 10...29, y 5...24
        for y in 5...24 { for x in 10...29 { let i = (y * w + x) * 4; d[i] = 20; d[i + 1] = 20; d[i + 2] = 20 } }
        let buf = PixelBuffer(width: w, height: h, data: d)
        let box = EdgeScanner.box(in: buf, x: 15, y: 10)
        XCTAssertEqual(box, EdgeBox(minX: 10, maxX: 29, minY: 5, maxY: 24))
        XCTAssertEqual(box?.width, 20)
        let outside = EdgeScanner.box(in: buf, x: 40, y: 10)
        XCTAssertEqual(outside?.minX, 30)
        XCTAssertEqual(outside?.maxX, 49)
    }
}

final class StitcherPerformanceTests: XCTestCase {
    /// Retina-sized frames (≈ 700×500 pt region at 2x).
    func testRealisticFrameSize() {
        let w = 1400, h = 1000, pageH = 6000
        var page = [UInt8](repeating: 255, count: w * pageH * 4)
        var state: UInt64 = 99
        for y in stride(from: 0, to: pageH, by: 4) {
            for x in stride(from: 0, to: w, by: 8) {
                state = state &* 6364136223846793005 &+ 1442695040888963407
                let v = UInt8(truncatingIfNeeded: state >> 40)
                guard v < 90 else { continue } // sparse "text"
                for yy in y..<min(y + 4, pageH) { for xx in x..<min(x + 8, w) {
                    let i = (yy * w + xx) * 4; page[i] = v; page[i + 1] = v; page[i + 2] = v
                } }
            }
        }
        let rowBytes = w * 4
        let s = ScrollStitcher()
        let start = Date()
        var o = 0
        while o + h <= pageH {
            s.add(PixelBuffer(width: w, height: h, data: Array(page[(o * rowBytes)..<((o + h) * rowBytes)])))
            o += 237
        }
        let perFrame = Date().timeIntervalSince(start) / Double(pageH / 237)
        print("stitch per frame: \(Int(perFrame * 1000)) ms")
        XCTAssertEqual(s.height, (o - 237) + h)
    }
}

final class VersionTests: XCTestCase {
    func testComparesNumerically() {
        XCTAssertTrue(Version.isNewer("v0.1.2", than: "0.1.1"))
        XCTAssertTrue(Version.isNewer("0.10.0", than: "0.9.9"))
        XCTAssertTrue(Version.isNewer("1.0", than: "0.99.99"))
        XCTAssertTrue(Version.isNewer("0.1.1.1", than: "0.1.1"))
        XCTAssertFalse(Version.isNewer("v0.1.1", than: "0.1.1"))
        XCTAssertFalse(Version.isNewer("0.1", than: "0.1.0"))
        XCTAssertFalse(Version.isNewer("0.1.0", than: "0.1.1"))
        XCTAssertFalse(Version.isNewer("garbage", than: "0.1.1"))
        XCTAssertEqual(Version.parts("v1.2.3-beta"), [1, 2, 3])
    }

    func testSummarisesWhatsNew() {
        let body = """
        ## What's new
        - **Show clicks**: circles where you click.
        - Faster `stitching`.

        ## Updating from 0.1.0
        1. Quit Kisa.
        """
        XCTAssertEqual(Version.summary(ofNotes: body), "• Show clicks: circles where you click.\n• Faster stitching.")
        XCTAssertEqual(Version.summary(ofNotes: "Just a fix.\n\n## Install\nstuff"), "Just a fix.")
    }
}

final class HalfTests: XCTestCase {
    func testKnownValues() {
        XCTAssertEqual(Half.float(fromBits: 0x0000), 0)
        XCTAssertEqual(Half.float(fromBits: 0x3c00), 1)
        XCTAssertEqual(Half.float(fromBits: 0xc000), -2)
        XCTAssertEqual(Half.float(fromBits: 0x3555), 0.333251953125)
        XCTAssertEqual(Half.float(fromBits: 0x7bff), 65504)
        XCTAssertEqual(Half.float(fromBits: 0x0001), 0x1p-24)       // smallest subnormal
        XCTAssertEqual(Half.float(fromBits: 0x7c00), .infinity)
        XCTAssertTrue(Half.float(fromBits: 0x7e00).isNaN)
    }

    #if arch(arm64)
    func testMatchesFloat16ForEveryValue() {
        for bits in 0...UInt16.max {
            let want = Float(Float16(bitPattern: bits)), got = Half.float(fromBits: bits)
            if want.isNaN { XCTAssertTrue(got.isNaN, "\(bits)"); continue }
            XCTAssertEqual(got.bitPattern, want.bitPattern, "bits \(bits)")
        }
    }
    #endif
}
