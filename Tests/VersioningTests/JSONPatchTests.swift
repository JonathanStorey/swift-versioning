import Foundation
import Testing
@testable import Versioning

/// `JSONDifference.patch` writes a JSON Patch (RFC 6902) document.
struct JSONPatchTests {
    @Test func writesTestRemoveAndAdd() throws {
        let old: JSONRepresentation = ["rooms": [["name": "A"]], "tags": ["x", "y", "z"]]
        let new: JSONRepresentation = ["rooms": [["name": "B"]], "tags": ["z", "x", "y"]]
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let text = String(decoding: try encoder.encode(new.difference(from: old).patch), as: UTF8.self)
        #expect(text == """
            [{"associatedWith":0,"op":"test","path":"/tags/2","value":"z"},\
            {"op":"remove","path":"/tags/2"},\
            {"associatedWith":"name","op":"test","path":"/rooms/0/name","value":"A"},\
            {"associatedWith":"name","op":"add","path":"/rooms/0/name","value":"B"},\
            {"associatedWith":2,"op":"add","path":"/tags/0","value":"z"}]
            """)
    }

    @Test func replacingTheWholeValueTestsThenAdds() {
        let new: JSONRepresentation = [1]
        #expect(new.difference(from: "a").patch == [["op": "test", "path": "", "value": "a"], ["op": "add", "path": "", "value": [1]]])
    }

    @Test func pointersEscapeTildeAndSlash() {
        let path: JSONRepresentation.Path = ["a/b", "m~n", 0, ""]
        #expect(path.pointer == "/a~1b/m~0n/0/")
        #expect(JSONRepresentation.Path().pointer == "")
    }

    @Test func randomPatchesProduceTheNewValue() {
        var generator = SplitMix64(seed: 11)
        for _ in 0..<300 {
            let old = JSONRepresentation.random(depth: 3, using: &generator)
            let new = old.mutated(using: &generator)
            var document = old
            let applied = new.difference(from: old).patch.arrayValue?.allSatisfy { document.apply($0) } ?? false
            #expect(applied)
            #expect(document.isEquivalent(to: new), "\(old) → \(new)")
        }
    }
}

/// A plain RFC 6902 reader for `add`, `remove` and `test`, independent of
/// `JSONDifference`, to check that the patch does what the standard says.
private extension JSONRepresentation {
    mutating func apply(_ operation: JSONRepresentation) -> Bool {
        guard case .string(let op)? = operation["op"], case .string(let pointer)? = operation["path"] else { return false }
        let tokens = pointer.split(separator: "/", omittingEmptySubsequences: false).dropFirst().map {
            $0.replacingOccurrences(of: "~1", with: "/").replacingOccurrences(of: "~0", with: "~")
        }
        return apply(op, at: tokens[...], value: operation["value"])
    }

    mutating func apply(_ op: String, at tokens: ArraySlice<String>, value: JSONRepresentation?) -> Bool {
        guard let token = tokens.first else {
            switch (op, value) {
            case ("test", let value?): return isEquivalent(to: value)
            case ("add", let value?): self = value; return true
            default: return false
            }
        }
        let rest = tokens.dropFirst()
        switch self {
        case .object(var object):
            let position = object.firstIndex { $0.key == token }
            if !rest.isEmpty {
                guard let position else { return false }
                defer { self = .object(object) }
                return object[position].value.apply(op, at: rest, value: value)
            }
            switch (op, position, value) {
            case ("test", let position?, let value?): return object[position].value.isEquivalent(to: value)
            case ("add", let position?, let value?): object[position].value = value
            case ("add", nil, let value?): object.append((key: token, value: value))
            case ("remove", let position?, _): object.remove(at: position)
            default: return false
            }
            self = .object(object)
            return true
        case .array(var array):
            guard let index = Int(token), index >= 0 else { return false }
            if !rest.isEmpty {
                guard array.indices.contains(index) else { return false }
                defer { self = .array(array) }
                return array[index].apply(op, at: rest, value: value)
            }
            switch (op, value) {
            case ("test", let value?) where array.indices.contains(index): return array[index].isEquivalent(to: value)
            case ("add", let value?) where index <= array.count: array.insert(value, at: index)
            case ("remove", _) where array.indices.contains(index): array.remove(at: index)
            default: return false
            }
            self = .array(array)
            return true
        default:
            return false
        }
    }
}
