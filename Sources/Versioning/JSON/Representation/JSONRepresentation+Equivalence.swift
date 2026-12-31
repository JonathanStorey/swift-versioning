import Foundation

extension JSONRepresentation {
    /// Whether two values hold the same data, comparing numbers by value so that `1`, `1.0` and `1e0` match. Everything
    /// else compares as `==` does, with object keys in any order.
    ///
    /// With a `schema`, values also match where its type reads them alike: a `UUID` in either case, a missing optional
    /// property and a `null` one, and the elements of a set or the entries of key-value pairs in any order. Keys the
    /// type does not declare still count. A schema that does not fit the values is ignored. `scope` holds each enclosing
    /// titled object by its anchor, for references to find, or is `nil` for a schema without references.
    func isEquivalent(to other: JSONRepresentation, under schema: JSONSchema? = nil, in scope: [String: JSONSchema]? = nil) -> Bool {
        // Without a schema, as below nearly every value, there is nothing to look up.
        guard let schema else {
            switch (self, other) {
            case let (.number(lhs), .number(rhs)):
                return lhs == rhs || lhs.canonicalJSONNumber == rhs.canonicalJSONNumber
            case let (.array(lhs), .array(rhs)):
                return lhs.count == rhs.count && zip(lhs, rhs).allSatisfy { $0.isEquivalent(to: $1) }
            case let (.object(lhs), .object(rhs)):
                return lhs.count == rhs.count && lhs.allSatisfy { pair in
                    rhs.first { $0.key == pair.key }.map { $0.value.isEquivalent(to: pair.value) } ?? false
                }
            default:
                return self == other
            }
        }
        switch (schema.shape(in: scope), self, other) {
        case (.string(_, .uuid?, _)?, .string(let lhs), .string(let rhs)):
            return lhs == rhs || UUID(uuidString: lhs).map { $0 == UUID(uuidString: rhs) } ?? false
        case let (.object(properties, _)? , .object(lhs), .object(rhs)):
            let scope: [String: JSONSchema]? = scope.map { schema.shape(in: $0)?.scope($0) ?? $0 }
            /// The schema of the property `key`, or `nil` when the type does not declare it.
            func property(_ key: String) -> JSONSchema? { properties.first { $0.key == key }?.value }
            return lhs.allSatisfy { pair in
                let schema: JSONSchema? = property(pair.key)
                guard let value = rhs.first(where: { $0.key == pair.key })?.value else { return pair.value == .null && schema?.isOptional == true }
                return pair.value.isEquivalent(to: value, under: schema, in: scope)
            } && rhs.allSatisfy { pair in
                pair.value == .null && property(pair.key)?.isOptional == true || lhs.contains { $0.key == pair.key }
            }
        case let (.dictionary(values, _)?, .object(lhs), .object(rhs)):
            return lhs.count == rhs.count && lhs.allSatisfy { pair in
                rhs.first { $0.key == pair.key }.map { $0.value.isEquivalent(to: pair.value, under: values, in: scope) } ?? false
            }
        case let (.array(items)?, .array(lhs), .array(rhs)):
            return lhs.count == rhs.count && zip(lhs, rhs).allSatisfy { $0.isEquivalent(to: $1, under: items, in: scope) }
        case (.set?, .array, .array), (.keyValuePairs?, .array, .array), (.tuple?, .array, .array):
            return isEquivalent(to: other) || canonical(under: schema, in: scope) == other.canonical(under: schema, in: scope)
        default:
            return isEquivalent(to: other)
        }
    }
}

extension JSONRepresentation {
    /// This value spelled one way, so that two values holding the same data are `==`, and can be found in a set.
    ///
    /// Numbers equal by value get the same text, and so does a `UUID`, which reads in either case. An optional property
    /// that is `null` is left out, as a missing one is. The elements of a set and the entries of key-value pairs, whose
    /// order says nothing, are sorted. A schema that does not fit the value is ignored, and `nil` spells only numbers.
    ///
    /// With `ignoringUndeclared`, keys and positions that the schema's type does not read are left out too. `scope`
    /// holds each enclosing titled object by its anchor, for references to find, or is `nil` for a schema without any.
    func canonical(under schema: JSONSchema? = nil, in scope: [String: JSONSchema]? = nil, ignoringUndeclared: Bool = false) -> JSONRepresentation {
        let schema: JSONSchema? = schema?.shape(in: scope)
        let scope: [String: JSONSchema]? = if let scope, let schema { schema.scope(scope) } else { scope }
        func canonical(_ value: JSONRepresentation, _ schema: JSONSchema?) -> JSONRepresentation {
            value.canonical(under: schema, in: scope, ignoringUndeclared: ignoringUndeclared)
        }
        switch (schema, self) {
        case (_, .number(let text)):
            return .number(text.canonicalJSONNumber)
        case (.string(_, .uuid?, _)?, .string(let text)):
            // Swift writes a `UUID` in uppercase, and every part of it is ASCII.
            return text.utf8.contains { $0 > UInt8(ascii: "Z") } ? .string(UUID(uuidString: text)?.uuidString ?? text) : self
        case (.object(let properties, _)?, .object(let pairs)):
            return .object(pairs.compactMap { key, value in
                guard let property = properties.first(where: { $0.key == key })?.value else { return ignoringUndeclared ? nil : (key: key, value: canonical(value, nil)) }
                return value == .null && property.isOptional ? nil : (key: key, value: canonical(value, property))
            })
        case (.dictionary(let values, _)?, .object(let pairs)):
            return .object(pairs.map { (key: $0.key, value: canonical($0.value, values)) })
        case (_, .object(let pairs)):
            return .object(pairs.map { (key: $0.key, value: canonical($0.value, nil)) })
        case (.array(let items)?, .array(let elements)):
            return .array(elements.map { canonical($0, items) })
        case (.set(let items)?, .array(let elements)):
            return .array(elements.map { canonical($0, items) }.map { ($0, text: $0.sortText) }.sorted { $0.text < $1.text }.map(\.0))
        case (.tuple(let items)?, .array(let elements)):
            return .array(elements.prefix(ignoringUndeclared ? items.count : elements.count).enumerated().map { index, element in
                canonical(element, index < items.count ? items[index] : nil)
            })
        case let (.keyValuePairs(values, keys)?, .array(elements)) where elements.count.isMultiple(of: 2):
            // A repeated key is read as its last value, as `Dictionary` reads it.
            var entries: [JSONRepresentation: JSONRepresentation] = [:]
            for index in stride(from: 0, to: elements.count, by: 2) { entries[canonical(elements[index], keys)] = canonical(elements[index + 1], values) }
            return .array(entries.map { ($0, text: $0.key.sortText) }.sorted { $0.text < $1.text }.flatMap { [$0.0.key, $0.0.value] })
        case (_, .array(let elements)):
            return .array(elements.map { canonical($0, nil) })
        case (_, .null), (_, .bool), (_, .string):
            return self
        }
    }

    /// Text that two values share only when they are `==`, to sort by.
    private var sortText: String {
        switch self {
        case .object(let pairs): "{" + pairs.map { "\(JSONRepresentation.string($0.key)):\($0.value.sortText)" }.sorted().joined(separator: ",") + "}"
        case .array(let elements): "[" + elements.map(\.sortText).joined(separator: ",") + "]"
        default: description
        }
    }
}

extension String {
    /// The number this JSON text writes, spelled one way, exactly at any length: `100` for `1e2`, and digits with a power
    /// of ten for a fraction or a whole number of more than 40 digits, such as `15e-1` for `1.5` and `1.50`. Text that
    /// is not a JSON number, or whose exponent does not fit an `Int`, stays as it is.
    var canonicalJSONNumber: String {
        // Nearly every number is already spelled this way: digits alone, without a zero before others.
        if utf8.count <= 20, let first = utf8.first(where: { $0 != UInt8(ascii: "-") }), first != UInt8(ascii: "0"),
           utf8.drop(while: { $0 == UInt8(ascii: "-") }).allSatisfy({ (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0) }) { return self }
        guard isJSONNumber else { return self }
        let parts: [Substring.UTF8View] = utf8.split(maxSplits: 1, omittingEmptySubsequences: false) { $0 == UInt8(ascii: "e") || $0 == UInt8(ascii: "E") }
        let sign: String = parts[0].first == UInt8(ascii: "-") ? "-" : ""
        let mantissa: [Substring.UTF8View] = parts[0].dropFirst(sign.utf8.count).split(separator: UInt8(ascii: "."), omittingEmptySubsequences: false)
        let fraction: Int = mantissa.count == 2 ? mantissa[1].count : 0
        var digits: ArraySlice<UInt8> = Array(mantissa.joined()).drop { $0 == UInt8(ascii: "0") }
        guard !digits.isEmpty else { return "0" }  // Zero, whatever its sign and exponent.
        let count: Int = digits.count
        while digits.last == UInt8(ascii: "0") { digits.removeLast() }
        guard let written: Int = parts.count == 2 ? Int(String(parts[1])!) : 0 else { return self }
        let (exponent, overflows) = written.addingReportingOverflow(count - digits.count - fraction)
        guard !overflows else { return self }
        let text: String = sign + String(decoding: digits, as: UTF8.self)
        guard exponent >= 0, exponent <= 40 - digits.count else { return "\(text)e\(exponent)" }
        return text + String(repeating: "0", count: exponent)
    }
}
