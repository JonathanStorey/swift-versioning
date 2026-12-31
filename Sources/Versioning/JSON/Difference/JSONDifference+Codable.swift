/// A difference encodes as a JSON Patch (RFC 6902), its changes in the
/// order they apply:
///
/// ```json
/// [{"op": "test", "path": "/tags/2", "value": "z", "associatedWith": 0},
///  {"op": "remove", "path": "/tags/2"},
///  {"op": "test", "path": "/rooms/0/name", "value": "A", "associatedWith": "name"},
///  {"op": "add", "path": "/rooms/0/name", "value": "B", "associatedWith": "name"},
///  {"op": "add", "path": "/tags/0", "value": "z", "associatedWith": 2}]
/// ```
///
/// - A removal is a `test` of the old value followed by a `remove`, so the
///   patch fails on a document that changed since, as
///   ``JSONRepresentation/applying(_:)`` does. A removal replaced in place,
///   an object key linked to itself or the whole value, is only the `test`,
///   since the `add` that follows replaces it.
/// - An insertion is an `add`.
/// - A linked change keeps `associatedWith`, a key or an index, on its
///   `test` or `add`.
/// - A JSON Pointer cannot tell the key `"0"` from the index `0`, so a path
///   with a key that reads as an index also carries its JSONPath text in
///   `jsonPath`.
///
/// RFC 6902 readers ignore the members it does not define, so any of them
/// can apply the patch. Decoding reads these operations back into the same
/// difference, and throws on `replace`, `move`, `copy` or a `remove`
/// without its `test`, which do not say what they remove, and on a removal
/// after an `add`, which a difference, with its removals first, cannot hold.
extension JSONDifference: Codable {
    public init(from decoder: any Decoder) throws {
        let operations = try decoder.singleValueContainer().decode([JSONRepresentation].self)
        var removals: [Change] = []
        var insertions: [Change] = []
        var position = operations.startIndex
        func corrupted(_ description: String) -> DecodingError {
            .dataCorrupted(.init(codingPath: decoder.codingPath + [JSONRepresentation.Path.Segment.index(position)], debugDescription: description))
        }
        while position < operations.endIndex {
            let operation = try PatchOperation(operations[position], or: corrupted)
            switch operation.op {
            case "test":
                // A difference applies its removals first, so a later one would be read at the wrong place.
                guard insertions.isEmpty else { throw corrupted("A removal cannot follow an \"add\".") }
                let next = operations.index(after: position)
                if next < operations.endIndex, let remove = try? PatchOperation(operations[next], or: corrupted),
                   remove.op == "remove", remove.path == operation.path {
                    position = next
                } else if !operation.path.isReplacedInPlace(associatedWith: operation.associatedWith) {
                    throw corrupted("A \"test\" must be followed by a \"remove\" of the same path.")
                }
                guard let value = operation.value else { throw corrupted("A \"test\" needs a \"value\".") }
                removals.append(.remove(path: operation.path, element: value, associatedWith: operation.associatedWith))
            case "add":
                guard let value = operation.value else { throw corrupted("An \"add\" needs a \"value\".") }
                insertions.append(.insert(path: operation.path, element: value, associatedWith: operation.associatedWith))
            case let op:
                throw corrupted("\"\(op)\" is not \"test\" or \"add\". A \"remove\" follows the \"test\" of its value.")
            }
            position = operations.index(after: position)
        }
        self.init(removals: removals, insertions: insertions)
    }

    public func encode(to encoder: any Encoder) throws {
        var operations: [JSONRepresentation] = []
        for change in self {
            let (path, element, associatedWith) = change.parts
            switch change {
            case .remove:
                operations.append(.operation("test", at: path, value: element, associatedWith: associatedWith))
                if !path.isReplacedInPlace(associatedWith: associatedWith) {
                    operations.append(.operation("remove", at: path))
                }
            case .insert:
                operations.append(.operation("add", at: path, value: element, associatedWith: associatedWith))
            }
        }
        var container = encoder.singleValueContainer()
        try container.encode(operations)
    }
}

/// One patch operation as decoding reads it.
private struct PatchOperation {
    let op: String
    let path: JSONRepresentation.Path
    let value: JSONRepresentation?
    let associatedWith: JSONRepresentation.Path.Segment?

    init(_ json: JSONRepresentation, or corrupted: (String) -> DecodingError) throws {
        guard case .string(let op)? = json["op"], case .string(let pointer)? = json["path"] else {
            throw corrupted("An operation needs an \"op\" and a \"path\".")
        }
        switch json["jsonPath"] {
        case nil:
            guard let path = JSONRepresentation.Path(pointer: pointer) else { throw corrupted("\"\(pointer)\" is not a JSON Pointer.") }
            self.path = path
        case .string(let text)?:
            guard let path = JSONRepresentation.Path(text), path.pointer == pointer else {
                throw corrupted("\"\(text)\" is not the JSONPath of \"\(pointer)\".")
            }
            self.path = path
        default:
            throw corrupted("\"jsonPath\" must be a string.")
        }
        switch json["associatedWith"] {
        case nil: associatedWith = nil
        case .string(let key)?: associatedWith = .key(key)
        case .number(let text)? where (Int(text) ?? -1) >= 0: associatedWith = .index(Int(text)!)
        default: throw corrupted("\"associatedWith\" must be a key or an index.")
        }
        self.op = op
        self.value = json["value"]
    }
}

private extension JSONRepresentation {
    /// One patch operation, with `associatedWith` when the change has one
    /// and `jsonPath` when the pointer alone would read a key as an index.
    static func operation(_ op: String, at path: Path, value: JSONRepresentation? = nil, associatedWith: Path.Segment? = nil) -> JSONRepresentation {
        var operation: Object = [(key: "op", value: .string(op)), (key: "path", value: .string(path.pointer))]
        if path.contains(where: \.readsAsIndex) {
            operation.append((key: "jsonPath", value: .string(path.description)))
        }
        if let value {
            operation.append((key: "value", value: value))
        }
        switch associatedWith {
        case .key(let key)?: operation.append((key: "associatedWith", value: .string(key)))
        case .index(let index)?: operation.append((key: "associatedWith", value: .number(String(index))))
        case nil: break
        }
        return .object(operation)
    }
}

extension JSONRepresentation.Path {
    /// The path as a JSON Pointer (RFC 6901): empty for the root, then `/`
    /// before each key or index, with `~` written `~0` and `/` written `~1`.
    var pointer: String {
        var text = ""
        for segment in self {
            text += "/"
            switch segment {
            case .index(let index):
                text += String(index)
            case .key(let key):
                // By scalar, as a character may join a `/` with the combining marks after it.
                for scalar in key.unicodeScalars {
                    switch scalar {
                    case "~": text += "~0"
                    case "/": text += "~1"
                    default: text.unicodeScalars.append(scalar)
                    }
                }
            }
        }
        return text
    }

    /// The path a JSON Pointer names, reading a token that is an array index
    /// (`0`, or digits without a leading zero) as an index and any other
    /// token as a key. `nil` when the text is not a pointer.
    init?(pointer: String) {
        guard pointer.isEmpty || pointer.unicodeScalars.first == "/" else { return nil }
        var segments: [Segment] = []
        for token in pointer.unicodeScalars.split(separator: "/", omittingEmptySubsequences: false).dropFirst() {
            var key = ""
            var escaped = false
            for scalar in token {
                switch (escaped, scalar) {
                case (false, "~"): escaped = true; continue
                case (true, "0"): key.unicodeScalars.append("~")
                case (true, "1"): key.unicodeScalars.append("/")
                case (true, _): return nil
                case (false, _): key.unicodeScalars.append(scalar)
                }
                escaped = false
            }
            guard !escaped else { return nil }
            segments.append(key.isArrayIndexToken ? .index(Int(key)!) : .key(key))
        }
        self.init(segments)
    }
}

private extension JSONRepresentation.Path {
    /// Whether a removal here stays for the insertion that follows to
    /// overwrite: the whole value, or an object key linked to itself.
    func isReplacedInPlace(associatedWith: Segment?) -> Bool {
        guard let last else { return true }
        guard case .key = last else { return false }
        return last == associatedWith
    }
}

private extension JSONRepresentation.Path.Segment {
    /// Whether this is a key that a JSON Pointer would read as an index.
    var readsAsIndex: Bool {
        if case .key(let key) = self { key.isArrayIndexToken } else { false }
    }
}

private extension String {
    /// RFC 6901's array index: `0`, or digits without a leading zero, small
    /// enough for `Int`.
    var isArrayIndexToken: Bool {
        guard let first = utf8.first, allSatisfy(\.isASCII), allSatisfy(\.isNumber), Int(self) != nil else { return false }
        return first != UInt8(ascii: "0") || utf8.count == 1
    }
}
