/// A property wrapper that annotates the schema of the value it wraps and
/// leaves the JSON exactly as the bare value writes it.
///
/// A conforming wrapper needs only its value and its annotations. Decoding,
/// encoding and optionals come from this protocol: a wrapped optional that is
/// missing from the JSON decodes as `nil`, and a `nil` one is left out, as
/// without the wrapper.
///
/// ```swift
/// @propertyWrapper
/// struct Deprecated<Value: Codable>: JSONAnnotatedWrapper {
///     var wrappedValue: Value
///     init(wrappedValue: Value) { self.wrappedValue = wrappedValue }
///     static var annotations: Set<JSONAnnotation> { [.deprecated] }
/// }
/// ```
public protocol JSONAnnotatedWrapper: Codable, JSONAnnotatable {
    associatedtype Value: Codable
    var wrappedValue: Value { get }
    init(wrappedValue: Value)
}

extension JSONAnnotatedWrapper {
    public init(from decoder: any Decoder) throws {
        self.init(wrappedValue: try decoder.singleValueContainer().decode(Value.self))
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(wrappedValue)
    }
}

extension KeyedDecodingContainer {
    /// A wrapped optional that is missing decodes as `nil`.
    public func decode<Wrapper: JSONAnnotatedWrapper, Wrapped>(_ type: Wrapper.Type, forKey key: Key) throws -> Wrapper where Wrapper.Value == Wrapped? {
        try decodeIfPresent(type, forKey: key) ?? Wrapper(wrappedValue: nil)
    }
}

extension KeyedEncodingContainer {
    /// A wrapped `nil` is left out.
    public mutating func encode<Wrapper: JSONAnnotatedWrapper, Wrapped>(_ value: Wrapper, forKey key: Key) throws where Wrapper.Value == Wrapped? {
        try encodeIfPresent(value.wrappedValue == nil ? nil : value, forKey: key)
    }
}
