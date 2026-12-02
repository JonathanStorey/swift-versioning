/// A type that adds JSON Schema annotations wherever `JSONSchema(for:)`
/// records it, such as a property wrapper.
///
/// ```swift
/// @propertyWrapper
/// struct Deprecated<Value: Codable>: Codable, JSONAnnotatable {
///     static var annotations: Set<JSONAnnotation> { [.deprecated] }
///     var wrappedValue: Value
/// }
/// ```
///
/// Wrappers stack, so `@Deprecated @ReadOnly var name: String` records both.
/// See ``Swift/Set/init(combining:)`` for how stacked annotations combine.
public protocol JSONAnnotatable {
    /// The annotations every value of this type adds to its schema.
    static var annotations: Set<JSONAnnotation> { get }
}

/// A JSON Schema 2020-12 annotation: a keyword that describes a value
/// without constraining it, so a validator accepts the same values with or
/// without it.
///
/// Two annotations are equal when they are the same keyword, whatever their
/// values, so a `Set` holds at most one of each keyword.
public enum JSONAnnotation: Sendable {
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
    /// A custom keyword, written as `"x-<name>": true` without values, as
    /// `"x-<name>": "<value>"` with one, and as a sorted array with several.
    /// JSON Schema treats an unknown keyword as an annotation, and the `x-`
    /// prefix marks it as one.
    case keyword(String, values: Set<String> = [])
}

/// Equal when they are the same keyword, whatever their values.
extension JSONAnnotation: Hashable {
    public static func == (lhs: JSONAnnotation, rhs: JSONAnnotation) -> Bool {
        lhs.pair.key == rhs.pair.key
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(pair.key)
    }
}

extension JSONAnnotation {
    /// The keyword and value this annotation is written as.
    var pair: (key: String, value: JSONRepresentation) {
        switch self {
        case .description(let text): (key: "description", value: .string(text))
        case .comment(let text): (key: "$comment", value: .string(text))
        case .deprecated: (key: "deprecated", value: true)
        case .readOnly: (key: "readOnly", value: true)
        case .writeOnly: (key: "writeOnly", value: true)
        case .keyword(let name, let values) where values.isEmpty: (key: "x-" + name, value: true)
        case .keyword(let name, let values) where values.count == 1: (key: "x-" + name, value: .string(values.first!))
        case .keyword(let name, let values): (key: "x-" + name, value: .array(values.sorted().map(JSONRepresentation.string)))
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
        case (_, .bool(true)) where keyword.count > 2 && keyword.hasPrefix("x-"):
            self = .keyword(String(keyword.dropFirst(2)))
        case (_, .string(let text)) where keyword.count > 2 && keyword.hasPrefix("x-"):
            self = .keyword(String(keyword.dropFirst(2)), values: [text])
        case (_, .array(let elements)) where keyword.count > 2 && keyword.hasPrefix("x-"):
            let values = elements.compactMap(\.stringValue)
            guard !values.isEmpty, values.count == elements.count, Set(values).count == values.count else { return nil }
            self = .keyword(String(keyword.dropFirst(2)), values: Set(values))
        default: return nil
        }
    }
}

extension Set<JSONAnnotation> {
    /// `annotations` combined into one per keyword, as stacked wrappers give
    /// them:
    ///
    /// - The same flag, or the same `description` or `comment` text, given
    ///   more than once is kept once.
    /// - A `keyword` given more than once keeps every value.
    ///
    /// - Throws: `DecodingError.dataCorrupted` for `readOnly` with
    ///   `writeOnly`, two different texts for `description` or `comment`, and
    ///   a `keyword` with an empty name or an empty value, which would not
    ///   read back as written.
    public init(combining annotations: [JSONAnnotation]) throws {
        self = []
        for annotation in annotations {
            if case .keyword(let name, let values) = annotation, name.isEmpty || values.contains("") {
                throw Self.invalid("A keyword needs a name and values that are not empty.")
            }
            guard let index = firstIndex(of: annotation) else {
                insert(annotation)
                continue
            }
            switch (self[index], annotation) {
            case let (.keyword(name, values), .keyword(_, more)):
                update(with: .keyword(name, values: values.union(more)))
            case let (.description(text), .description(other)) where text == other,
                 let (.comment(text), .comment(other)) where text == other,
                 (.deprecated, .deprecated), (.readOnly, .readOnly), (.writeOnly, .writeOnly):
                continue
            default:
                throw Self.invalid("Two annotations give \(annotation.pair.key) different values.")
            }
        }
        if contains(.readOnly) && contains(.writeOnly) {
            throw Self.invalid("A value cannot be both readOnly and writeOnly.")
        }
    }

    private static func invalid(_ message: String) -> DecodingError {
        .dataCorrupted(DecodingError.Context(codingPath: [], debugDescription: message))
    }
}
