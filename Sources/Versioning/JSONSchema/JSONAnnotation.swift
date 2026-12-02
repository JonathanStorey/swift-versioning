/// A type that adds JSON Schema annotations wherever `JSONSchema(for:)`
/// records it, such as a property wrapper.
///
/// ```swift
/// @propertyWrapper
/// struct Deprecated<Value: Codable>: Codable, JSONAnnotatable {
///     static var annotation: JSONAnnotation { .deprecated }
///     var wrappedValue: Value
/// }
/// ```
///
/// Wrappers stack, so `@Deprecated @ReadOnly var name: String` records both.
public protocol JSONAnnotatable {
    /// The annotations every value of this type adds to its schema.
    static var annotation: JSONAnnotation { get }
}

/// A JSON Schema 2020-12 annotation: a keyword that describes a value
/// without constraining it, so a validator accepts the same values with or
/// without it.
///
/// An array literal combines several, as in `[.deprecated, .readOnly]`.
public enum JSONAnnotation: Hashable, Sendable, ExpressibleByArrayLiteral {
    /// Written as `"description": "<text>"`.
    case description(String)
    /// Written as `"$comment": "<text>"`, a note for people reading the schema.
    case comment(String)
    /// Written as `"deprecated": true`.
    case deprecated
    /// Written as `"readOnly": true`.
    case readOnly
    /// Written as `"writeOnly": true`.
    case writeOnly
    /// A custom keyword, written as `"x-<name>": true`. JSON Schema treats an
    /// unknown keyword as an annotation, and the `x-` prefix marks it as one.
    case keyword(String)
    /// A custom keyword with a value, written as `"x-<name>": "<value>"`.
    case keyword(String, value: String)
    /// Each of `annotations`.
    case combined([JSONAnnotation])

    public init(arrayLiteral annotations: JSONAnnotation...) {
        self = .combined(annotations)
    }
}

extension JSONAnnotation {
    /// The single annotations this one holds, with `combined` taken apart.
    var elements: [JSONAnnotation] {
        if case .combined(let annotations) = self { annotations.flatMap(\.elements) } else { [self] }
    }

    /// The keyword and value this annotation is written as. Only meaningful
    /// for a single annotation.
    var pair: (key: String, value: JSONRepresentation) {
        switch self {
        case .description(let text): (key: "description", value: .string(text))
        case .comment(let text): (key: "$comment", value: .string(text))
        case .deprecated: (key: "deprecated", value: true)
        case .readOnly: (key: "readOnly", value: true)
        case .writeOnly: (key: "writeOnly", value: true)
        case .keyword(let name): (key: "x-" + name, value: true)
        case .keyword(let name, value: let text): (key: "x-" + name, value: .string(text))
        case .combined: (key: "", value: .null)
        }
    }

    /// The annotation written as `keyword` with `value`, or `nil` when it is
    /// not one ``JSONSchema/json`` writes.
    init?(keyword: String, value: JSONRepresentation) {
        switch (keyword, value) {
        case ("description", .string(let text)): self = .description(text)
        case ("$comment", .string(let text)): self = .comment(text)
        case ("deprecated", .bool(true)): self = .deprecated
        case ("readOnly", .bool(true)): self = .readOnly
        case ("writeOnly", .bool(true)): self = .writeOnly
        case (_, .bool(true)) where keyword.count > 2 && keyword.hasPrefix("x-"): self = .keyword(String(keyword.dropFirst(2)))
        case (_, .string(let text)) where keyword.count > 2 && keyword.hasPrefix("x-"): self = .keyword(String(keyword.dropFirst(2)), value: text)
        default: return nil
        }
    }
}

extension Set<JSONAnnotation> {
    /// Adds the single annotations in `annotation`, and returns the keyword of
    /// the first one that conflicts with one already here, the same keyword
    /// with another value, or `nil` when none does.
    mutating func insert(checking annotation: JSONAnnotation) -> String? {
        for element in annotation.elements {
            if contains(where: { $0.pair.key == element.pair.key && $0 != element }) { return element.pair.key }
            insert(element)
        }
        return nil
    }
}
