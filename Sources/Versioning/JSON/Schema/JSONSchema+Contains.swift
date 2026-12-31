import Foundation

extension JSONSchema {
    /// Whether a type with this schema can decode `value`, following the same
    /// `JSONDecoder` rules as ``isSuperset(of:)``:
    ///
    /// - `any` accepts every value.
    /// - An object ignores keys it does not declare.
    /// - An optional property may be missing or `null`.
    /// - An `integer` accepts any number with a whole value that fits the type,
    ///   including text such as `1.0` and `1e2`: up to `Int64.max` where the
    ///   schema has no `minimum`, as for `Int`, and up to `UInt64.max` where
    ///   it has one and no `maximum`, as for `UInt`. A `number` accepts any
    ///   number its type holds, so a `Float` refuses `1e39`.
    /// - A restricted `cases` list must contain the value, and an integer
    ///   must lie within its bounds.
    /// - A string with a `format` must parse as that type, with
    ///   `UUID(uuidString:)`, `URL(string:)` or `Data(base64Encoded:)`.
    /// - A `set` must not repeat an element, comparing numbers by value.
    /// - A `tuple` needs at least one element for each of its schemas, and
    ///   ignores any more, as `JSONDecoder` does.
    /// - A dictionary's every key must match its key schema. An integer key
    ///   must read as an `Int`, as `JSONDecoder` requires. Key-value pairs
    ///   need an even count, keys and values in turn.
    ///
    /// Neither ``json`` nor the set relations know the bounds that a type does
    /// not write, those of `Int`, `UInt`, `Double`, `Decimal` and `Float`.
    /// Otherwise a schema is the set of values its type decodes: when
    /// `a.isSubset(of: b)` and `a.contains(v)`, then `b.contains(v)`.
    ///
    /// What a type checks beyond its shape is not in its schema, such as that
    /// a range's bounds are in order, or the cases of an enum whose raw value
    /// is a `Double`.
    ///
    /// A `reference` is checked against the enclosing object it names.
    public func contains(_ value: JSONRepresentation) -> Bool {
        contains(value, in: [:])
    }
}

private extension JSONSchema {
    /// Whether a dictionary with this key schema decodes the object key
    /// `text`. An integer key must read as a whole number, as `Int(_:)` reads
    /// it, before its cases and bounds are checked.
    func contains(key text: String) -> Bool {
        guard case .integer = flattened else { return contains(.string(text)) }
        guard let integer = Int64(text) else { return false }
        return contains(.number(String(integer)))
    }

    /// Whether this schema contains `value`, where `scope` holds each
    /// enclosing titled object by its anchor, for references to find.
    func contains(_ value: JSONRepresentation, in scope: [String: JSONSchema]) -> Bool {
        if case .annotated(let schema, _) = self { return schema.contains(value, in: scope) }
        let scope = self.scope(scope)
        switch (self, value) {
        case (.reference(let anchor), _):
            return scope[anchor]?.contains(value, in: scope) ?? false
        case (.any, _):
            return true
        case (.optional, .null), (.null, .null), (.boolean, .bool):
            return true
        case (.optional(let wrapped), _):
            return wrapped.contains(value, in: scope)
        case (.number(let format), .number):
            return value.fits(format)
        case let (.integer(cases, minimum, maximum, _), .number):
            if let integer = value.integerText.flatMap({ Int64($0) }) {
                return (cases?.contains(integer) ?? true) && Self.integer(integer, isAtLeast: minimum, atMost: maximum)
            }
            // Above `Int64.max`, so only a `UInt` or `UInt64` holds it, whose schema has a minimum and no maximum.
            return cases == nil && minimum != nil && maximum == nil && value.integerText.flatMap { UInt64($0) } != nil
        case let (.string(cases, format, _), .string(text)):
            return (cases?.contains(text) ?? true) && (format?.accepts(text) ?? true)
        case let (.array(items), .array(elements)):
            return elements.allSatisfy { items.contains($0, in: scope) }
        case let (.tuple(items), .array(elements)):
            return elements.count >= items.count && zip(items, elements).allSatisfy { $0.contains($1, in: scope) }
        case let (.keyValuePairs(values, keys), .array(elements)):
            // `Dictionary` reads two elements at a time, and throws when a key has no value after it.
            return elements.count.isMultiple(of: 2) && elements.indices.allSatisfy { index in
                (index.isMultiple(of: 2) ? keys : values).contains(elements[index], in: scope)
            }
        case let (.set(items), .array(elements)):
            return elements.allSatisfy { items.contains($0, in: scope) } && elements.indices.allSatisfy { index in
                elements[..<index].allSatisfy { !$0.isEquivalent(to: elements[index]) }
            }
        case let (.dictionary(values, keys), .object(pairs)):
            return pairs.allSatisfy { keys.contains(key: $0.key) && values.contains($0.value, in: scope) }
        case let (.object(properties, _), .object):
            return properties.allSatisfy { property in
                guard let written = value[property.key] else { return property.value.isOptional }
                return property.value.contains(written, in: scope)
            }
        default:
            return false
        }
    }
}

private extension JSONRepresentation {
    /// This number as an integer's text, however it is written, or `nil` when it is not whole or has more digits than
    /// any integer type.
    var integerText: String? {
        numberText.map(\.canonicalJSONNumber).flatMap { $0.utf8.contains(UInt8(ascii: "e")) ? nil : $0 }
    }

    /// Whether `JSONDecoder` reads this number as the type behind `format`. It refuses one so large that it would read as
    /// infinity, and one so small that it would read as zero.
    func fits(_ format: JSONSchema.Format?) -> Bool {
        guard let text = numberText else { return false }
        func fits(_ value: some BinaryFloatingPoint) -> Bool { value.isFinite && (value != 0 || text.canonicalJSONNumber == "0") }
        return switch format {
        case .float: Float(text).map(fits) ?? false
        case .decimal: Decimal(string: text).map { !$0.isNaN } ?? false
        default: Double(text).map(fits) ?? false
        }
    }
}

extension JSONSchema.Format {
    /// Whether the type behind the format decodes `text`.
    func accepts(_ text: String) -> Bool {
        switch self {
        case .uuid: UUID(uuidString: text) != nil
        case .uriReference: URL(string: text) != nil
        case .base64: Data(base64Encoded: text) != nil
        case .date, .decimal, .float: false
        }
    }
}
