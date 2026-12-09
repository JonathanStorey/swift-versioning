/// Compatibility follows `JSONDecoder`. A schema is read as the set of JSON
/// values a type decodes successfully:
///
/// - `any` accepts every schema, and only `any` accepts `any`.
/// - An object ignores keys it does not declare.
/// - An optional property may be missing or `null`.
/// - An `integer` is a valid `number`, because `Double` decodes `1`.
/// - Restricted `cases` must contain every case the other side can send,
///   and integer bounds must contain the other side's bounds, so an `Int8`
///   reader does not accept an `Int` writer.
/// - A string `format` must match, because a `UUID` cannot decode any
///   string. A plain string reader accepts every format.
/// - A number `format` never restricts decoding, because `Double`, `Date`
///   and `Decimal` each decode any number.
/// - An `array` accepts a `set`, but a `set` does not accept an `array`,
///   because `Set` would silently drop repeated elements.
/// - A `tuple` accepts a longer one whose leading positions it accepts, as
///   the decoder ignores the rest. An `array` accepts a `tuple` whose every
///   position it accepts, but a `tuple` never accepts an `array`, which may
///   be too short.
/// - An enum's `cases` must know every case the other side can write, and
///   accept each one's payload. Adding a case keeps old data readable, and
///   removing one does not.
/// - A dictionary's keys must be accepted as well as its values. A plain
///   `String` key accepts an `Int` key, whose text is a number, but an `Int`
///   key does not accept a `String` key.
///
/// `Int`, `Int64`, `UInt` and `UInt64` have no upper bound in a schema, so
/// that their schemas are the same on every platform.
extension JSONSchema {
    /// Whether a type with this schema can decode every value written under
    /// `other`, as in `reader.isSuperset(of: writer)`.
    public func isSuperset(of other: JSONSchema) -> Bool {
        var context = References()
        return isSuperset(of: other, in: &context)
    }

    /// Whether every value valid under this schema is valid under `other`,
    /// as in `writer.isSubset(of: reader)`.
    public func isSubset(of other: JSONSchema) -> Bool {
        other.isSuperset(of: self)
    }

    /// Whether each schema can decode every value written under the other.
    ///
    /// This is broader than `==`. `{"a"}` and `{"a", "b"?}` are compatible,
    /// because the first ignores `b` and the second treats it as missing.
    /// It is not transitive, so it cannot be captured by an id.
    public func isCompatible(with other: JSONSchema) -> Bool {
        isSuperset(of: other) && isSubset(of: other)
    }
}

/// The enclosing titled objects on each side, by anchor, and the pairs of
/// references already being compared, which a recursive type meets again.
private struct References {
    var readers: [String: JSONSchema] = [:]
    var writers: [String: JSONSchema] = [:]
    var compared: Set<[String]> = []
}

private extension JSONSchema {
    /// Whether this reader schema decodes everything `other` writes. A pair
    /// of references met again is assumed to hold, since any difference
    /// shows up on the way around the cycle.
    func isSuperset(of other: JSONSchema, in references: inout References) -> Bool {
        if case .annotated(let schema, _) = self { return schema.isSuperset(of: other, in: &references) }
        if case .annotated(let schema, _) = other { return isSuperset(of: schema, in: &references) }
        if case .any = self { return true }
        references.readers = scope(references.readers)
        references.writers = other.scope(references.writers)
        let saved = references
        defer { (references.readers, references.writers) = (saved.readers, saved.writers) }

        if case .reference(let anchor) = self {
            guard let reader = references.readers[anchor] else { return false }
            let pair = [anchor, other.referenceAnchor ?? ""]
            guard references.compared.insert(pair).inserted else { return true }
            return reader.isSuperset(of: other, in: &references)
        }
        if case .reference(let anchor) = other {
            guard let writer = references.writers[anchor] else { return false }
            let pair = ["", anchor]
            guard references.compared.insert(pair).inserted else { return true }
            return isSuperset(of: writer, in: &references)
        }

        switch (self, other) {
        case (_, .optional(let wrapped)):
            return isSuperset(of: .null, in: &references) && isSuperset(of: wrapped, in: &references)
        case (.optional, .null):
            return true
        case (.optional(let wrapped), _):
            return wrapped.isSuperset(of: other, in: &references)
        case (.any, .any), (.null, .null), (.boolean, .boolean), (.number, .number), (.number, .integer):
            return true
        case let (.integer(cases, minimum, maximum, _), .integer(otherCases, otherMinimum, otherMaximum, _)):
            if let otherCases {
                return otherCases
                    .filter { Self.integer($0, isAtLeast: otherMinimum, atMost: otherMaximum) }
                    .allSatisfy { (cases?.contains($0) ?? true) && Self.integer($0, isAtLeast: minimum, atMost: maximum) }
            }
            return cases == nil
                && (otherMinimum ?? .min) >= (minimum ?? .min)
                && (otherMaximum ?? .max) <= (maximum ?? .max)
        case let (.string(cases, format, _), .string(otherCases, otherFormat, _)):
            return (format == nil || format == otherFormat) && Self.cases(cases, include: otherCases)
        case let (.array(items), .array(otherItems)), let (.array(items), .set(otherItems)), let (.set(items), .set(otherItems)):
            return items.isSuperset(of: otherItems, in: &references)
        case let (.tuple(items), .tuple(otherItems)):
            return items.count <= otherItems.count && zip(items, otherItems).allSatisfy { $0.isSuperset(of: $1, in: &references) }
        case let (.array(items), .tuple(otherItems)):
            return otherItems.allSatisfy { items.isSuperset(of: $0, in: &references) }
        case let (.cases(cases, _), .cases(otherCases, _)):
            return otherCases.allSatisfy { written in
                guard let read = cases.first(where: { $0.key == written.key }) else { return false }
                return read.value.isSuperset(of: written.value, in: &references)
            }
        case let (.dictionary(values, keys), .dictionary(otherValues, otherKeys)):
            // A key is text, so a plain string key accepts every integer key, though an integer key never accepts a
            // string one. A listed string key is not compared with integers, which `Int` reads from text such as "+1".
            if case .string(nil, nil, _) = keys.flattened, case .integer = otherKeys.flattened {
                return values.isSuperset(of: otherValues, in: &references)
            }
            return keys.isSuperset(of: otherKeys, in: &references) && values.isSuperset(of: otherValues, in: &references)
        case let (.object(properties, _), .object(otherProperties, _)):
            return properties.allSatisfy { property in
                guard let written = otherProperties.first(where: { $0.key == property.key }) else {
                    return property.value.isOptional
                }
                return property.value.isSuperset(of: written.value, in: &references)
            }
        default:
            return false
        }
    }

    /// The anchor this schema references, or `nil` when it is not a reference.
    var referenceAnchor: String? {
        if case .reference(let anchor) = self { anchor } else { nil }
    }

    /// `nil` permits any value, so it includes every list. A restricted list
    /// never includes an unrestricted one.
    static func cases<Value>(_ cases: Set<Value>?, include other: Set<Value>?) -> Bool {
        guard let cases else { return true }
        guard let other else { return false }
        return cases.isSuperset(of: other)
    }
}

extension JSONSchema {
    /// Whether `value` lies within the inclusive bounds, where `nil` means
    /// unbounded.
    static func integer(_ value: Int64, isAtLeast minimum: Int64?, atMost maximum: Int64?) -> Bool {
        value >= (minimum ?? .min) && value <= (maximum ?? .max)
    }
}
