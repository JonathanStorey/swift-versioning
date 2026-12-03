import Foundation

/// The kinds of missing property a decode fills with an empty value, as a
/// newer type assumes for data that an older one wrote before the property
/// existed.
///
/// Kinds are chosen by Swift type, not by JSON shape. A `Date` is written as
/// a number and a `UUID` as a string, but `.numbers` and `.strings` never
/// fill them. Only `.dates` and `.uuids` do, so leaving those out keeps them
/// required. Types no kind covers, such as `URL` and raw-value enums, always
/// stay required, unless the type is ``JSONDefaultable``.
///
/// ```swift
/// try decoder.decode(Note.self, from: data, defaults: [.booleans, .numbers, .strings, .collections])
/// ```
///
/// Only a missing property takes a default. A value of the wrong type, a
/// required `null` or an unknown enum case was written by a type this one
/// cannot read, so it still fails. A type the empty value would not decode
/// as, such as one that rejects empty text, gets no default either, since
/// no literal initializer is called.
public struct JSONDefaults: OptionSet, Hashable, Sendable {
    public let rawValue: Int

    public init(rawValue: Int) {
        self.rawValue = rawValue
    }

    /// A type that is `ExpressibleByBooleanLiteral`, such as `Bool`, is `false`.
    public static let booleans = JSONDefaults(rawValue: 1 << 0)
    /// A type that is `ExpressibleByIntegerLiteral` or
    /// `ExpressibleByFloatLiteral`, such as `Int`, `Double` or `Decimal`, is `0`.
    public static let numbers = JSONDefaults(rawValue: 1 << 1)
    /// A type that is `ExpressibleByStringLiteral`, such as `String`, is `""`.
    public static let strings = JSONDefaults(rawValue: 1 << 2)
    /// A type that is `ExpressibleByArrayLiteral` or
    /// `ExpressibleByDictionaryLiteral`, such as `Array`, `Set` or
    /// `Dictionary`, is empty, and so is `Data`.
    public static let collections = JSONDefaults(rawValue: 1 << 3)
    /// A `Date` is `Date.distantPast`, which sorts before every real date and
    /// can be checked with `== .distantPast`.
    public static let dates = JSONDefaults(rawValue: 1 << 4)
    /// A `UUID` is all zeros. Every missing one gets the same value, so do
    /// not rely on it to identify anything.
    public static let uuids = JSONDefaults(rawValue: 1 << 5)
}

/// A type that supplies its own value for a missing property, ahead of any
/// ``JSONDefaults`` kind, in `decode(_:defaults:)`.
///
/// ```swift
/// struct Layout: Codable, JSONDefaultable {
///     var columns: Int
///     static var defaultValue: Layout { Layout(columns: 1) }
/// }
/// ```
///
/// Plain `decode(_:)` never uses it, so a missing property still throws
/// there.
public protocol JSONDefaultable: Decodable {
    /// The value a missing property of this type takes.
    static var defaultValue: Self { get }
}

extension JSONDefaults {
    /// The value a missing property of `type` takes from its own
    /// ``JSONDefaultable`` conformance, or from its wrapped value's.
    static func defaultValue(for type: Any.Type) -> Any? {
        if let wrapper = type as? any JSONAnnotatedWrapper.Type {
            return defaultValue(for: wrapper.wrappedType).flatMap { wrapper.wrapping($0) }
        }
        return (type as? any JSONDefaultable.Type)?.defaultValue
    }

    /// The JSON values to try, in order, for a missing property of `type`.
    ///
    /// A property wrapper that leaves its value's JSON as it is takes its
    /// value's defaults. A type written as `nil` is `null`, as a missing
    /// optional already is.
    func emptyValues(for type: Any.Type) -> [JSONRepresentation] {
        if let wrapper = type as? any JSONAnnotatedWrapper.Type { return emptyValues(for: wrapper.wrappedType) }
        guard !isEmpty else { return [] }
        if type is any ExpressibleByNilLiteral.Type { return [.null] }
        var values: [JSONRepresentation] = []
        if contains(.booleans), type is any ExpressibleByBooleanLiteral.Type { values.append(false) }
        if contains(.numbers), type is any ExpressibleByIntegerLiteral.Type || type is any ExpressibleByFloatLiteral.Type { values.append(0) }
        if contains(.strings), type is any ExpressibleByStringLiteral.Type { values.append("") }
        if contains(.collections), type is any ExpressibleByArrayLiteral.Type || type is any ExpressibleByDictionaryLiteral.Type {
            // A dictionary keyed by anything but a `String` or an `Int` is written as an array.
            values += [[], [:]]
        }
        if contains(.collections), type is Data.Type { values.append("") }
        if contains(.dates), type is Date.Type { values.append(.number(String(Int64(Date.distantPast.timeIntervalSinceReferenceDate)))) }
        if contains(.uuids), type is UUID.Type { values.append("00000000-0000-0000-0000-000000000000") }
        return values
    }
}

private extension JSONAnnotatedWrapper {
    static var wrappedType: Any.Type { Value.self }

    /// This wrapper around `value`, or `nil` when `value` is not a `Value`.
    static func wrapping(_ value: Any) -> Self? {
        (value as? Value).map(Self.init(wrappedValue:))
    }
}

extension JSONRepresentation {
    /// Decodes `T` as ``decode(_:)`` does, except that a missing required
    /// property, at any depth, takes its ``JSONDefaultable`` value, or else
    /// its empty value when `defaults` includes its kind.
    ///
    /// ```swift
    /// let note = try json.decode(Note.self, defaults: [.booleans, .strings])
    /// ```
    public func decode<T: Decodable>(_ type: T.Type = T.self, defaults: JSONDefaults) throws -> T {
        try DefaultsScope.$defaults.withValue(defaults) { try decode(Defaulted<T>.self).value }
    }
}

extension JSONDecoder {
    /// Decodes `T` from `data` as `decode(_:from:)` does, with this
    /// decoder's strategies and `userInfo`, except that a missing required
    /// property, at any depth, takes its ``JSONDefaultable`` value, or else
    /// its empty value when `defaults` includes its kind.
    public func decode<T: Decodable>(_ type: T.Type, from data: Data, defaults: JSONDefaults) throws -> T {
        try DefaultsScope.$defaults.withValue(defaults) { try decode(Defaulted<T>.self, from: data).value }
    }
}

// MARK: - Decoder

/// The defaults for the decode in progress, which `Defaulted` hands to the
/// decoder it wraps, since a `JSONDecoder` the caller owns cannot carry them
/// in its `userInfo` without being changed.
private enum DefaultsScope {
    @TaskLocal static var defaults: JSONDefaults = []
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
    let defaults: JSONDefaults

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
    let defaults: JSONDefaults

    var codingPath: [any CodingKey] { container.codingPath }
    var allKeys: [Key] { container.allKeys }

    /// The value for `key`. When the key is missing, it is `T`'s own
    /// default, or the first empty value `T` decodes, or the error
    /// `JSONDecoder` throws when there is neither.
    private func value<T: Decodable>(_ type: T.Type, forKey key: Key) throws -> T {
        guard container.contains(key) else {
            if let value = JSONDefaults.defaultValue(for: type) as? T { return value }
            for empty in defaults.emptyValues(for: type) {
                if let value = empty.decoded(type) { return value }
            }
            return try container.decode(type, forKey: key)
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
    let defaults: JSONDefaults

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
