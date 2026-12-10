import Foundation

extension JSONSchema {
    /// Whether a type with this schema can decode `value` without losing
    /// anything, following the same `JSONDecoder` rules as
    /// ``isSuperset(of:)``:
    ///
    /// - `any` accepts every value.
    /// - An object ignores keys it does not declare.
    /// - An optional property may be missing or `null`.
    /// - An `integer` accepts any number with a whole value, including text
    ///   such as `1.0` and `1e2`, and a `number` accepts any finite number.
    /// - A restricted `cases` list must contain the value, and an integer
    ///   must lie within its bounds.
    /// - A string with a `format` must parse as that type, with
    ///   `UUID(uuidString:)`, `URL(string:)` or `Data(base64Encoded:)`.
    /// - A `set` must not repeat an element, comparing numbers by value.
    ///   `Set` itself decodes `[1, 1, 2]` as `[1, 2]`, silently dropping the
    ///   repeat, so such a value is not contained, as JSON Schema's
    ///   `uniqueItems` and ``isSuperset(of:)``'s refusal to read an `array`
    ///   as a `set` both require.
    /// - A `tuple` needs at least one element for each of its schemas, and
    ///   ignores any more, as `JSONDecoder` does.
    /// - An enum's `cases` needs exactly one of its case keys, as a
    ///   synthesized `init(from:)` requires, holding that case's payload.
    /// - A dictionary's every key must match its key schema. An integer key
    ///   must read as an `Int`, as `JSONDecoder` requires.
    ///
    /// `Float` has no bounds in a schema, so `1e39` is reported as
    /// decodable by a `Float` property.
    ///
    /// A schema is the set of values its type decodes without loss, so this agrees with
    /// the set relations: when `a.isSubset(of: b)` and `a.contains(v)`, then
    /// `b.contains(v)`.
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
        case (.number, .number):
            return value.doubleValue != nil
        case let (.integer(cases, minimum, maximum, _), .number):
            if let integer = value.int64Value ?? value.doubleValue.flatMap(Int64.init(exactly:)) {
                return (cases?.contains(integer) ?? true) && Self.integer(integer, isAtLeast: minimum, atMost: maximum)
            }
            // Above `Int64.max`, so only an unbounded integer holds it.
            return cases == nil && maximum == nil && (value.uint64Value ?? value.doubleValue.flatMap(UInt64.init(exactly:))) != nil
        case let (.string(cases, format, _), .string(text)):
            return (cases?.contains(text) ?? true) && (format?.accepts(text) ?? true)
        case let (.array(items), .array(elements)):
            return elements.allSatisfy { items.contains($0, in: scope) }
        case let (.tuple(items), .array(elements)):
            return elements.count >= items.count && zip(items, elements).allSatisfy { $0.contains($1, in: scope) }
        case let (.cases(cases, _), .object(pairs)):
            let written = pairs.filter { pair in cases.contains { $0.key == pair.key } }
            guard written.count == 1, let payload = cases.first(where: { $0.key == written[0].key })?.value else { return false }
            return payload.contains(written[0].value, in: scope)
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
