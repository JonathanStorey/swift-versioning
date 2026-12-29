import Foundation

extension JSONSchema {
    /// Describes `type` by running its `init(from:)` against a decoder that
    /// records what it asks for instead of reading data.
    ///
    /// Keys, nesting and optionality come from the type's own `Decodable`
    /// conformance, so custom `CodingKeys` are respected and the schema
    /// matches what `JSONDecoder` accepts. `decodeIfPresent` records an
    /// optional property.
    ///
    /// The schema describes what a default `JSONEncoder()` writes, so a type
    /// has exactly one schema. Encoder strategies such as
    /// `.convertToSnakeCase` or `.iso8601` are not reflected. Declare wire
    /// names with `CodingKeys` instead, which the schema respects.
    ///
    /// - `Date`, `Decimal` and `Float` record `.number`, and `URL`, `Data` and `UUID`
    ///   record `.string`, each with a ``Format``, matching `JSONEncoder`'s
    ///   default strategies. `URLComponents` records the object it writes.
    /// - A fixed-width integer narrower than 64 bits records its bounds, and
    ///   an unsigned one records a minimum of 0.
    /// - A `Set` records ``set(_:)``, and a `Dictionary` keyed by `String`,
    ///   `Int` or another `CodingKeyRepresentable` type, which `JSONEncoder`
    ///   writes as an object, records ``dictionary(_:keys:)``. A `Dictionary`
    ///   with any other key, such as a `UUID`, which `JSONEncoder` writes as
    ///   a flat array of keys and values, records ``keyValuePairs(_:keys:)``.
    /// - A type that holds itself through an `Optional`, `Array`, `Set` or
    ///   `Dictionary`, such as a tree node's children, records a
    ///   ``reference(_:)`` to itself there.
    /// - A ``JSONAnnotatable`` type, such as a property wrapper, records its
    ///   annotations with ``annotated(_:_:)``. Stacked wrappers combine as
    ///   `Set(combining:)` describes, and an invalid combination throws.
    /// - A type whose `init(from:)` reads nothing records ``any``, since it
    ///   decodes from any value. Annotated, it records only its annotations,
    ///   such as `{"x-flag": true}`.
    /// - A `CaseIterable` raw-value enum records its raw values as the only
    ///   allowed values, for example `.string(cases: ["red", "green"])`.
    /// - An array decoded by position, such as `CGPoint`'s `[x, y]`, records
    ///   ``tuple(_:)``.
    /// - A type the placeholders cannot build, such as one that rejects an
    ///   empty string, is built from its ``JSONDefaultable/defaultValue``. A
    ///   raw-value type records its raw type, and any other records ``any``,
    ///   since its shape cannot be read.
    /// - Throws `DecodingError.dataCorrupted` for what `JSONSchema` cannot
    ///   describe: a type that holds itself other than through an `Optional`,
    ///   `Array`, `Set` or `Dictionary`, a type the placeholders cannot build
    ///   that is not `JSONDefaultable`, a raw-value enum that does not list
    ///   its cases with `CaseIterable`, and an enum with associated values,
    ///   even when it is `JSONDefaultable`, since its schema would accept
    ///   values it does not decode. An error the type throws itself is wrapped as the
    ///   `underlyingError` of a `.dataCorrupted`, so every failure is a
    ///   `DecodingError`.
    public init<T: Decodable>(for type: T.Type) throws {
        let recorder = SchemaRecorder(codingPath: [], context: SchemaRecorder.Context())
        _ = try recorder.decode(type)
        self = try recorder.schema()
    }

    /// Describes `type` as `init(for:)` does, along with the path of each
    /// `Codable` ``Mergeable`` value in it, so a merge of its JSON can let
    /// those values merge by their own rules.
    ///
    /// It also finds where each `Identifiable` value encodes its `id`, so
    /// identified elements can be matched by it.
    static func recording<T: Decodable>(_ type: T.Type) throws -> (
        schema: JSONSchema,
        mergeables: [JSONRepresentation.Path: any (Mergeable & Codable).Type],
        identifiers: [JSONRepresentation.Path: JSONRepresentation.Path]
    ) {
        let context = SchemaRecorder.Context()
        context.recordsIdentifiers = true
        let recorder = SchemaRecorder(codingPath: [], context: context)
        _ = try recorder.decode(type)
        return (try recorder.schema(), context.mergeables, context.identifiers)
    }

    /// Decodes `type` as `init(for:)` does and returns the placeholder value,
    /// with the coding path of each value in it that can be told apart.
    ///
    /// Reading a key path on the placeholder and looking up what it returns
    /// finds the coding path the property is decoded from, without runtime
    /// names, so custom `CodingKeys` are respected:
    ///
    /// ```swift
    /// let recorded = try JSONSchema.placeholder(for: Note.self)
    /// recorded.scalars[try JSONRepresentation(recorded.value.address.city)]   // $.address.city
    /// recorded.flags.first { $0.value.isPinned }?.path                         // $.isPinned
    /// ```
    ///
    /// - Each `String`, number, `Date`, `Decimal`, `UUID`, `URL` and `Data` is
    ///   unique, and `scalars` holds its path by its JSON. A `String` is in
    ///   mixed case, such as `"uNIQUE1"`, so changing its case changes it. An array's element
    ///   is at index 0, so the path's `description` reads like `$.stops[0].city`,
    ///   and a dictionary holds one value, at key `"*"`.
    ///   A fixed-width integer too narrow for its unique number is not listed.
    /// - A `Bool` or a `CaseIterable` enum has too few values to be unique, so
    ///   every `Bool` in `value` is `false` and every enum its first case.
    ///   Instead, `flags` holds a copy for each in which only it changes, to
    ///   `true` or to the second case, with its path. A key path that reads a
    ///   different value on a copy than on `value` finds that copy's path.
    ///   No unique number or string equals a case's raw value, so an enum's
    ///   case is never read as some other value's placeholder.
    /// - A value that rejects its unique placeholder, such as a raw-value enum
    ///   or a type that validates its text, is decoded again with the plain
    ///   placeholders `init(for:)` uses, so nothing inside it is listed.
    /// - Each ``Markable`` value is given its own marker, and `markers` holds
    ///   its coding path by its marker.
    public static func placeholder<T: Decodable>(for type: T.Type) throws -> (value: T, markers: [UUID: [String]], scalars: [JSONRepresentation: JSONRepresentation.Path], flags: [(path: JSONRepresentation.Path, value: T)]) {
        func record(flipping flag: JSONRepresentation.Path?, avoiding avoided: Set<JSONRepresentation>) throws -> (value: T, context: SchemaRecorder.Context) {
            let context = SchemaRecorder.Context()
            context.usesUniqueScalars = true
            context.flipped = flag
            context.avoided = avoided
            return (try SchemaRecorder(codingPath: [], context: context).decode(type), context)
        }
        var (value, context) = try record(flipping: nil, avoiding: [])
        // A unique value that equals a case's raw value, such as an `id` of 1 beside an enum whose first case is 1,
        // would find that value's path for the enum. The raw values are known only once their enums are decoded, so
        // the values are handed out again, skipping them.
        if context.scalars.keys.contains(where: context.caseValues.contains) {
            (value, context) = try record(flipping: nil, avoiding: context.caseValues)
        }
        let flags = try context.flags.map { path in (path: path, value: try record(flipping: path, avoiding: context.avoided).value) }
        return (value, context.markers, context.scalars, flags)
    }

    /// A value that ``placeholder(for:)`` gives a unique marker.
    public protocol Markable {
        /// Stores `marker` so it can be read back from the placeholder.
        mutating func mark(_ marker: UUID)
    }
}

private extension Identifiable where Self: Decodable {
    /// The path of `id` inside this type's JSON, found by decoding a
    /// placeholder whose scalars are unique, or `nil` when `id` is not one of them.
    static func idPath() -> JSONRepresentation.Path? {
        guard let recorded = try? JSONSchema.placeholder(for: Self.self),
              let id = recorded.value.id as? any Encodable,
              let json = try? JSONRepresentation(id) else { return nil }
        return recorded.scalars[json]
    }
}

// MARK: - Recorder

/// A `Decoder` that records the schema of one value position. Containers
/// create child recorders for properties and array elements, and
/// `schema()` assembles the tree once decoding finishes.
private final class SchemaRecorder: Decoder {
    final class Context {
        /// Types being recorded on the current path, to detect recursion.
        var visiting: Set<ObjectIdentifier> = []
        /// The coding path of each marker handed to a ``JSONSchema/Markable``
        /// value, so a key path read from the placeholder finds its coding path.
        var markers: [UUID: [String]] = [:]
        /// Whether each scalar gets a unique placeholder, for ``JSONSchema/placeholder(for:)``.
        var usesUniqueScalars = false
        /// The last number handed out for a unique scalar.
        var uniqueCount = 0
        /// The raw value of every case of each `CaseIterable` raw-value enum decoded, by its JSON.
        var caseValues: Set<JSONRepresentation> = []
        /// Values a unique scalar must not take, the `caseValues` of an earlier recording.
        var avoided: Set<JSONRepresentation> = []
        /// The path of each unique scalar, by its JSON.
        var scalars: [JSONRepresentation: JSONRepresentation.Path] = [:]
        /// The path of each `Bool` and enum with more than one case, in the order they are decoded.
        var flags: [JSONRepresentation.Path] = []
        /// The path of the one `Bool` decoded as `true`, or enum decoded as its second case.
        var flipped: JSONRepresentation.Path?
        /// The path of each `Codable` ``Mergeable`` value, with its type. An array's
        /// element is at index 0 and a dictionary's value at key `"*"`.
        var mergeables: [JSONRepresentation.Path: any (Mergeable & Codable).Type] = [:]
        /// Whether to find where each `Identifiable` value encodes its `id`.
        var recordsIdentifiers = false
        /// The path of each `Identifiable` value, with the path of its `id` inside it.
        var identifiers: [JSONRepresentation.Path: JSONRepresentation.Path] = [:]
    }

    enum Kind {
        case unknown
        case scalar(JSONSchema)
        case object([(key: String, recorder: SchemaRecorder)], readsAllKeys: Bool)
        case array(SchemaRecorder?)
        /// An array decoded by position, one recorder for each.
        case tuple([SchemaRecorder])
        case dictionary(SchemaRecorder, keys: JSONSchema)
        /// A dictionary written as a flat array of keys and values.
        case keyValuePairs(keys: SchemaRecorder, values: SchemaRecorder)
        case reference(String)
    }

    let codingPath: [any CodingKey]
    let context: Context
    var userInfo: [CodingUserInfoKey: Any] { [:] }
    var kind: Kind = .unknown
    var isOptional = false
    /// Whether the array's elements are unique, as a `Set`'s are.
    var isUnique = false
    /// Keys checked with `contains(_:)`. A type that checks for a key before
    /// decoding it treats the key as optional.
    var checkedKeys: Set<String> = []
    /// The name of the type recorded as an object here.
    var title: String?
    /// The annotations of every ``JSONAnnotatable`` type recorded here,
    /// combined when the schema is built.
    var annotations: [JSONAnnotation] = []

    init(codingPath: [any CodingKey], context: Context) {
        self.codingPath = codingPath
        self.context = context
    }

    func container<Key: CodingKey>(keyedBy type: Key.Type) throws -> KeyedDecodingContainer<Key> {
        try beginObject()
        return KeyedDecodingContainer(KeyedRecorder<Key>(recorder: self))
    }

    func unkeyedContainer() throws -> any UnkeyedDecodingContainer {
        try beginArray()
        return UnkeyedRecorder(recorder: self)
    }

    func singleValueContainer() throws -> any SingleValueDecodingContainer {
        SingleValueRecorder(recorder: self)
    }
}

extension SchemaRecorder {
    func decode<T: Decodable>(_ type: T.Type) throws -> T {
        let path = codingPath.map(\.stringValue)
        if let value = try foundationPlaceholder(type) { return value }
        if let empty = try referencing(type) { return empty }
        if let dictionary = type as? any KeyedDictionary.Type {
            let element = try values(keys: dictionary.keySchema).decode(dictionary.valueType)
            // A placeholder with unique values holds its one value at `"*"`, where its path says it is, which only a
            // `String` key can name.
            let filled = context.usesUniqueScalars ? dictionary.init(placeholder: element) ?? dictionary.init() : dictionary.init()
            guard let value = filled as? T else { preconditionFailure("\(T.self) is the dictionary type") }
            return value
        }
        if let dictionary = type as? any PairedDictionary.Type {
            // A key, then its value, as the first two elements of the flat array.
            let (keys, values) = try pairs()
            let key = try keys.decode(dictionary.pairedKeyType)
            let element = try values.decode(dictionary.pairedValueType)
            let filled = context.usesUniqueScalars ? dictionary.init(key: key, value: element) : dictionary.init()
            guard let value = filled as? T else { preconditionFailure("\(T.self) is the dictionary type") }
            return value
        }

        let id = ObjectIdentifier(type)
        guard context.visiting.insert(id).inserted else {
            throw unsupported("\(T.self) contains itself other than through an Optional, Array, Set or Dictionary, so no value of it can be finite.")
        }
        defer { context.visiting.remove(id) }

        let value: T
        do {
            value = try construct(type)
        } catch where context.usesUniqueScalars {
            // A type that rejects a unique placeholder gets the plain ones.
            context.usesUniqueScalars = false
            defer { context.usesUniqueScalars = true }
            value = try construct(type)
        }
        // A raw-value enum is a closed set of values, which only `CaseIterable` lists.
        if type is any RawRepresentable.Type, !(type is any CaseIterable.Type), Mirror(reflecting: value).displayStyle == .enum {
            throw unsupported("\(T.self) is a raw-value enum that does not list its cases, so its schema would accept any raw value. Conform it to CaseIterable.")
        }
        // A type that read its keys at runtime has no shape to describe, and its default says it may be anything.
        if case .object(_, readsAllKeys: true) = kind, type is any JSONDefaultable.Type { forgetContents() }
        recordCases(of: type)
        if let rawValues = rawValues(of: type) {
            for rawValue in rawValues {
                if let encodable = rawValue as? any Encodable, let json = try? JSONRepresentation(encodable) { context.caseValues.insert(json) }
            }
        }
        // The innermost type names an object first, so an `Optional` around it keeps its name.
        if case .object = kind, title == nil { title = String(describing: type) }
        if let mergeable = type as? any (Mergeable & Codable).Type {
            context.mergeables[self.path] = mergeable
        }
        if let annotatable = type as? any JSONAnnotatable.Type {
            annotations += annotatable.annotations
        }
        if context.recordsIdentifiers, let identifiable = type as? any (Identifiable & Decodable).Type,
           let idPath = identifiable.idPath() {
            context.identifiers[self.path] = idPath
        }
        if case .array = kind, type is any SetAlgebra.Type {
            isUnique = true
        }
        // A markable value gets a unique marker, so a key path can find it.
        if let markable = value as? any JSONSchema.Markable {
            let marker = UUID()
            context.markers[marker] = path
            return markable.marked(marker) as? T ?? value
        }
        return value
    }

    /// Runs `type`'s own `init(from:)` against this recorder.
    ///
    /// A type that cannot be built from the placeholders, such as a raw-value enum whose empty raw value is not a case,
    /// is built another way: a `CaseIterable`
    /// raw-value enum from its first case, and a ``JSONDefaultable`` type from its `defaultValue`. A raw-value type
    /// keeps the raw type it recorded, and any other type records ``JSONSchema/any``, since its shape cannot be read.
    func construct<T: Decodable>(_ type: T.Type) throws -> T {
        do {
            return try T(from: self)
        } catch {
            // A raw-value enum records its raw type, then rejects the placeholder. A CaseIterable enum supplies a real
            // case instead.
            if case .scalar = kind, let cases = cases(of: type), let first = cases.first {
                // Like a `Bool`, an enum's case is told apart by a copy in which only it changes.
                guard cases.count > 1 else { return first }
                if !context.flags.contains(path) { context.flags.append(path) }
                return path == context.flipped ? cases[1] : first
            }
            // A unique placeholder may be what was rejected, so the plain ones are tried before the default.
            if !context.usesUniqueScalars, let defaultValue = (type as? any JSONDefaultable.Type)?.defaultValue as? T {
                if case .scalar = kind { return defaultValue }
                // An enum's default would make its schema any value, though it decodes only its cases.
                if Mirror(reflecting: defaultValue).displayStyle == .enum {
                    throw unsupported(Self.listCases(of: T.self))
                }
                forgetContents()
                return defaultValue
            }
            if case .scalar = kind {
                throw unsupported("\(T.self) rejected the recorder's placeholder value (an empty string, zero or false). A raw-value enum can conform to CaseIterable to supply a real case, and any type to JSONDefaultable to supply its default.")
            }
            if case .object(_, readsAllKeys: true) = kind {
                throw unsupported("\(Self.listCases(of: T.self)) A type that is not an enum can conform to JSONDefaultable, whose default stands in for any value.")
            }
            // Every failure is a `DecodingError`, as with `JSONDecoder`.
            throw error as? DecodingError ?? .dataCorrupted(.init(codingPath: codingPath, debugDescription: "\(T.self) threw an error while being recorded.", underlyingError: error))
        }
    }

    /// The error message for an enum that reads its case at runtime.
    static func listCases(of type: Any.Type) -> String {
        "\(type) reads its keys at runtime, as an enum with associated values does. JSONSchema describes only raw-value enums that conform to CaseIterable, so their schema lists every case."
    }

    /// Forgets what this position recorded on its way to failing, and what was found inside it, so it records
    /// ``JSONSchema/any``.
    func forgetContents() {
        kind = .unknown
        checkedKeys = []
        title = nil
        let inside: (JSONRepresentation.Path) -> Bool = { [path] in $0.count > path.count && $0.starts(with: path) }
        context.mergeables = context.mergeables.filter { !inside($0.key) }
        context.identifiers = context.identifiers.filter { !inside($0.key) }
        context.flags.removeAll(where: inside)
    }

    /// Narrows a recorded `.string()` or `.integer()` to the raw values of a
    /// `CaseIterable` raw-value enum.
    func recordCases<T>(of type: T.Type) {
        guard case .scalar(let schema) = kind, let rawValues = rawValues(of: type) else { return }
        switch schema {
        case .string(nil, nil, _):
            let strings = rawValues.compactMap { $0 as? String }
            if strings.count == rawValues.count {
                kind = .scalar(.string(cases: Set(strings), title: String(describing: type)))
            }
        case .integer(nil, _, _, _):
            let integers = rawValues.compactMap { ($0 as? any BinaryInteger).flatMap { Int64(exactly: $0) } }
            if integers.count == rawValues.count {
                kind = .scalar(.integer(cases: Set(integers), title: String(describing: type)))
            }
        default:
            break
        }
    }

    func scalar<T>(_ schema: JSONSchema, _ placeholder: T) throws -> T {
        switch kind {
        case .unknown:
            kind = .scalar(schema)
        case .scalar(let existing) where existing == schema:
            break
        default:
            throw unsupported("The value was decoded as more than one kind.")
        }
        guard context.usesUniqueScalars else { return placeholder }
        if placeholder is Bool {
            if !context.flags.contains(path) { context.flags.append(path) }
            return (path == context.flipped) as? T ?? placeholder
        }
        // A value that an enum's case takes is skipped, so the enum is never read as this value.
        while true {
            guard let unique = unique(like: placeholder), let encodable = unique as? any Encodable,
                  let json = try? JSONRepresentation(encodable) else { return placeholder }
            if !context.avoided.contains(json) {
                context.scalars[json] = path
                return unique
            }
        }
    }

    /// This value's coding path as a ``JSONRepresentation/Path``.
    var path: JSONRepresentation.Path {
        JSONRepresentation.Path(codingPath.map { $0 as? JSONRepresentation.Path.Segment ?? .key($0.stringValue) })
    }

    /// A value of `placeholder`'s type made from the next unique number, or `nil` for a type
    /// with too few values.
    func unique<T>(like placeholder: T) -> T? {
        context.uniqueCount += 1
        let number = context.uniqueCount
        let value: Any? = switch placeholder {
        case is String: "uNIQUE\(number)"  // Mixed case, so a computed `uppercased()` or `lowercased()` changes it.
        case is Double: Double(number)
        case is Float: Float(number)
        case let integer as any FixedWidthInteger: integer.exactly(number)
        case is Date: Date(timeIntervalSinceReferenceDate: Double(number))
        case is Decimal: Decimal(number)
        case is UUID: UUID(uuidString: String(format: "00000000-0000-7000-8000-%012X", number))  // version 7 at 1970, so `Timestamp` accepts it
        case is URL: URL(fileURLWithPath: "/\(number)")
        case is Data: Data(String(number).utf8)
        default: nil
        }
        return value as? T
    }

    func child(for key: any CodingKey) throws -> SchemaRecorder {
        try beginObject()
        guard case .object(var properties, let readsAllKeys) = kind else { preconditionFailure("beginObject() sets .object") }
        if let existing = properties.first(where: { $0.key == key.stringValue }) {
            return existing.recorder
        }
        let child = SchemaRecorder(codingPath: codingPath + [key], context: context)
        properties.append((key: key.stringValue, recorder: child))
        kind = .object(properties, readsAllKeys: readsAllKeys)
        return child
    }

    func element() throws -> SchemaRecorder {
        try element(at: 0)
    }

    /// The recorder for the element at `index`. An array has one element type, at index 0, so decoding a second
    /// element without checking `isAtEnd` makes it a tuple read by position, as `CGPoint` reads `[x, y]`.
    func element(at index: Int) throws -> SchemaRecorder {
        try beginArray()
        var elements: [SchemaRecorder] = switch kind {
        case .array(let element?): [element]
        case .tuple(let elements): elements
        default: []
        }
        while elements.count <= index {
            elements.append(SchemaRecorder(codingPath: codingPath + [JSONRepresentation.Path.Segment.index(elements.count)], context: context))
        }
        if case .tuple = kind {
            kind = .tuple(elements)
        } else {
            kind = elements.count == 1 ? .array(elements[0]) : .tuple(elements)
        }
        return elements[index]
    }

    /// The recorder for the values of a dictionary whose keys have the
    /// schema `keys`. Its path ends in `"*"`.
    func values(keys: JSONSchema) throws -> SchemaRecorder {
        switch kind {
        case .unknown:
            let values = SchemaRecorder(codingPath: codingPath + [JSONRepresentation.Path.Segment.key("*")], context: context)
            kind = .dictionary(values, keys: keys)
            return values
        case .dictionary(let values, let recorded) where recorded == keys:
            return values
        default:
            throw unsupported("The value was decoded as more than one kind.")
        }
    }

    /// The recorders for the keys and values of a dictionary written as a flat array, at the first two positions.
    func pairs() throws -> (keys: SchemaRecorder, values: SchemaRecorder) {
        switch kind {
        case .unknown:
            let keys = SchemaRecorder(codingPath: codingPath + [JSONRepresentation.Path.Segment.index(0)], context: context)
            let values = SchemaRecorder(codingPath: codingPath + [JSONRepresentation.Path.Segment.index(1)], context: context)
            kind = .keyValuePairs(keys: keys, values: values)
            return (keys, values)
        case .keyValuePairs(let keys, let values):
            return (keys, values)
        default:
            throw unsupported("The value was decoded as more than one kind.")
        }
    }

    func readAllKeys() {
        if case .object(let properties, _) = kind {
            kind = .object(properties, readsAllKeys: true)
        }
    }

    func schema() throws -> JSONSchema {
        let base: JSONSchema
        switch kind {
        case .unknown:
            // A type that reads nothing decodes from any value.
            base = .any
        case .scalar(let schema):
            base = schema
        case .object(let properties, let readsAllKeys):
            guard !readsAllKeys else {
                throw unsupported("The keys are read at runtime. JSONSchema describes a Dictionary keyed by String, Int or another CodingKeyRepresentable type, and a JSONDefaultable type as any value, but not other types that read their keys at runtime.")
            }
            base = .object(try properties.map { property in
                let schema = try property.recorder.schema()
                let isChecked = checkedKeys.contains(property.key) && !schema.isOptional
                return (key: property.key, value: isChecked ? schema.optionalized : schema)
            }, title: title)
        case .array(let element):
            guard let element else { throw unsupported("No array element was decoded.") }
            base = isUnique ? .set(try element.schema()) : .array(try element.schema())
        case .tuple(let elements):
            base = .tuple(try elements.map { try $0.schema() })
        case .dictionary(let values, let keys):
            base = .dictionary(try values.schema(), keys: keys)
        case .keyValuePairs(let keys, let values):
            base = .keyValuePairs(try values.schema(), keys: try keys.schema())
        case .reference(let anchor):
            base = .reference(anchor)
        }
        let schema = isOptional ? JSONSchema.optional(base) : base
        guard !annotations.isEmpty else { return schema }
        do {
            return .annotated(schema, try Set(combining: annotations))
        } catch DecodingError.dataCorrupted(let context) {
            throw unsupported(context.debugDescription)
        }
    }

    func unsupported(_ message: String) -> DecodingError {
        .dataCorrupted(.init(codingPath: codingPath, debugDescription: message))
    }
}

private extension SchemaRecorder {
    func beginObject() throws {
        switch kind {
        case .unknown: kind = .object([], readsAllKeys: false)
        case .object: break
        default: throw unsupported("The value was decoded as more than one kind.")
        }
    }

    func beginArray() throws {
        switch kind {
        case .unknown: kind = .array(nil)
        case .array, .tuple: break
        default: throw unsupported("The value was decoded as more than one kind.")
        }
    }

    /// Foundation types whose own `Decodable` conformance does not match
    /// what `JSONEncoder` writes by default, or rejects a placeholder value.
    func foundationPlaceholder<T>(_ type: T.Type) throws -> T? {
        switch type {
        case is Date.Type: return try scalar(.number(format: .date), Date(timeIntervalSinceReferenceDate: 0) as? T)
        case is Decimal.Type: return try scalar(.number(format: .decimal), Decimal() as? T)
        case is URL.Type: return try scalar(.string(format: .uriReference), URL(fileURLWithPath: "/") as? T)
        case is Data.Type: return try scalar(.string(format: .base64), Data() as? T)
        case is UUID.Type: return try scalar(.string(format: .uuid), UUID.timestamp as? T)  // version 7, so `Timestamp` accepts it
        case is URLComponents.Type:
            // Its own decoding traps, rather than throws, on a scheme that is empty or not a valid one, so its fields are
            // recorded here, in the order it writes them. The placeholder has no scheme, as a reader that changes the
            // placeholder's text to see what follows would make it one that traps.
            func field<Value: Equatable>(_ key: String, _ schema: JSONSchema, _ empty: Value) throws -> Value? {
                let field = try child(for: JSONRepresentation.Path.Segment.key(key))
                field.isOptional = true
                let value = try field.scalar(schema, empty)
                return value == empty ? nil : value
            }
            title = "\(type)"
            var components = URLComponents()
            let scheme = try child(for: JSONRepresentation.Path.Segment.key("scheme"))
            scheme.kind = .scalar(.string())
            scheme.isOptional = true
            components.user = try field("user", .string(), "")
            components.password = try field("password", .string(), "")
            components.host = try field("host", .string(), "")
            components.port = try field("port", .integer(for: Int.self), 0)
            components.path = try child(for: JSONRepresentation.Path.Segment.key("path")).scalar(.string(), "")
            components.query = try field("query", .string(), "")
            components.fragment = try field("fragment", .string(), "")
            return components as? T
        default: return nil
        }
    }
}

extension SchemaRecorder {
    /// An empty value of `type` when it holds a type already being recorded
    /// on this path, such as `[Node]` inside `Node`, with a reference to that
    /// type recorded in its place.
    func referencing<T>(_ type: T.Type) throws -> T? {
        guard let container = type as? any Holder.Type,
              context.visiting.contains(ObjectIdentifier(container.heldType))
        else { return nil }
        let reference = SchemaRecorder.Kind.reference(JSONSchema.anchor(String(describing: container.heldType)))
        switch container.shape {
        case .optional:
            isOptional = true
            kind = reference
        case .array, .set:
            try element().kind = reference
            isUnique = container.shape == .set
        case .dictionary(let keys):
            try values(keys: keys).kind = reference
        }
        return container.empty as? T
    }
}

/// A type that holds values of another type and can be empty, so a type
/// can hold itself through it.
private protocol Holder {
    static var heldType: Any.Type { get }
    static var shape: HolderShape { get }
    static var empty: Self { get }
}

private enum HolderShape: Equatable { case optional, array, set, dictionary(keys: JSONSchema) }

extension Optional: Holder {
    static var heldType: Any.Type { Wrapped.self }
    fileprivate static var shape: HolderShape { .optional }
    static var empty: Self { nil }
}

extension Array: Holder {
    static var heldType: Any.Type { Element.self }
    fileprivate static var shape: HolderShape { .array }
    static var empty: Self { [] }
}

extension Set: Holder {
    static var heldType: Any.Type { Element.self }
    fileprivate static var shape: HolderShape { .set }
    static var empty: Self { [] }
}

extension Dictionary: Holder where Key: CodingKeyRepresentable {
    static var heldType: Any.Type { Value.self }
    fileprivate static var shape: HolderShape { .dictionary(keys: keySchema) }
    static var empty: Self { [:] }
}

/// A dictionary keyed by `String`, `Int` or another `CodingKeyRepresentable`
/// type, which `JSONEncoder` writes as an object with any keys.
private protocol KeyedDictionary {
    static var keySchema: JSONSchema { get }
    static var valueType: any Decodable.Type { get }
    init()
    /// The dictionary holding `value` at `"*"`, or `nil` when its key cannot
    /// be `"*"`, such as an `Int`.
    init?(placeholder value: Any)
}

extension Dictionary where Key: CodingKeyRepresentable {
    /// The schema of the text `JSONEncoder` writes for each key: any text for
    /// a `String`, a whole number for an `Int`, and the raw values of a
    /// raw-value enum, listed when it is `CaseIterable`, as its default
    /// `CodingKeyRepresentable` conformance reads them. Any other key type
    /// reads its key in `init?(codingKey:)`, which only running it can
    /// check, so it accepts any text.
    fileprivate static var keySchema: JSONSchema {
        if Key.self == Int.self { return .integer() }
        return (Key.self as? any RawRepresentable.Type)?.keySchema ?? .string()
    }
}

private extension RawRepresentable {
    /// The key schema of a `String` or `Int` raw-value type, with its raw
    /// values as cases when it is `CaseIterable`, or `nil` for any other raw
    /// type.
    static var keySchema: JSONSchema? {
        let title = String(describing: Self.self)
        let values: [Any]? = rawValues(of: Self.self)
        switch RawValue.self {
        case is String.Type: return .string(cases: values.map { Set($0.compactMap { $0 as? String }) }, title: title)
        case is Int.Type: return .integer(cases: values.map { Set($0.compactMap { ($0 as? Int).map { Int64($0) } }) }, title: title)
        default: return nil
        }
    }
}

/// A `Dictionary` whose keys are not `CodingKeyRepresentable`, which
/// `JSONEncoder` writes as a flat array of keys and values. A dictionary
/// that is also ``KeyedDictionary`` is recorded as that first.
private protocol PairedDictionary {
    static var pairedKeyType: any Decodable.Type { get }
    static var pairedValueType: any Decodable.Type { get }
    init()
    /// The dictionary holding `value` at `key`.
    init(key: Any, value: Any)
}

extension Dictionary: PairedDictionary where Key: Decodable, Value: Decodable {
    static var pairedKeyType: any Decodable.Type { Key.self }
    static var pairedValueType: any Decodable.Type { Value.self }

    init(key: Any, value: Any) {
        self = [key as! Key: value as! Value]
    }
}

extension Dictionary: KeyedDictionary where Key: CodingKeyRepresentable, Value: Decodable {
    static var valueType: any Decodable.Type { Value.self }

    init?(placeholder value: Any) {
        guard let key = Key(codingKey: JSONRepresentation.Path.Segment.key("*")) else { return nil }
        self = [key: value as! Value]
    }
}

private extension JSONSchema {
    /// The schema of a fixed-width integer. `Int` and `UInt` follow `Int64`
    /// and `UInt64` on every platform, so a schema does not depend on where
    /// it was made, and 64-bit types have no upper bound.
    static func integer<T: FixedWidthInteger>(for type: T.Type) -> JSONSchema {
        guard T.bitWidth < 64, T.self != Int.self, T.self != UInt.self else {
            return .integer(minimum: T.isSigned ? nil : 0)
        }
        return .integer(minimum: Int64(T.min), maximum: Int64(T.max))
    }
}

/// The first two cases of a `CaseIterable` type, or `nil` for any other type.
private func cases<T>(of type: T.Type) -> [T]? {
    guard let caseIterable = type as? any CaseIterable.Type else { return nil }
    return cases(in: caseIterable) as? [T]
}

private func cases<C: CaseIterable>(in type: C.Type) -> [C] {
    Array(type.allCases.prefix(2))
}

private func rawValues<T>(of type: T.Type) -> [Any]? {
    guard let enumType = type as? any (CaseIterable & RawRepresentable).Type else { return nil }
    return rawValues(in: enumType)
}

private func rawValues<C: CaseIterable & RawRepresentable>(in type: C.Type) -> [Any] {
    type.allCases.map { $0.rawValue }
}

// MARK: - Containers

private struct KeyedRecorder<Key: CodingKey>: KeyedDecodingContainerProtocol {
    let recorder: SchemaRecorder

    var codingPath: [any CodingKey] { recorder.codingPath }

    var allKeys: [Key] {
        recorder.readAllKeys()
        return []
    }

    /// Reports every key as present so its type is still recorded, and
    /// remembers the check so the property is recorded as optional.
    func contains(_ key: Key) -> Bool {
        recorder.checkedKeys.insert(key.stringValue)
        return true
    }

    /// Called by `decodeIfPresent` before it decodes. Marks the property
    /// optional and reports a value so the wrapped type is still recorded.
    func decodeNil(forKey key: Key) throws -> Bool {
        try recorder.child(for: key).isOptional = true
        return false
    }

    func decode(_ type: Bool.Type, forKey key: Key) throws -> Bool { try recorder.child(for: key).scalar(.boolean, false) }
    func decode(_ type: String.Type, forKey key: Key) throws -> String { try recorder.child(for: key).scalar(.string(), "") }
    func decode(_ type: Double.Type, forKey key: Key) throws -> Double { try recorder.child(for: key).scalar(.number(), 0) }
    func decode(_ type: Float.Type, forKey key: Key) throws -> Float { try recorder.child(for: key).scalar(.number(format: .float), 0) }
    func decode(_ type: Int.Type, forKey key: Key) throws -> Int { try recorder.child(for: key).scalar(.integer(for: type), 0) }
    func decode(_ type: Int8.Type, forKey key: Key) throws -> Int8 { try recorder.child(for: key).scalar(.integer(for: type), 0) }
    func decode(_ type: Int16.Type, forKey key: Key) throws -> Int16 { try recorder.child(for: key).scalar(.integer(for: type), 0) }
    func decode(_ type: Int32.Type, forKey key: Key) throws -> Int32 { try recorder.child(for: key).scalar(.integer(for: type), 0) }
    func decode(_ type: Int64.Type, forKey key: Key) throws -> Int64 { try recorder.child(for: key).scalar(.integer(for: type), 0) }
    func decode(_ type: UInt.Type, forKey key: Key) throws -> UInt { try recorder.child(for: key).scalar(.integer(for: type), 0) }
    func decode(_ type: UInt8.Type, forKey key: Key) throws -> UInt8 { try recorder.child(for: key).scalar(.integer(for: type), 0) }
    func decode(_ type: UInt16.Type, forKey key: Key) throws -> UInt16 { try recorder.child(for: key).scalar(.integer(for: type), 0) }
    func decode(_ type: UInt32.Type, forKey key: Key) throws -> UInt32 { try recorder.child(for: key).scalar(.integer(for: type), 0) }
    func decode(_ type: UInt64.Type, forKey key: Key) throws -> UInt64 { try recorder.child(for: key).scalar(.integer(for: type), 0) }

    func decode<T: Decodable>(_ type: T.Type, forKey key: Key) throws -> T {
        try recorder.child(for: key).decode(type)
    }

    /// Records the property as an optional `T`, so a type that holds itself
    /// here records a reference instead.
    func decodeIfPresent<T: Decodable>(_ type: T.Type, forKey key: Key) throws -> T? {
        try recorder.child(for: key).decode(T?.self)
    }

    func nestedContainer<NestedKey: CodingKey>(keyedBy type: NestedKey.Type, forKey key: Key) throws -> KeyedDecodingContainer<NestedKey> {
        try recorder.child(for: key).container(keyedBy: type)
    }

    func nestedUnkeyedContainer(forKey key: Key) throws -> any UnkeyedDecodingContainer {
        try recorder.child(for: key).unkeyedContainer()
    }

    func superDecoder() throws -> any Decoder {
        try recorder.child(for: JSONRepresentation.Path.Segment.key("super"))
    }

    func superDecoder(forKey key: Key) throws -> any Decoder {
        try recorder.child(for: key)
    }
}

/// Reports exactly one element, so `Array` and `Set` decode one element and
/// its type is recorded. A second positional decode is unsupported.
private struct UnkeyedRecorder: UnkeyedDecodingContainer {
    let recorder: SchemaRecorder
    private(set) var currentIndex = 0

    var codingPath: [any CodingKey] { recorder.codingPath }
    var count: Int? { nil }
    var isAtEnd: Bool { currentIndex > 0 }

    /// The next element's recorder. After the first, the array is read by position, as a tuple.
    private mutating func nextElement() throws -> SchemaRecorder {
        defer { currentIndex += 1 }
        return try recorder.element(at: currentIndex)
    }

    mutating func decodeNil() throws -> Bool {
        try recorder.element(at: currentIndex).isOptional = true
        return false
    }

    mutating func decode(_ type: Bool.Type) throws -> Bool { try nextElement().scalar(.boolean, false) }
    mutating func decode(_ type: String.Type) throws -> String { try nextElement().scalar(.string(), "") }
    mutating func decode(_ type: Double.Type) throws -> Double { try nextElement().scalar(.number(), 0) }
    mutating func decode(_ type: Float.Type) throws -> Float { try nextElement().scalar(.number(format: .float), 0) }
    mutating func decode(_ type: Int.Type) throws -> Int { try nextElement().scalar(.integer(for: type), 0) }
    mutating func decode(_ type: Int8.Type) throws -> Int8 { try nextElement().scalar(.integer(for: type), 0) }
    mutating func decode(_ type: Int16.Type) throws -> Int16 { try nextElement().scalar(.integer(for: type), 0) }
    mutating func decode(_ type: Int32.Type) throws -> Int32 { try nextElement().scalar(.integer(for: type), 0) }
    mutating func decode(_ type: Int64.Type) throws -> Int64 { try nextElement().scalar(.integer(for: type), 0) }
    mutating func decode(_ type: UInt.Type) throws -> UInt { try nextElement().scalar(.integer(for: type), 0) }
    mutating func decode(_ type: UInt8.Type) throws -> UInt8 { try nextElement().scalar(.integer(for: type), 0) }
    mutating func decode(_ type: UInt16.Type) throws -> UInt16 { try nextElement().scalar(.integer(for: type), 0) }
    mutating func decode(_ type: UInt32.Type) throws -> UInt32 { try nextElement().scalar(.integer(for: type), 0) }
    mutating func decode(_ type: UInt64.Type) throws -> UInt64 { try nextElement().scalar(.integer(for: type), 0) }

    mutating func decode<T: Decodable>(_ type: T.Type) throws -> T {
        try nextElement().decode(type)
    }

    mutating func nestedContainer<NestedKey: CodingKey>(keyedBy type: NestedKey.Type) throws -> KeyedDecodingContainer<NestedKey> {
        try nextElement().container(keyedBy: type)
    }

    mutating func nestedUnkeyedContainer() throws -> any UnkeyedDecodingContainer {
        try nextElement().unkeyedContainer()
    }

    mutating func superDecoder() throws -> any Decoder {
        try nextElement()
    }
}

private struct SingleValueRecorder: SingleValueDecodingContainer {
    let recorder: SchemaRecorder

    var codingPath: [any CodingKey] { recorder.codingPath }

    /// Called by `Optional.init(from:)`. Marks the value optional and reports
    /// a value so the wrapped type is still recorded.
    func decodeNil() -> Bool {
        recorder.isOptional = true
        return false
    }

    func decode(_ type: Bool.Type) throws -> Bool { try recorder.scalar(.boolean, false) }
    func decode(_ type: String.Type) throws -> String { try recorder.scalar(.string(), "") }
    func decode(_ type: Double.Type) throws -> Double { try recorder.scalar(.number(), 0) }
    func decode(_ type: Float.Type) throws -> Float { try recorder.scalar(.number(format: .float), 0) }
    func decode(_ type: Int.Type) throws -> Int { try recorder.scalar(.integer(for: type), 0) }
    func decode(_ type: Int8.Type) throws -> Int8 { try recorder.scalar(.integer(for: type), 0) }
    func decode(_ type: Int16.Type) throws -> Int16 { try recorder.scalar(.integer(for: type), 0) }
    func decode(_ type: Int32.Type) throws -> Int32 { try recorder.scalar(.integer(for: type), 0) }
    func decode(_ type: Int64.Type) throws -> Int64 { try recorder.scalar(.integer(for: type), 0) }
    func decode(_ type: UInt.Type) throws -> UInt { try recorder.scalar(.integer(for: type), 0) }
    func decode(_ type: UInt8.Type) throws -> UInt8 { try recorder.scalar(.integer(for: type), 0) }
    func decode(_ type: UInt16.Type) throws -> UInt16 { try recorder.scalar(.integer(for: type), 0) }
    func decode(_ type: UInt32.Type) throws -> UInt32 { try recorder.scalar(.integer(for: type), 0) }
    func decode(_ type: UInt64.Type) throws -> UInt64 { try recorder.scalar(.integer(for: type), 0) }

    func decode<T: Decodable>(_ type: T.Type) throws -> T {
        try recorder.decode(type)
    }
}

private extension JSONSchema.Markable {
    func marked(_ marker: UUID) -> Self {
        var copy = self
        copy.mark(marker)
        return copy
    }
}

private extension FixedWidthInteger {
    /// `number` as this type, or `nil` when it does not fit.
    func exactly(_ number: Int) -> Self? {
        Self(exactly: number)
    }
}
