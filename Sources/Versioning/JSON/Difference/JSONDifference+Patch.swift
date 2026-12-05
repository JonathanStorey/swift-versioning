extension JSONDifference {
    /// This difference as a JSON Patch (RFC 6902) document, for a server or
    /// web client that knows the standard but not this type.
    ///
    /// ```json
    /// [{"op": "test", "path": "/rooms/0/name", "value": "A"},
    ///  {"op": "add", "path": "/rooms/0/name", "value": "B"}]
    /// ```
    ///
    /// Changes keep their order. A removal is a `test` of the old value
    /// followed by a `remove`, so the patch fails on a document that changed
    /// since, as ``JSONRepresentation/applying(_:)`` does. A removal that is
    /// replaced in place, an object key or the whole value, is only the
    /// `test`, since the `add` that follows replaces it. An insertion is an
    /// `add`. Encode the result, or read its `description`, for the text.
    ///
    /// The patch drops `associatedWith`, so it cannot be read back into a
    /// difference.
    public var patch: JSONRepresentation {
        var operations: [JSONRepresentation] = []
        for change in self {
            let (path, element, associatedWith) = change.parts
            let pointer = JSONRepresentation.string(path.pointer)
            switch change {
            case .remove:
                operations.append(["op": "test", "path": pointer, "value": element])
                if !path.isReplacedInPlace(associatedWith: associatedWith) {
                    operations.append(["op": "remove", "path": pointer])
                }
            case .insert:
                operations.append(["op": "add", "path": pointer, "value": element])
            }
        }
        return .array(operations)
    }
}

extension JSONRepresentation.Path {
    /// The path as a JSON Pointer (RFC 6901): empty for the root, then `/`
    /// before each key or index, with `~` written `~0` and `/` written `~1`.
    public var pointer: String {
        var text = ""
        for segment in self {
            text += "/"
            switch segment {
            case .index(let index):
                text += String(index)
            case .key(let key):
                for character in key {
                    switch character {
                    case "~": text += "~0"
                    case "/": text += "~1"
                    default: text.append(character)
                    }
                }
            }
        }
        return text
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
