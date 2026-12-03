import Foundation

extension JSONSchema {
    /// The value to assume for each schema when a required property is
    /// missing, as a newer type assumes for data that an older one wrote
    /// before the property existed.
    ///
    /// A key matches a property's schema by equality, so titles and
    /// annotations are ignored and everything else counts. `.string()`
    /// matches every `String`, but not a `UUID`, which is
    /// `.string(format: .uuid)`, nor a raw-value enum, whose cases are part of
    /// its schema. `.integer()` matches `Int`, but not `Int8`, which has
    /// bounds, and `.number()` matches `Double`, but not `Date`, which is
    /// `.number(format: .date)`. A schema with no entry has no default, so a
    /// property with it is still required.
    ///
    /// ```swift
    /// let defaults: JSONSchema.Defaults = [.boolean: false, .integer(): 0, .string(): "", .array(.string()): []]
    /// ```
    ///
    /// An optional property never takes one, since it may already be
    /// missing. Each operation that treats a missing required property as an
    /// error has an overload that takes `defaults`:
    /// ``JSONRepresentation/decode(_:defaults:)``,
    /// `JSONDecoder.decode(_:from:defaults:)`, ``contains(_:defaults:)``,
    /// ``isSuperset(of:defaults:)`` and ``JSONRepresentation/init(for:defaults:)``.
    ///
    /// Only a missing property takes a default. A value of the wrong type or
    /// an unknown enum case was written by a type this one cannot read, so it
    /// still fails.
    public typealias Defaults = [JSONSchema: JSONRepresentation]
}

extension Dictionary where Key == JSONSchema, Value == JSONRepresentation {
    /// The value a missing property with `schema` takes: `null` when it is
    /// optional, otherwise its default, or `nil` when it has none.
    func value(forMissing schema: JSONSchema) -> JSONRepresentation? {
        schema.isOptional ? .null : self[schema]
    }
}

extension JSONRepresentation {
    /// A whole value of `schema` built from `defaults`, or `nil` when a
    /// required part has no default.
    ///
    /// A schema with a default takes it. An object without one is built from
    /// its required properties, each the same way, and leaves its optional
    /// properties out, as `JSONEncoder` leaves out `nil`.
    ///
    /// ```swift
    /// let note = try JSONRepresentation(for: JSONSchema(for: Note.self), defaults: defaults)?.decode(Note.self)
    /// ```
    public init?(for schema: JSONSchema, defaults: JSONSchema.Defaults) {
        if let value = defaults.value(forMissing: schema) {
            self = value
            return
        }
        guard case .object(let properties, _) = schema.flattened else { return nil }
        var object: Object = []
        for (key, property) in properties where !property.isOptional {
            guard let value = JSONRepresentation(for: property, defaults: defaults) else { return nil }
            object.append((key: key, value: value))
        }
        self = .object(object)
    }

    /// Decodes `T` as ``decode(_:)`` does, except that a missing required
    /// property takes its default from `defaults`, at any depth.
    ///
    /// A property's schema is `JSONSchema(for:)` of its type. Without a
    /// default it throws the same `keyNotFound` as ``decode(_:)``.
    ///
    /// ```swift
    /// let note = try json.decode(Note.self, defaults: [.boolean: false, .string(): ""])
    /// ```
    public func decode<T: Decodable>(_ type: T.Type = T.self, defaults: JSONSchema.Defaults) throws -> T {
        try DefaultsScope.$defaults.withValue(defaults) { try decode(Defaulted<T>.self).value }
    }
}

extension JSONDecoder {
    /// Decodes `T` from `data` as `decode(_:from:)` does, with this
    /// decoder's strategies and `userInfo`, except that a missing required
    /// property takes its default from `defaults`, at any depth.
    ///
    /// A default is read as ``JSONSchema`` describes it, with
    /// `JSONEncoder`'s default strategies.
    public func decode<T: Decodable>(_ type: T.Type, from data: Data, defaults: JSONSchema.Defaults) throws -> T {
        try DefaultsScope.$defaults.withValue(defaults) { try decode(Defaulted<T>.self, from: data).value }
    }
}

// MARK: - Decoder

/// The defaults for the decode in progress, which `Defaulted` hands to the
/// decoder it wraps, since a `JSONDecoder` the caller owns cannot carry them
/// in its `userInfo` without being changed.
private enum DefaultsScope {
    @TaskLocal static var defaults: JSONSchema.Defaults = [:]
}

/// Hands the decoder `JSONDecoder` made to `Value`, wrapped so that each
/// missing property can take its default.
private struct Defaulted<Value: Decodable>: Decodable {
    let value: Value

    init(from decoder: any Decoder) throws {
        value = try DefaultingDecoder(decoder: decoder, defaults: DefaultsScope.defaults).decode(Value.self)
    }
}

/// Whether `JSONDecoder` reads `type` itself rather than through its
/// `init(from:)`, either because it is a primitive or because its strategies
/// apply, so it holds no properties to fill.
private func isReadDirectly(_ type: Any.Type) -> Bool {
    type is Bool.Type || type is String.Type || type is Double.Type || type is Float.Type || type is any FixedWidthInteger.Type
        || type is Date.Type || type is Data.Type || type is URL.Type || type is Decimal.Type
}

private struct DefaultingDecoder: Decoder {
    let decoder: any Decoder
    let defaults: JSONSchema.Defaults

    var codingPath: [any CodingKey] { decoder.codingPath }
    var userInfo: [CodingUserInfoKey: Any] { decoder.userInfo }

    func container<Key: CodingKey>(keyedBy type: Key.Type) throws -> KeyedDecodingContainer<Key> {
        KeyedDecodingContainer(DefaultingKeyedContainer(container: try decoder.container(keyedBy: type), defaults: defaults))
    }

    func unkeyedContainer() throws -> any UnkeyedDecodingContainer {
        DefaultingUnkeyedContainer(container: try decoder.unkeyedContainer(), defaults: defaults)
    }

    func singleValueContainer() throws -> any SingleValueDecodingContainer {
        DefaultingSingleValueContainer(container: try decoder.singleValueContainer(), decoder: self)
    }

    /// `T` read from this decoder, by `JSONDecoder` when it reads `T`
    /// directly, and otherwise by `T`'s own `init(from:)` through this one.
    func decode<T: Decodable>(_ type: T.Type) throws -> T {
        try isReadDirectly(type) ? decoder.singleValueContainer().decode(type) : T(from: self)
    }
}

/// Reads the keys `JSONDecoder` found, and gives a missing required one its
/// default.
private struct DefaultingKeyedContainer<Key: CodingKey>: KeyedDecodingContainerProtocol {
    let container: KeyedDecodingContainer<Key>
    let defaults: JSONSchema.Defaults

    var codingPath: [any CodingKey] { container.codingPath }
    var allKeys: [Key] { container.allKeys }

    /// The value for `key`, its default when the key is missing, or the
    /// error `JSONDecoder` throws when it has none.
    private func value<T: Decodable>(_ type: T.Type, forKey key: Key) throws -> T {
        guard container.contains(key) else {
            guard let schema = try? JSONSchema(for: type), let fallback = defaults.value(forMissing: schema) else {
                return try container.decode(type, forKey: key)
            }
            // An array holds the default, since a top-level fragment is not decodable everywhere.
            return try JSONRepresentation.array([fallback]).decode([T].self, defaults: defaults)[0]
        }
        guard !isReadDirectly(type) else { return try container.decode(type, forKey: key) }
        return try T(from: DefaultingDecoder(decoder: try container.superDecoder(forKey: key), defaults: defaults))
    }

    func contains(_ key: Key) -> Bool { container.contains(key) }
    func decodeNil(forKey key: Key) throws -> Bool { try container.decodeNil(forKey: key) }
    func decode(_ type: Bool.Type, forKey key: Key) throws -> Bool { try value(type, forKey: key) }
    func decode(_ type: String.Type, forKey key: Key) throws -> String { try value(type, forKey: key) }
    func decode(_ type: Double.Type, forKey key: Key) throws -> Double { try value(type, forKey: key) }
    func decode(_ type: Float.Type, forKey key: Key) throws -> Float { try value(type, forKey: key) }
    func decode(_ type: Int.Type, forKey key: Key) throws -> Int { try value(type, forKey: key) }
    func decode(_ type: Int8.Type, forKey key: Key) throws -> Int8 { try value(type, forKey: key) }
    func decode(_ type: Int16.Type, forKey key: Key) throws -> Int16 { try value(type, forKey: key) }
    func decode(_ type: Int32.Type, forKey key: Key) throws -> Int32 { try value(type, forKey: key) }
    func decode(_ type: Int64.Type, forKey key: Key) throws -> Int64 { try value(type, forKey: key) }
    func decode(_ type: UInt.Type, forKey key: Key) throws -> UInt { try value(type, forKey: key) }
    func decode(_ type: UInt8.Type, forKey key: Key) throws -> UInt8 { try value(type, forKey: key) }
    func decode(_ type: UInt16.Type, forKey key: Key) throws -> UInt16 { try value(type, forKey: key) }
    func decode(_ type: UInt32.Type, forKey key: Key) throws -> UInt32 { try value(type, forKey: key) }
    func decode(_ type: UInt64.Type, forKey key: Key) throws -> UInt64 { try value(type, forKey: key) }
    func decode<T: Decodable>(_ type: T.Type, forKey key: Key) throws -> T { try value(type, forKey: key) }
    @available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *)
    func decode(_ type: Int128.Type, forKey key: Key) throws -> Int128 { try value(type, forKey: key) }
    @available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *)
    func decode(_ type: UInt128.Type, forKey key: Key) throws -> UInt128 { try value(type, forKey: key) }

    func nestedContainer<NestedKey: CodingKey>(keyedBy type: NestedKey.Type, forKey key: Key) throws -> KeyedDecodingContainer<NestedKey> {
        KeyedDecodingContainer(DefaultingKeyedContainer<NestedKey>(container: try container.nestedContainer(keyedBy: type, forKey: key), defaults: defaults))
    }

    func nestedUnkeyedContainer(forKey key: Key) throws -> any UnkeyedDecodingContainer {
        DefaultingUnkeyedContainer(container: try container.nestedUnkeyedContainer(forKey: key), defaults: defaults)
    }

    func superDecoder() throws -> any Decoder {
        DefaultingDecoder(decoder: try container.superDecoder(), defaults: defaults)
    }

    func superDecoder(forKey key: Key) throws -> any Decoder {
        DefaultingDecoder(decoder: try container.superDecoder(forKey: key), defaults: defaults)
    }
}

/// Reads the elements `JSONDecoder` found, so that an element's missing
/// properties can take their defaults.
private struct DefaultingUnkeyedContainer: UnkeyedDecodingContainer {
    var container: any UnkeyedDecodingContainer
    let defaults: JSONSchema.Defaults

    var codingPath: [any CodingKey] { container.codingPath }
    var count: Int? { container.count }
    var isAtEnd: Bool { container.isAtEnd }
    var currentIndex: Int { container.currentIndex }

    mutating func decodeNil() throws -> Bool { try container.decodeNil() }
    mutating func decode(_ type: Bool.Type) throws -> Bool { try container.decode(type) }
    mutating func decode(_ type: String.Type) throws -> String { try container.decode(type) }
    mutating func decode(_ type: Double.Type) throws -> Double { try container.decode(type) }
    mutating func decode(_ type: Float.Type) throws -> Float { try container.decode(type) }
    mutating func decode(_ type: Int.Type) throws -> Int { try container.decode(type) }
    mutating func decode(_ type: Int8.Type) throws -> Int8 { try container.decode(type) }
    mutating func decode(_ type: Int16.Type) throws -> Int16 { try container.decode(type) }
    mutating func decode(_ type: Int32.Type) throws -> Int32 { try container.decode(type) }
    mutating func decode(_ type: Int64.Type) throws -> Int64 { try container.decode(type) }
    mutating func decode(_ type: UInt.Type) throws -> UInt { try container.decode(type) }
    mutating func decode(_ type: UInt8.Type) throws -> UInt8 { try container.decode(type) }
    mutating func decode(_ type: UInt16.Type) throws -> UInt16 { try container.decode(type) }
    mutating func decode(_ type: UInt32.Type) throws -> UInt32 { try container.decode(type) }
    mutating func decode(_ type: UInt64.Type) throws -> UInt64 { try container.decode(type) }
    @available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *)
    mutating func decode(_ type: Int128.Type) throws -> Int128 { try container.decode(type) }
    @available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *)
    mutating func decode(_ type: UInt128.Type) throws -> UInt128 { try container.decode(type) }

    mutating func decode<T: Decodable>(_ type: T.Type) throws -> T {
        guard !isReadDirectly(type) else { return try container.decode(type) }
        return try T(from: DefaultingDecoder(decoder: try container.superDecoder(), defaults: defaults))
    }

    mutating func nestedContainer<NestedKey: CodingKey>(keyedBy type: NestedKey.Type) throws -> KeyedDecodingContainer<NestedKey> {
        KeyedDecodingContainer(DefaultingKeyedContainer<NestedKey>(container: try container.nestedContainer(keyedBy: type), defaults: defaults))
    }

    mutating func nestedUnkeyedContainer() throws -> any UnkeyedDecodingContainer {
        DefaultingUnkeyedContainer(container: try container.nestedUnkeyedContainer(), defaults: defaults)
    }

    mutating func superDecoder() throws -> any Decoder {
        DefaultingDecoder(decoder: try container.superDecoder(), defaults: defaults)
    }
}

/// Reads the value `JSONDecoder` found, so that a value a wrapper or an
/// `Optional` holds can still fill its missing properties.
private struct DefaultingSingleValueContainer: SingleValueDecodingContainer {
    let container: any SingleValueDecodingContainer
    let decoder: DefaultingDecoder

    var codingPath: [any CodingKey] { container.codingPath }

    func decodeNil() -> Bool { container.decodeNil() }
    func decode(_ type: Bool.Type) throws -> Bool { try container.decode(type) }
    func decode(_ type: String.Type) throws -> String { try container.decode(type) }
    func decode(_ type: Double.Type) throws -> Double { try container.decode(type) }
    func decode(_ type: Float.Type) throws -> Float { try container.decode(type) }
    func decode(_ type: Int.Type) throws -> Int { try container.decode(type) }
    func decode(_ type: Int8.Type) throws -> Int8 { try container.decode(type) }
    func decode(_ type: Int16.Type) throws -> Int16 { try container.decode(type) }
    func decode(_ type: Int32.Type) throws -> Int32 { try container.decode(type) }
    func decode(_ type: Int64.Type) throws -> Int64 { try container.decode(type) }
    func decode(_ type: UInt.Type) throws -> UInt { try container.decode(type) }
    func decode(_ type: UInt8.Type) throws -> UInt8 { try container.decode(type) }
    func decode(_ type: UInt16.Type) throws -> UInt16 { try container.decode(type) }
    func decode(_ type: UInt32.Type) throws -> UInt32 { try container.decode(type) }
    func decode(_ type: UInt64.Type) throws -> UInt64 { try container.decode(type) }
    @available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *)
    func decode(_ type: Int128.Type) throws -> Int128 { try container.decode(type) }
    @available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *)
    func decode(_ type: UInt128.Type) throws -> UInt128 { try container.decode(type) }
    func decode<T: Decodable>(_ type: T.Type) throws -> T { try decoder.decode(type) }
}
