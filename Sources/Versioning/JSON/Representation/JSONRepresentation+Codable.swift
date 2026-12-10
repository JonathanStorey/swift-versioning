import Foundation

/// Encodes and decodes through any `Encoder` and `Decoder`, so a `Codable`
/// type can hold a free-form `JSONRepresentation` property.
///
/// Foundation's coders do not carry everything this type keeps:
/// - `JSONDecoder` hands back typed values, so number text is normalized.
///   `1e2` decodes as `100`. A number `Double` would round keeps every digit
///   as `Decimal` text, where the decoder reads `Decimal` exactly.
/// - `JSONDecoder` does not promise key order, so decoded objects may be
///   reordered.
/// - A number is encoded as `Int64`, then `UInt64`, then `Double`, or as
///   `Decimal` when `Double` would round it. `JSONEncoder` then writes the
///   same text it writes for the original value, so with `.sortedKeys`,
///   `encode(JSONRepresentation(value))` equals `encode(value)`.
extension JSONRepresentation: Codable {
    public init(from decoder: any Decoder) throws {
        if let container = try? decoder.container(keyedBy: Path.Segment.self) {
            self = .object(try container.allKeys.map { key in
                (key: key.stringValue, value: try container.decode(JSONRepresentation.self, forKey: key))
            })
        } else if var container = try? decoder.unkeyedContainer() {
            var elements: [JSONRepresentation] = []
            while !container.isAtEnd {
                elements.append(try container.decode(JSONRepresentation.self))
            }
            self = .array(elements)
        } else {
            let container = try decoder.singleValueContainer()
            if container.decodeNil() {
                self = .null
            } else if let value = try? container.decode(Bool.self) {
                self = .bool(value)
            } else if let value = try? container.decode(Int64.self), Self.isWhole(value, in: container) {
                self = .number(String(value))
            } else if let value = try? container.decode(UInt64.self), Self.isWhole(value, in: container) {
                self = .number(String(value))
            } else if let value = try? container.decode(Double.self) {
                self = Self.exactNumber(rounding: value, in: container) ?? value.jsonRepresentation
            } else {
                self = .string(try container.decode(String.self))
            }
        }
    }

    public func encode(to encoder: any Encoder) throws {
        switch self {
        case .null:
            var container = encoder.singleValueContainer()
            try container.encodeNil()
        case .bool(let value):
            var container = encoder.singleValueContainer()
            try container.encode(value)
        case .string(let value):
            var container = encoder.singleValueContainer()
            try container.encode(value)
        case .number:
            var container = encoder.singleValueContainer()
            if let value = int64Value {
                try container.encode(value)
            } else if let value = uint64Value {
                try container.encode(value)
            } else if let value = doubleValue, let decimal = exactDecimal(unlessEqualTo: value) {
                try container.encode(decimal)
            } else if let value = doubleValue {
                try container.encode(value)
            } else {
                throw EncodingError.invalidValue(self, .init(codingPath: encoder.codingPath, debugDescription: "Number text is not a valid JSON number."))
            }
        case .array(let elements):
            var container = encoder.unkeyedContainer()
            for element in elements {
                try container.encode(element)
            }
        case .object(let object):
            var container = encoder.container(keyedBy: Path.Segment.self)
            for (key, value) in object {
                try container.encode(value, forKey: .key(key))
            }
        }
    }
}

private extension JSONRepresentation {
    /// The number `container` holds as `Decimal` text, when `double`, the same number, rounds it, such as
    /// `3.1415926535897932384626433832795028841`. Returns `nil` when `double` holds it, so everyday numbers keep
    /// `double`'s text, or when `Decimal` cannot hold it either, such as `1e300`.
    ///
    /// Only a `JSONDecoder` that reads a `Decimal` from the number's own text keeps it exact: swift-foundation's,
    /// on Linux and on Apple platforms from macOS 15. An older one converts through `Double`, which would invent
    /// digits, so those keep `double`.
    /// Whether the number `container` holds is `integer` itself. swift-foundation's `JSONDecoder` reads a fraction
    /// past `Double`'s 17 digits whose `Double` is whole, such as `2.0000000000000000001`, as that whole number when
    /// asked for an integer, so the `Decimal` read from the same text settles it. A decoder without exact `Decimal`s
    /// reads it as `Double` anyway, so it takes the integer.
    static func isWhole(_ integer: some BinaryInteger, in container: any SingleValueDecodingContainer) -> Bool {
        guard #available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *), let decimal = try? container.decode(Decimal.self) else { return true }
        return decimal == Decimal(string: String(integer))
    }

    static func exactNumber(rounding double: Double, in container: any SingleValueDecodingContainer) -> JSONRepresentation? {
        guard #available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *),
              let decimal = try? container.decode(Decimal.self), decimal.isFinite,
              decimal != Decimal(string: double.jsonNumberText)
        else { return nil }
        let text = decimal.description
        return text.isJSONNumber && Double(text) == double ? .number(text) : nil
    }

    /// This number as a `Decimal`, or `nil` when `double` already holds it
    /// exactly or `Decimal` cannot hold it either.
    func exactDecimal(unlessEqualTo double: Double) -> Decimal? {
        guard let text = numberText, let decimal = Decimal(string: text), !decimal.isNaN, decimal != Decimal(string: String(double)) else { return nil }
        return decimal
    }
}
