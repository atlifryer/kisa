import CoreGraphics
import Foundation

/// A tightly packed RGBA8 (premultiplied) bitmap. Row 0 is the top of the image.
public struct PixelBuffer {
    public let width: Int
    public let height: Int
    public var data: [UInt8]
    public let colorSpace: CGColorSpace

    public static let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!

    public init(width: Int, height: Int, data: [UInt8], colorSpace: CGColorSpace = PixelBuffer.sRGB) {
        precondition(data.count == width * height * 4)
        self.width = width
        self.height = height
        self.data = data
        self.colorSpace = colorSpace
    }

    public init?(image: CGImage) {
        let w = image.width, h = image.height
        guard w > 0, h > 0 else { return nil }
        let cs: CGColorSpace
        if let ics = image.colorSpace, ics.model == .rgb { cs = ics } else { cs = PixelBuffer.sRGB }
        var buf = [UInt8](repeating: 0, count: w * h * 4)
        let ok = buf.withUnsafeMutableBytes { ptr -> Bool in
            guard let ctx = CGContext(
                data: ptr.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            ctx.interpolationQuality = .none
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard ok else { return nil }
        self.width = w
        self.height = h
        self.data = buf
        self.colorSpace = cs
    }

    @inline(__always)
    public func rgb(x: Int, y: Int) -> (r: UInt8, g: UInt8, b: UInt8) {
        let i = (y * width + x) * 4
        return (data[i], data[i + 1], data[i + 2])
    }

    public func makeImage() -> CGImage? {
        guard let provider = CGDataProvider(data: Data(data) as CFData) else { return nil }
        return CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
            space: colorSpace, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
        )
    }
}
