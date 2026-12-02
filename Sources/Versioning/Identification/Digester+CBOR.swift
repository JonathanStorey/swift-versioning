/// Deterministic CBOR (RFC 8949 Section 4.2), which the typed encoding writes.
extension Digester {
    /// The CBOR major types this package writes.
    enum MajorType: UInt8 {
        case unsigned = 0
        case negative = 1
        case byteString = 2
        case textString = 3
        case array = 4
        case map = 5
        case tag = 6
        case simple = 7
    }

    /// Appends a data item's head with its argument in the shortest form (RFC 8949 Section 4.2.1).
    mutating func appendHead(_ type: MajorType, _ argument: UInt64) {
        let major = type.rawValue << 5
        switch argument {
        case 0..<24:
            append([major | UInt8(argument)])
        case 24...0xFF:
            append([major | 24, UInt8(argument)])
        case 0x100...0xFFFF:
            append([major | 25])
            appendBigEndian(UInt16(argument))
        case 0x1_0000...0xFFFF_FFFF:
            append([major | 26])
            appendBigEndian(UInt32(argument))
        default:
            append([major | 27])
            appendBigEndian(argument)
        }
    }

    /// Appends an integer as CBOR major type 0 or 1.
    mutating func appendInteger<T: BinaryInteger>(_ value: T) {
        if value < 0 {
            appendHead(.negative, UInt64(~value))
        } else {
            appendHead(.unsigned, UInt64(value))
        }
    }

    /// Appends a float in the shortest of half, single and double precision that keeps its
    /// exact value, with every NaN as the canonical half-precision NaN.
    mutating func appendFloat(_ value: Double) {
        if value.isNaN {
            append([0xF9, 0x7E, 0x00])
        } else if Double(Float(value)).bitPattern == value.bitPattern {
            appendFloat(Float(value))
        } else {
            append([MajorType.simple.rawValue << 5 | 27])
            appendBigEndian(value.bitPattern)
        }
    }

    /// Appends a float in the shortest of half and single precision that keeps its exact value.
    mutating func appendFloat(_ value: Float) {
        if value.isNaN {
            append([0xF9, 0x7E, 0x00])
        } else if let half = Self.halfBits(value) {
            append([MajorType.simple.rawValue << 5 | 25])
            appendBigEndian(half)
        } else {
            append([MajorType.simple.rawValue << 5 | 26])
            appendBigEndian(value.bitPattern)
        }
    }

    /// Appends a fixed-width integer as its big-endian bytes.
    mutating func appendBigEndian(_ value: some FixedWidthInteger) {
        withUnsafeBytes(of: value.bigEndian) { append($0) }
    }

    /// The IEEE 754 half-precision bits for `value`, or nil if it would lose precision.
    ///
    /// Written out by hand because `Float16` is unavailable on Intel Macs.
    static func halfBits(_ value: Float) -> UInt16? {
        let bits = value.bitPattern
        let sign = UInt16(truncatingIfNeeded: bits >> 16) & 0x8000
        let exponent = Int(bits >> 23 & 0xFF)
        let mantissa = bits & 0x7F_FFFF

        if exponent == 0xFF { return mantissa == 0 ? sign | 0x7C00 : nil }
        if exponent == 0 { return mantissa == 0 ? sign : nil }

        let power = exponent - 127
        if power > 15 { return nil }
        if power >= -14 {
            guard mantissa & 0x1FFF == 0 else { return nil }
            return sign | UInt16(power + 15) << 10 | UInt16(mantissa >> 13)
        }

        // Half-precision subnormals are multiples of 2^-24.
        let shift = -(power + 1)
        guard shift < 24 else { return nil }
        let significand = mantissa | 0x80_0000
        guard significand & ((1 << shift) - 1) == 0 else { return nil }
        return sign | UInt16(significand >> shift)
    }
}
