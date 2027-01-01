/// A Swift-first description of the shape of a ``JSONRepresentation`` value.
///
/// The cases line up with ``JSONRepresentation`` and are written as JSON
/// Schema draft 2020-12. A few differences follow Swift rather than JSON:
/// `integer` and `number` are separate, `set`, `tuple`, `dictionary` and
/// `keyValuePairs` have cases of their own, and there is no `required` list. Every property is required
/// unless its schema is ``optional(_:)``.
///
/// `title` names the Swift type a schema was recorded from, such as `Note`
/// for a struct or `Priority` for a raw-value enum. It is an annotation
/// only: it never changes equality, hashing, compatibility or the checksum, so
/// renaming a type keeps its schema the same. ``annotated(_:_:)`` works the
/// same way for annotations.
public indirect enum JSONSchema: Sendable {
    public typealias Properties = [(key: String, value: JSONSchema)]

    /// Any JSON value, written as `{}`, the empty schema. `JSONSchema(for:)`
    /// records it for a type whose `init(from:)` reads nothing, which
    /// decodes from any value, such as a marker that only carries
    /// annotations.
    case any
    case null
    case boolean
    /// A whole number. `cases` lists the raw values of an `Int` raw-value enum,
    /// the only values permitted, and `nil` permits any integer. `minimum`
    /// and `maximum` are inclusive bounds, such as `0...255` for `UInt8`.
    case integer(cases: Set<Int64>? = nil, minimum: Int64? = nil, maximum: Int64? = nil, title: String? = nil)
    /// A number. `format` says what the number holds, such as a `Date` or a
    /// `Float`, and `nil` means a plain `Double`.
    case number(format: Format? = nil)
    /// A string. `cases` lists the raw values of a `String` raw-value enum,
    /// the only values permitted, and `nil` permits any string. `format`
    /// says what the text holds, such as a `UUID`.
    case string(cases: Set<String>? = nil, format: Format? = nil, title: String? = nil)
    case array(JSONSchema)
    /// An array read by position, with a schema for each, as `CGPoint` writes
    /// `[x, y]` and `ClosedRange` writes `[lower, upper]`. It holds at least
    /// as many elements as there are schemas, and `JSONDecoder` ignores any
    /// more. Written as JSON Schema `prefixItems` with `minItems`.
    case tuple([JSONSchema])
    /// An array whose elements are all different, as `Set` writes.
    case set(JSONSchema)
    /// An object. Property names must be unique, and writing ``json`` checks
    /// this in debug builds.
    case object(Properties, title: String? = nil)
    /// An object with any keys and values of one schema, as a `Dictionary`
    /// keyed by `String`, `Int` or another `CodingKeyRepresentable` type
    /// writes. `keys` describes the text of each key: `.string()` for a
    /// `String`, `.integer()` for an `Int`, whose keys must read as whole
    /// numbers, and the raw values of a raw-value enum, listed as `cases`
    /// when it is `CaseIterable`. Only `cases` and `format` restrict a key:
    /// integer bounds are not written as JSON Schema, so a key schema never
    /// has them.
    case dictionary(JSONSchema, keys: JSONSchema = .string())
    /// A `Dictionary` whose keys `JSONEncoder` cannot write as object keys,
    /// such as `UUID` or a raw-value enum that is not
    /// `CodingKeyRepresentable`. It is written as one flat array of keys and
    /// values in turn, `[key, value, key, value]`, which `Dictionary` reads
    /// back two elements at a time, keeping the last value of a repeated key.
    /// Named after the standard library's `KeyValuePairs`. Written as JSON
    /// Schema `prefixItems` of the key and value, with `items` allowing
    /// either after them.
    case keyValuePairs(JSONSchema, keys: JSONSchema)
    /// A value that may also be `null`, or a property that may be missing.
    /// Nested optionals mean the same as one, as with `Int??` in JSON, so
    /// `.optional(.optional(x))` equals, hashes and writes as `.optional(x)`.
    case optional(JSONSchema)
    /// The enclosing object whose `title` names `anchor`, written as
    /// `"$ref": "#<anchor>"`, so a recursive type, such as a tree node that
    /// holds its children, has a finite schema.
    case reference(String)
    /// `schema` with `annotations`, such as a description or `deprecated`,
    /// written as keywords beside the schema's own. Annotations never change
    /// equality, hashing, compatibility, merging or the checksum. `JSONSchema(for:)`
    /// records them from ``JSONAnnotatable`` types, outside any `optional`.
    case annotated(JSONSchema, Set<JSONAnnotation>)
}

extension JSONSchema {
    /// What a string or number holds, written with the JSON Schema 2020-12
    /// keyword for it.
    ///
    /// `date`, `decimal` and `float` describe numbers, and the others
    /// describe strings. The number formats are custom names, which 2020-12
    /// allows: a validator that does not know a format treats it as an
    /// annotation and accepts every number.
    public enum Format: String, CaseIterable, Hashable, Sendable {
        /// A `UUID`, written as `"format": "uuid"`.
        case uuid
        /// A `URL`, written as `"format": "uri-reference"`, because a URL
        /// may be relative.
        case uriReference = "uri-reference"
        /// `Data`, written as `"contentEncoding": "base64"`.
        case base64
        /// A `Date`, as `JSONEncoder` writes it by default: seconds since
        /// 2001-01-01 00:00:00 UTC, written as `"format": "seconds-since-2001"`.
        case date = "seconds-since-2001"
        /// A `Decimal`, written as `"format": "decimal"`. Its text is exact,
        /// such as `0.1`, where a `Double` would round it.
        case decimal
        /// A `Float`, written as `"format": "float"`, the name OpenAPI uses.
        /// It keeps about 7 significant digits, where a `Double` keeps about 15.
        case float

        /// Whether the format describes a number rather than a string.
        var isNumeric: Bool {
            self == .date || self == .decimal || self == .float
        }
    }
}

extension JSONSchema {
    var isOptional: Bool {
        if case .optional = flattened { true } else { false }
    }

    /// The schema without annotations around it, and with nested optionals
    /// collapsed to one.
    var flattened: JSONSchema {
        switch self {
        case .annotated(let schema, _): schema.flattened
        case .optional(.optional(let inner)): JSONSchema.optional(inner).flattened
        default: self
        }
    }

    /// This schema without any `.optional` or annotations around it.
    var unwrapped: JSONSchema {
        switch self {
        case .optional(let wrapped), .annotated(let wrapped, _): wrapped.unwrapped
        default: self
        }
    }

    /// The schema of the values themselves: without optionals and annotations, and with a reference followed to the
    /// enclosing object that `scope` holds for its anchor, or `nil` when it holds none.
    func shape(in scope: [String: JSONSchema]?) -> JSONSchema? {
        let shape: JSONSchema = unwrapped
        return if case .reference(let anchor) = shape { scope?[anchor] } else { shape }
    }

    /// The schema of the value at `path`, or `nil` when the schema does not describe it.
    func schema(at path: JSONRepresentation.Path) -> JSONSchema? {
        var current: JSONSchema? = self
        for segment in path {
            current = switch (current?.unwrapped, segment) {
            case (.object(let properties, _)?, .key(let key)): properties.first { $0.key == key }?.value
            case (.tuple(let items)?, .index(let index)): index < items.count ? items[index] : nil
            case let (.keyValuePairs(values, keys)?, .index(index)): index.isMultiple(of: 2) ? keys : values
            case (.dictionary(let value, _)?, .key): value
            case (.array(let element)?, .index), (.set(let element)?, .index): element
            default: nil
            }
        }
        return current
    }

    /// The schema made optional, inside any annotations, where
    /// `JSONSchema(for:)` places them.
    var optionalized: JSONSchema {
        switch self {
        case .annotated(let schema, let annotations): .annotated(schema.optionalized, annotations)
        case .optional: self
        default: .optional(self)
        }
    }

    /// The annotations on this schema, or none.
    public var annotations: Set<JSONAnnotation> {
        switch self {
        case .annotated(let schema, let annotations): annotations.union(schema.annotations)
        case .optional(let wrapped): wrapped.annotations
        default: []
        }
    }

    /// The name of the Swift type this schema was recorded from, or `nil`.
    public var title: String? {
        switch self {
        case .integer(_, _, _, let title), .string(_, _, let title), .object(_, let title): title
        case .annotated(let schema, _): schema.title
        default: nil
        }
    }

    /// The schema without any title, at every depth.
    var untitled: JSONSchema {
        switch self {
        case let .integer(cases, minimum, maximum, _): .integer(cases: cases, minimum: minimum, maximum: maximum)
        case let .string(cases, format, _): .string(cases: cases, format: format)
        case let .object(properties, _): .object(properties.map { (key: $0.key, value: $0.value.untitled) })
        case .array(let items): .array(items.untitled)
        case .tuple(let items): .tuple(items.map(\.untitled))
        case .set(let items): .set(items.untitled)
        case let .dictionary(values, keys): .dictionary(values.untitled, keys: keys.untitled)
        case let .keyValuePairs(values, keys): .keyValuePairs(values.untitled, keys: keys.untitled)
        case .optional(let wrapped): .optional(wrapped.untitled)
        case .annotated(let schema, let annotations): .annotated(schema.untitled, annotations)
        case .any, .null, .boolean, .number, .reference: self
        }
    }

    /// The schema without any annotations, at every depth.
    var unannotated: JSONSchema {
        switch self {
        case .annotated(let schema, _): schema.unannotated
        case let .object(properties, title): .object(properties.map { (key: $0.key, value: $0.value.unannotated) }, title: title)
        case .array(let items): .array(items.unannotated)
        case .tuple(let items): .tuple(items.map(\.unannotated))
        case .set(let items): .set(items.unannotated)
        case let .dictionary(values, keys): .dictionary(values.unannotated, keys: keys.unannotated)
        case let .keyValuePairs(values, keys): .keyValuePairs(values.unannotated, keys: keys.unannotated)
        case .optional(let wrapped): .optional(wrapped.unannotated)
        case .any, .null, .boolean, .integer, .number, .string, .reference: self
        }
    }

    /// The anchor that names an object titled `title` and its references:
    /// the title with every character JSON Schema does not allow in an
    /// anchor replaced by `_`, such as `Tree_Int_` for `Tree<Int>`. A `-` is replaced too, as ``json`` numbers repeated
    /// anchors with it.
    static func anchor(_ title: String) -> String {
        // Nearly every type's name is an anchor already.
        if !title.isEmpty, title.utf8.allSatisfy({ byte in
            switch byte {
            case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "A")...UInt8(ascii: "Z"), UInt8(ascii: "_"): true
            default: false
            }
        }) { return title }
        let allowed = title.enumerated().map { index, character -> Character in
            let isAllowed = character.isASCII && (character.isLetter || character == "_" || index > 0 && (character.isNumber || character == "."))
            return isAllowed ? character : "_"
        }
        return String(allowed)
    }

    /// `scope` with this schema added under its anchor, when it is a titled
    /// object that references may point to.
    func scope(_ scope: [String: JSONSchema]) -> [String: JSONSchema] {
        guard case .object(_, let title?) = flattened else { return scope }
        var scope = scope
        scope[Self.anchor(title)] = flattened
        return scope
    }

    /// Whether `reference(anchor)`, or any reference when `anchor` is `nil`, appears anywhere inside this schema.
    func references(_ anchor: String?) -> Bool {
        switch self {
        case .reference(let name): anchor == nil || name == anchor
        case .object(let properties, _): properties.contains { $0.value.references(anchor) }
        case .tuple(let items): items.contains { $0.references(anchor) }
        case let .keyValuePairs(values, keys): keys.references(anchor) || values.references(anchor)
        case .array(let items), .set(let items), .dictionary(let items, _), .optional(let items), .annotated(let items, _): items.references(anchor)
        default: false
        }
    }
}

// Tuples cannot conform to protocols, so `Equatable` and `Hashable` are
// written by hand. Properties compare and hash without regard to order, like
// `Dictionary`.
extension JSONSchema: Hashable {
    public static func == (lhs: JSONSchema, rhs: JSONSchema) -> Bool {
        switch (lhs.flattened, rhs.flattened) {
        case (.any, .any), (.null, .null), (.boolean, .boolean): true
        case let (.number(l), .number(r)): l == r
        case let (.integer(l, lMin, lMax, _), .integer(r, rMin, rMax, _)): (l, lMin, lMax) == (r, rMin, rMax)
        case let (.string(l, lFormat, _), .string(r, rFormat, _)): l == r && lFormat == rFormat
        case let (.array(l), .array(r)), let (.set(l), .set(r)), let (.optional(l), .optional(r)): l == r
        case let (.dictionary(l, lKeys), .dictionary(r, rKeys)), let (.keyValuePairs(l, lKeys), .keyValuePairs(r, rKeys)): l == r && lKeys == rKeys
        case let (.object(l, _), .object(r, _)): l.hasSamePairs(as: r)
        case let (.tuple(l), .tuple(r)): l == r
        case let (.reference(l), .reference(r)): l == r
        default: false
        }
    }

    public func hash(into hasher: inout Hasher) {
        switch flattened {
        case .null: hasher.combine(0)
        case .boolean: hasher.combine(1)
        case .integer(let cases, let minimum, let maximum, _):
            hasher.combine(2)
            hasher.combine(cases)
            hasher.combine(minimum)
            hasher.combine(maximum)
        case .number(let format):
            hasher.combine(3)
            hasher.combine(format)
        case .string(let cases, let format, _):
            hasher.combine(4)
            hasher.combine(cases)
            hasher.combine(format)
        case .array(let items):
            hasher.combine(5)
            hasher.combine(items)
        case .object(let properties, _):
            hasher.combine(6)
            properties.hashPairsIgnoringOrder(into: &hasher)
        case .optional(let wrapped):
            hasher.combine(7)
            hasher.combine(wrapped)
        case .set(let items):
            hasher.combine(8)
            hasher.combine(items)
        case .dictionary(let values, let keys):
            hasher.combine(9)
            hasher.combine(values)
            hasher.combine(keys)
        case .reference(let anchor):
            hasher.combine(10)
            hasher.combine(anchor)
        case .any:
            hasher.combine(11)
        case .tuple(let items):
            hasher.combine(12)
            hasher.combine(items)
        case .keyValuePairs(let values, let keys):
            hasher.combine(14)
            hasher.combine(values)
            hasher.combine(keys)
        case .annotated(let schema, _):
            // `flattened` removes annotations, so this is never reached.
            hasher.combine(schema)
        }
    }
}
