import Foundation

/// A schema's checksum identifies what it describes: it is the same on every launch, platform and Swift version, and equal
/// schemas share it, so it can tag stored data with the version of the type that wrote it.
///
/// What is digested is the schema's JSON text with every object's keys sorted, in Unicode normalization form C. Titles and
/// annotations are left out, as `==` ignores them.
extension JSONSchema: Digestible {
    /// Writes the whole schema, so keep the checksum when you need it repeatedly.
    public func digest(into digester: inout Digester) {
        digester.combine(untitled.unannotated.body.canonicalized().description)
    }
}

private extension JSONRepresentation {
    /// Keys sorted, and keys and strings in Unicode normalization form C,
    /// because Swift compares strings by canonical equivalence.
    func canonicalized() -> JSONRepresentation {
        switch self {
        case .string(let text):
            .string(text.precomposedStringWithCanonicalMapping)
        case .array(let elements):
            .array(elements.map { $0.canonicalized() })
        case .object(let pairs):
            .object(pairs
                .map { (key: $0.key.precomposedStringWithCanonicalMapping, value: $0.value.canonicalized()) }
                .sorted { $0.key < $1.key })
        case .null, .bool, .number:
            self
        }
    }
}
