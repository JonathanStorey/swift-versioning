extension JSONRepresentation {
    /// The value for `key` when this is an object, otherwise `nil`.
    ///
    /// Keys are unique in any value built by `init(_:)` or decoded through
    /// `Codable`. A hand-built object with a repeated key returns the first.
    public subscript(key: String) -> JSONRepresentation? {
        guard case .object(let object) = self else { return nil }
        return object.first { $0.key == key }?.value
    }

    /// The element at `index` when this is an array and the index is in
    /// bounds, otherwise `nil`.
    public subscript(index: Int) -> JSONRepresentation? {
        guard case .array(let array) = self, array.indices.contains(index) else { return nil }
        return array[index]
    }
}

extension JSONRepresentation {
    /// The value `keyPath` reads, decoded from this value as `Root`'s JSON,
    /// without decoding the rest of `Root`.
    ///
    /// ```swift
    /// json[\Note.title]            // "A", read from "name" under custom CodingKeys
    /// json[\Note.title] = "B"
    /// ```
    ///
    /// Reading returns `nil` when `Root` does not store the value or the
    /// stored JSON does not decode as `Value`. A missing optional reads as
    /// `.some(nil)`, as decoding `Root` would.
    ///
    /// Writing replaces the stored value, adding its key when missing. `nil`,
    /// or a value that encodes as `null`, removes the key, as synthesized
    /// `Encodable` leaves out a `nil` optional. Nothing changes when `Root`
    /// does not store the value or `Value` fails to encode.
    public subscript<Root: Decodable, Value: Codable>(keyPath: KeyPath<Root, Value>) -> Value? {
        get {
            guard let path = Path(keyPath: keyPath) else { return nil }
            return try? (self[path] ?? .null).decode(Value.self)
        }
        set {
            guard let path = Path(keyPath: keyPath) else { return }
            guard let newValue else { return self[path] = .none }
            guard let json = try? JSONRepresentation(newValue) else { return }
            // `.none`, since a bare `nil` here would be `JSONRepresentation.null`, which is nil-literal expressible.
            self[path] = json == .null ? .none : .some(json)
        }
    }
}
