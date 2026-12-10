/// Converts to and from JSON Schema draft 2020-12 text.
///
/// Every keyword written is one the 2020-12 dialect defines: `type`,
/// `enum`, `minimum`, `maximum`, `format`, `contentEncoding`, `items`,
/// `uniqueItems`, `prefixItems`, `minItems`, `properties`, `required`,
/// `additionalProperties`, `propertyNames`, `pattern`, `anyOf` and `oneOf`,
/// along with the `false` schema, which refuses every value. ``any`` is the empty schema, `{}`, which accepts every value. A whole document, ``json``, also declares the dialect with
/// `"$schema"`.
///
/// An optional property is left out of `required`, matching `JSONEncoder`,
/// which omits `nil` properties. `required` is written sorted, so equal
/// schemas write equal JSON. Anywhere else, an optional schema is written
/// as `{"anyOf": [<wrapped>, {"type": "null"}]}`.
///
/// Schemas come from types through `JSONSchema(for:)`. A stored schema is
/// read back with `Codable`, which uses the internal `init?(json:)`. That
/// initializer reads exactly the subset of JSON Schema that ``json``
/// writes, so it restores schemas this library wrote
/// rather than importing arbitrary ones. Anything it cannot represent fails
/// instead of being dropped: an unknown keyword, a duplicate key, or a
/// `required` name with no matching property.
///
/// Annotations are written as the 2020-12 keywords `description`,
/// `$comment`, `deprecated`, `readOnly` and `writeOnly`, and custom ones with
/// an `x-` prefix, beside the schema's own keywords. Any schema may carry
/// them, and they read back as ``annotated(_:_:)``. Annotations on ``any``
/// are the only keywords of their schema, such as `{"x-flag": true}`.
extension JSONSchema {
    /// The URI that declares the JSON Schema 2020-12 dialect.
    static let dialect: JSONRepresentation = "https://json-schema.org/draft/2020-12/schema"

    /// Reads a whole document, whose root may declare the dialect with
    /// `"$schema"`. Any other dialect is refused.
    init?(document: JSONRepresentation) {
        guard case .object(var object) = document else { return nil }
        if let index = object.firstIndex(where: { $0.key == "$schema" }) {
            guard object[index].value == Self.dialect else { return nil }
            object.remove(at: index)
        }
        self.init(json: .object(object))
    }

    init?(json: JSONRepresentation) {
        guard case .object(let object) = json else { return nil }
        let keys = object.map(\.key)
        guard Set(keys).count == keys.count else { return nil }
        let annotations = object.compactMap { JSONAnnotation(keyword: $0.key, value: $0.value) }
        guard !annotations.isEmpty else {
            guard let schema = JSONSchema(unannotated: json) else { return nil }
            self = schema
            return
        }
        guard let schema = JSONSchema(unannotated: .object(object.filter { JSONAnnotation(keyword: $0.key, value: $0.value) == nil })) else {
            return nil
        }
        guard let combined = try? Set(combining: annotations) else { return nil }
        self = .annotated(schema, combined)
    }

    /// Reads a schema whose annotation keywords are already taken out.
    private init?(unannotated json: JSONRepresentation) {
        guard case .object(let object) = json else { return nil }
        let keys = object.map(\.key)

        let schema: JSONSchema
        let allowedKeys: Set<String>

        if object.isEmpty {
            schema = .any
            allowedKeys = []
        } else if case .string(let target)? = json["$ref"] {
            guard target.hasPrefix("#"), target.count > 1 else { return nil }
            schema = .reference(String(target.dropFirst()))
            allowedKeys = ["$ref"]
        } else if case .array(let options)? = json["anyOf"] {
            guard options.count == 2, options[1] == Self.null.body, let wrapped = JSONSchema(json: options[0]) else { return nil }
            schema = .optional(wrapped)
            allowedKeys = ["anyOf"]
        } else if json["oneOf"] != nil {
            // Read apart from the rest, so this initializer's frame stays small for deeply nested schemas.
            guard let cases = JSONSchema(oneOf: json) else { return nil }
            schema = cases
            allowedKeys = ["oneOf", "title", "$anchor"]
        } else {
            guard case .string(let type)? = json["type"] else { return nil }
            let title: String?
            switch json["title"] {
            case nil: title = nil
            case .string(let text)?: title = text
            default: return nil
            }
            switch type {
            case "null": schema = .null
            case "boolean": schema = .boolean
            case "integer":
                guard let cases = Self.cases(from: json, \.int64Value),
                      let minimum = Self.bound(json["minimum"]),
                      let maximum = Self.bound(json["maximum"])
                else { return nil }
                schema = .integer(cases: cases, minimum: minimum, maximum: maximum, title: title)
            case "number":
                guard let format = Self.numberFormat(from: json) else { return nil }
                schema = .number(format: format)
            case "string":
                guard let cases = Self.cases(from: json, \.stringValue), let format = Self.format(from: json) else { return nil }
                schema = .string(cases: cases, format: format, title: title)
            case "array":
                if json["prefixItems"] != nil {
                    guard let tuple = JSONSchema(prefixItems: json) else { return nil }
                    schema = tuple
                } else {
                    guard let items = json["items"].flatMap(JSONSchema.init(json:)),
                          case .bool(let isUnique) = json["uniqueItems"] ?? false
                    else { return nil }
                    schema = isUnique ? .set(items) : .array(items)
                }
            case "object":
                switch json["additionalProperties"] {
                case nil:
                    guard let properties = Self.properties(from: json) else { return nil }
                    schema = .object(properties, title: title)
                case .object?:
                    let keys: JSONSchema? = if let names = json["propertyNames"] { JSONSchema(propertyNames: names) } else { .string() }
                    guard json["properties"] == nil, json["required"] == nil,
                          let values = json["additionalProperties"].flatMap(JSONSchema.init(json:)),
                          let keys
                    else { return nil }
                    schema = .dictionary(values, keys: keys)
                default:
                    return nil
                }
            default:
                return nil
            }
            allowedKeys = switch type {
            case "array": json["prefixItems"] == nil ? ["type", "items", "uniqueItems"] : ["type", "prefixItems", "minItems"]
            case "object": ["type", "title", "$anchor", "properties", "required", "additionalProperties", "propertyNames"]
            case "integer": ["type", "title", "enum", "minimum", "maximum"]
            case "number": ["type", "format"]
            case "string": ["type", "title", "enum", "format", "contentEncoding"]
            default: ["type"]
            }
        }

        guard allowedKeys.isSuperset(of: keys) else { return nil }
        self = schema
    }
}

extension JSONSchema {
    /// The schema as a JSON Schema 2020-12 document, declaring the dialect
    /// with `"$schema"`. It describes exactly what `JSONEncoder` writes: an
    /// optional property is left out of `required`, and undeclared keys are
    /// allowed, as `JSONDecoder` ignores them.
    public var json: JSONRepresentation {
        guard case .object(let object) = body else { return body }
        return .object([(key: "$schema", value: Self.dialect)] + object)
    }

    /// The schema without `"$schema"`, as it is written inside another.
    var body: JSONRepresentation {
        // Annotations are keywords beside the schema's own, sorted so equal
        // schemas write equal JSON.
        if case .annotated(let schema, let annotations) = self {
            guard case .object(let object) = schema.body else { return schema.body }
            return .object(object + annotations.map(\.pair).sorted { $0.key < $1.key })
        }
        switch flattened {
        case .any: return .object([])
        case .null: return ["type": "null"]
        case .boolean: return ["type": "boolean"]
        case .integer(let cases, let minimum, let maximum, let title):
            var object = Self.scalar("integer", title: title, cases: cases?.sorted().map { JSONRepresentation.number(String($0)) })
            if let minimum { object.append((key: "minimum", value: .number(String(minimum)))) }
            if let maximum { object.append((key: "maximum", value: .number(String(maximum)))) }
            return .object(object)
        case .number(let format):
            var object: JSONRepresentation.Object = [(key: "type", value: "number")]
            if let format { object.append((key: "format", value: .string(format.rawValue))) }
            return .object(object)
        case .string(let cases, let format, let title):
            var object = Self.scalar("string", title: title, cases: cases?.sorted().map(JSONRepresentation.string))
            switch format {
            case nil: break
            case .base64: object.append((key: "contentEncoding", value: "base64"))
            case let format?: object.append((key: "format", value: .string(format.rawValue)))
            }
            return .object(object)
        case .array(let items): return ["type": "array", "items": items.body]
        case .set(let items): return ["type": "array", "items": items.body, "uniqueItems": true]
        case .tuple(let items):
            assert(!items.isEmpty, "JSONSchema.tuple has no positions, which JSON Schema prefixItems does not allow")
            return ["type": "array", "prefixItems": .array(items.map(\.body)), "minItems": .number(String(items.count))]
        case .cases(let cases, let title):
            // Written apart from the rest, so this property's frame stays small for deeply nested schemas.
            return Self.oneOf(cases, title: title)
        case let .dictionary(values, keys):
            var object: JSONRepresentation.Object = [(key: "type", value: "object"), (key: "additionalProperties", value: values.body)]
            // A `String` key needs no `propertyNames`, as every object key is a string.
            if keys != .string() { object.append((key: "propertyNames", value: keys.propertyNames)) }
            return .object(object)
        case .optional(let wrapped): return ["anyOf": [wrapped.body, Self.null.body]]
        case .reference(let anchor): return ["$ref": .string("#" + anchor)]
        case .annotated(let schema, _): return schema.body
        case .object(let properties, let title):
            assert(Set(properties.map(\.key)).count == properties.count, "JSONSchema.object has duplicate property names")
            // `required` is a set in JSON Schema. Sorting it means equal
            // schemas, whatever their property order, write equal JSON.
            var object: JSONRepresentation.Object = [(key: "type", value: "object")]
            if let title {
                object.append((key: "title", value: .string(title)))
                if properties.contains(where: { $0.value.references(Self.anchor(title)) }) {
                    object.append((key: "$anchor", value: .string(Self.anchor(title))))
                }
            }
            object += [
                (key: "properties", value: .object(properties.map { (key: $0.key, value: $0.value.propertySchema.body) })),
            ]
            let required = properties.filter { !$0.value.isOptional }.map(\.key).sorted().map(JSONRepresentation.string)
            if !required.isEmpty {
                object.append((key: "required", value: .array(required)))
            }
            return .object(object)
        }
    }
}

extension JSONSchema {
    /// The `pattern` of an integer dictionary key: the text `Int(_:)` reads,
    /// which `JSONDecoder` uses for an `Int` key.
    static let integerKeyPattern = "^[+-]?[0-9]+$"

    /// A dictionary key schema as JSON Schema `propertyNames`. Every key is
    /// text, so an integer key is written as a string with
    /// ``integerKeyPattern``, and its cases as their decimal text. Integer
    /// bounds are not written.
    var propertyNames: JSONRepresentation {
        guard case let .integer(cases, _, _, title) = flattened else { return body }
        var object = Self.scalar("string", title: title, cases: cases?.sorted().map { .string(String($0)) })
        object.append((key: "pattern", value: .string(Self.integerKeyPattern)))
        return .object(object)
    }

    /// An enum's cases as `oneOf`, sorted by case name, so equal schemas
    /// write equal JSON. Each alternative requires its own case key and
    /// refuses the others, as a synthesized `init(from:)` reads exactly one
    /// case.
    static func oneOf(_ cases: Properties, title: String?) -> JSONRepresentation {
        assert(Set(cases.map(\.key)).count == cases.count, "JSONSchema.cases has duplicate case names")
        var object: JSONRepresentation.Object = []
        if let title {
            object.append((key: "title", value: .string(title)))
            if cases.contains(where: { $0.value.references(Self.anchor(title)) }) {
                object.append((key: "$anchor", value: .string(Self.anchor(title))))
            }
        }
        let sorted = cases.sorted { $0.key < $1.key }
        let alternatives: [JSONRepresentation] = sorted.map { written in
            let properties: JSONRepresentation.Object = sorted.map { other in
                (key: other.key, value: other.key == written.key ? written.value.body : .bool(false))
            }
            return .object([(key: "type", value: "object"), (key: "properties", value: .object(properties)),
                            (key: "required", value: .array([.string(written.key)]))])
        }
        object.append((key: "oneOf", value: .array(alternatives)))
        return .object(object)
    }

    /// Reads a tuple, written as `prefixItems` with a `minItems` of their count.
    init?(prefixItems json: JSONRepresentation) {
        guard case .array(let positions)? = json["prefixItems"] else { return nil }
        let items: [JSONSchema] = positions.compactMap(JSONSchema.init(json:))
        guard !items.isEmpty, items.count == positions.count, json["minItems"]?.int64Value == Int64(items.count) else { return nil }
        self = .tuple(items)
    }

    /// Reads an enum's cases, as ``oneOf(_:title:)`` writes them: each
    /// alternative requires its own case key, holding its payload, and
    /// refuses every other case key.
    init?(oneOf json: JSONRepresentation) {
        guard case .array(let alternatives)? = json["oneOf"] else { return nil }
        let names: [String] = alternatives.compactMap { $0["required"]?.arrayValue?.first?.stringValue }
        guard !alternatives.isEmpty, names.count == alternatives.count, Set(names).count == names.count else { return nil }
        var cases: Properties = []
        for (name, alternative) in zip(names, alternatives) {
            guard case .object(let parts) = alternative, Set(parts.map(\.key)) == ["type", "properties", "required"],
                  alternative["type"] == "object", alternative["required"] == .array([.string(name)]),
                  case .object(let properties)? = alternative["properties"],
                  properties.count == names.count, Set(properties.map(\.key)) == Set(names),
                  properties.allSatisfy({ $0.key == name || $0.value == .bool(false) }),
                  let payload = alternative["properties"]?[name].flatMap(JSONSchema.init(json:))
            else { return nil }
            cases.append((key: name, value: payload))
        }
        let title: String?
        switch json["title"] {
        case nil: title = nil
        case .string(let text)?: title = text
        default: return nil
        }
        self = .cases(cases, title: title)
    }

    /// Reads a dictionary's `propertyNames`, as ``propertyNames`` writes it:
    /// a string schema, or an integer key written as a string with
    /// ``integerKeyPattern``.
    init?(propertyNames json: JSONRepresentation) {
        guard case .object(let object) = json else { return nil }
        guard json["pattern"] == .string(Self.integerKeyPattern) else {
            guard let schema = JSONSchema(json: json), case .string = schema.flattened else { return nil }
            self = schema
            return
        }
        let title: String?
        switch json["title"] {
        case nil: title = nil
        case .string(let text)?: title = text
        default: return nil
        }
        guard json["type"] == "string",
              Set(["type", "title", "enum", "pattern"]).isSuperset(of: object.map(\.key)),
              let cases = Self.cases(from: json, { $0.stringValue.flatMap { Int64($0) } })
        else { return nil }
        self = .integer(cases: cases, title: title)
    }
}

private extension JSONSchema {
    /// `{"type": <type>}`, plus a sorted `"enum"` list when values are
    /// restricted, so equal schemas write equal JSON.
    static func scalar(_ type: String, title: String?, cases: [JSONRepresentation]?) -> JSONRepresentation.Object {
        var object: JSONRepresentation.Object = [(key: "type", value: .string(type))]
        if let title { object.append((key: "title", value: .string(title))) }
        if let cases {
            object.append((key: "enum", value: .array(cases)))
        }
        return object
    }

    /// Reads an optional `"minimum"` or `"maximum"`. Returns `.some(nil)`
    /// when there is none, and `nil` when it is not a 64-bit integer.
    static func bound(_ json: JSONRepresentation?) -> Int64?? {
        guard let json else { return .some(nil) }
        guard let value = json.int64Value else { return nil }
        return .some(value)
    }

    /// Reads an optional `"format"` or `"contentEncoding"`. Returns
    /// `.some(nil)` when there is neither, and `nil` when either is unknown
    /// or both are present.
    static func format(from json: JSONRepresentation) -> Format?? {
        switch (json["format"], json["contentEncoding"]) {
        case (nil, nil):
            return .some(nil)
        case (.string(let name)?, nil):
            guard let format = Format(rawValue: name), format != .base64, !format.isNumeric else { return nil }
            return .some(format)
        case (nil, .string("base64")?):
            return .some(.base64)
        default:
            return nil
        }
    }

    /// Reads an optional number `"format"`. Returns `.some(nil)` when there
    /// is none, and `nil` when it is not a number format.
    static func numberFormat(from json: JSONRepresentation) -> Format?? {
        guard let value = json["format"] else { return .some(nil) }
        guard case .string(let name) = value, let format = Format(rawValue: name), format.isNumeric else { return nil }
        return .some(format)
    }

    /// Reads an optional `"enum"` list. Returns `.some(nil)` when there is no
    /// list, and `nil` when the list is malformed or repeats a value.
    static func cases<Value: Hashable>(from json: JSONRepresentation, _ read: (JSONRepresentation) -> Value?) -> Set<Value>?? {
        guard let list = json["enum"] else { return .some(nil) }
        guard let elements = list.arrayValue else { return nil }
        let values = elements.compactMap(read)
        guard values.count == elements.count else { return nil }
        let allowed = Set(values)
        guard allowed.count == values.count else { return nil }
        return allowed
    }

    /// Reads `properties` and `required` from an object schema. A property
    /// missing from `required` becomes ``JSONSchema/optional(_:)``.
    static func properties(from json: JSONRepresentation) -> Properties? {
        guard case .object(let object) = json["properties"] ?? [:],
              let requiredList = (json["required"] ?? []).arrayValue
        else { return nil }
        let required = requiredList.compactMap(\.stringValue)
        guard required.count == requiredList.count else { return nil }
        let names = object.map(\.key)
        guard Set(names).count == names.count,
              Set(required).count == required.count,
              Set(required).isSubset(of: names)
        else { return nil }

        var properties: Properties = []
        for (name, value) in object {
            guard let schema = JSONSchema(json: value) else { return nil }
            properties.append((key: name, value: required.contains(name) ? schema : schema.optionalized))
        }
        return properties
    }

    /// The schema written under `properties`. Optionality is carried by the
    /// `required` list instead.
    var propertySchema: JSONSchema {
        switch self {
        case .annotated(let schema, let annotations): .annotated(schema.propertySchema, annotations)
        default: if case .optional(let wrapped) = flattened { wrapped } else { self }
        }
    }
}
