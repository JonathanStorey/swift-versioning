import Foundation

extension JSONRepresentation {
    /// Whether two values hold the same data, comparing numbers by value so
    /// that `1`, `1.0` and `1e0` match. Everything else compares as `==`
    /// does, with object keys in any order.
    func isEquivalent(to other: JSONRepresentation) -> Bool {
        switch (self, other) {
        case let (.number(lhs), .number(rhs)):
            lhs == rhs || lhs.jsonNumberValue.map { $0 == rhs.jsonNumberValue } ?? false
        case let (.array(lhs), .array(rhs)):
            lhs.count == rhs.count && zip(lhs, rhs).allSatisfy { $0.isEquivalent(to: $1) }
        case let (.object(lhs), .object(rhs)):
            lhs.count == rhs.count && lhs.allSatisfy { pair in
                rhs.first { $0.key == pair.key }.map { $0.value.isEquivalent(to: pair.value) } ?? false
            }
        default:
            self == other
        }
    }
}

extension JSONRepresentation {
    /// Whether `schema`'s type would decode both values the same: keys it
    /// does not declare are ignored, and a missing optional property equals
    /// `null`. A schema that does not fit the values is ignored, and `nil`
    /// compares everything.
    func isEquivalent(to other: JSONRepresentation, under schema: JSONSchema?) -> Bool {
        switch (schema?.flattened, self, other) {
        case (nil, _, _):
            return isEquivalent(to: other)
        case (.optional(let wrapped)?, _, _):
            return self == .null || other == .null ? self == other : isEquivalent(to: other, under: wrapped)
        case let (.array(items)?, .array(lhs), .array(rhs)), let (.set(items)?, .array(lhs), .array(rhs)):
            return lhs.count == rhs.count && zip(lhs, rhs).allSatisfy { $0.isEquivalent(to: $1, under: items) }
        case let (.tuple(items)?, .array(lhs), .array(rhs)):
            // Only the positions the type reads count.
            return lhs.count >= items.count && rhs.count >= items.count
                && items.indices.allSatisfy { lhs[$0].isEquivalent(to: rhs[$0], under: items[$0]) }
        case let (.keyValuePairs(values, keys)?, .array(lhs), .array(rhs)):
            // The same entries, in any order: each key on one side has an equivalent key on the other, with an
            // equivalent value. A repeated key is read as its last value, as `Dictionary` reads it.
            guard lhs.count.isMultiple(of: 2), rhs.count.isMultiple(of: 2) else { return isEquivalent(to: other) }
            func entries(_ elements: [JSONRepresentation]) -> [(key: JSONRepresentation, value: JSONRepresentation)] {
                var entries: [(key: JSONRepresentation, value: JSONRepresentation)] = []
                for index in stride(from: 0, to: elements.count, by: 2) {
                    entries.removeAll { $0.key.isEquivalent(to: elements[index], under: keys) }
                    entries.append((key: elements[index], value: elements[index + 1]))
                }
                return entries
            }
            let (mine, yours) = (entries(lhs), entries(rhs))
            return mine.count == yours.count && mine.allSatisfy { entry in
                yours.first { $0.key.isEquivalent(to: entry.key, under: keys) }.map { $0.value.isEquivalent(to: entry.value, under: values) } ?? false
            }
        case let (.dictionary(values, _)?, .object(lhs), .object(rhs)):
            return lhs.count == rhs.count && lhs.allSatisfy { pair in
                rhs.first { $0.key == pair.key }.map { $0.value.isEquivalent(to: pair.value, under: values) } ?? false
            }
        case let (.object(properties, _)?, .object, .object):
            return properties.allSatisfy { property in
                let schema = property.value
                let lhs = self[property.key], rhs = other[property.key]
                if schema.isOptional { return (lhs ?? .null).isEquivalent(to: rhs ?? .null, under: schema) }
                guard let lhs, let rhs else { return lhs == nil && rhs == nil }
                return lhs.isEquivalent(to: rhs, under: schema)
            }
        default:
            return isEquivalent(to: other)
        }
    }
}

private extension String {
    /// The exact value of valid JSON number text, or `nil`. `Decimal` holds
    /// 38 significant digits, so longer numbers compare after rounding.
    var jsonNumberValue: Decimal? {
        guard isJSONNumber, let value = Decimal(string: self), !value.isNaN else { return nil }
        return value
    }
}
