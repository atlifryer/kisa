/// IEEE 754 half-precision decoding. `Float16` isn't available on Intel Macs, so the universal build
/// can't use it.
public enum Half {
    public static func float(fromBits h: UInt16) -> Float {
        let sign = UInt32(h & 0x8000) << 16
        let exponent = UInt32(h >> 10 & 0x1f)
        let mantissa = UInt32(h & 0x3ff)
        switch exponent {
        case 0:
            // Zero or subnormal: mantissa × 2⁻²⁴.
            let v = Float(mantissa) * 0x1p-24
            return sign != 0 ? -v : v
        case 0x1f:
            // Infinity or NaN.
            return Float(bitPattern: sign | 0x7f80_0000 | mantissa << 13)
        default:
            // Re-bias the exponent from 15 to 127.
            return Float(bitPattern: sign | (exponent + 112) << 23 | mantissa << 13)
        }
    }
}
