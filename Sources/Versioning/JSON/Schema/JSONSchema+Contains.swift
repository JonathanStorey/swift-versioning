import Foundation

extension JSONSchema {
    /// Whether a type with this schema can decode `value`, following the same
    /// `JSONDecoder` rules as ``isSuperset(of:)``:
    ///
    /// - An object ignores keys it does not declare.
    /// - An optional property may be missing or `null`.
    /// - An `integer` accepts any number with a whole value, including text
    ///   such as `1.0` and `1e2`, and a `number` accepts any finite number.
    /// - A restricted `cases` list must contain the value, and an integer
    ///   must lie within its bounds.
    /// - A string with a `format` must parse as that type, with
    ///   `UUID(uuidString:)`, `URL(string:)` or `Data(base64Encoded:)`.
    /// - A `set` must not repeat an element, comparing numbers by value.
    ///
    /// `Float` has no bounds in a schema, so `1e39` is reported as
    /// decodable by a `Float` property.
    ///
    /// A schema is the set of values its type decodes, so this agrees with
    /// the set relations: when `a.isSubset(of: b)` and `a.contains(v)`, then
    /// `b.contains(v)`.
    ///
    /// A `reference` is checked against the enclosing object it names.
    public func contains(_ value: JSONRepresentation) -> Bool {
        contains(value, in: [:], defaults: [:])
    }

    /// Whether ``JSONRepresentation/decode(_:defaults:)`` can decode
    /// `value` as a type with this schema: as ``contains(_:)``, except that
    /// a missing required property counts when `defaults` holds a value for
    /// its schema that the schema contains.
    ///
    /// ```swift
    /// current.contains(storedJSON, defaults: [.boolean: false])   // V2 can decode it, taking false for what V1 never wrote
    /// ```
    public func contains(_ value: JSONRepresentation, defaults: Defaults) -> Bool {
        contains(value, in: [:], defaults: defaults)
    }
}

private extension JSONSchema {
    /// Whether this schema contains `value`, where `scope` holds each
    /// enclosing titled object by its anchor, for references to find, and a
    /// missing property may take its value from `defaults`.
    func contains(_ value: JSONRepresentation, in scope: [String: JSONSchema], defaults: Defaults) -> Bool {
        if case .annotated(let schema, _) = self { return schema.contains(value, in: scope, defaults: defaults) }
        let scope = self.scope(scope)
        switch (self, value) {
        case (.reference(let anchor), _):
            return scope[anchor]?.contains(value, in: scope, defaults: defaults) ?? false
        case (.optional, .null), (.null, .null), (.boolean, .bool):
            return true
        case (.optional(let wrapped), _):
            return wrapped.contains(value, in: scope, defaults: defaults)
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
            return elements.allSatisfy { items.contains($0, in: scope, defaults: defaults) }
        case let (.set(items), .array(elements)):
            return elements.allSatisfy { items.contains($0, in: scope, defaults: defaults) } && elements.indices.allSatisfy { index in
                elements[..<index].allSatisfy { !$0.isEquivalent(to: elements[index]) }
            }
        case let (.dictionary(values), .object(pairs)):
            return pairs.allSatisfy { values.contains($0.value, in: scope, defaults: defaults) }
        case let (.object(properties, _), .object):
            return properties.allSatisfy { property in
                let written = value[property.key] ?? defaults.value(forMissing: property.value)
                return written.map { property.value.contains($0, in: scope, defaults: defaults) } ?? false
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
