import Foundation
import Testing
@testable import Versioning

/// A difference encodes as a JSON Patch (RFC 6902) and decodes back.
@Suite struct JSONDifferenceCodableTests {
    private func text(_ difference: JSONDifference) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(difference), as: UTF8.self)
    }

    @Test func encodesAPatchInApplyOrder() throws {
        let old: JSONRepresentation = ["rooms": [["name": "A"]], "tags": ["x", "y", "z"]]
        let new: JSONRepresentation = ["rooms": [["name": "B"]], "tags": ["z", "x", "y"]]
        let difference = new.difference(from: old)
        let text = try text(difference)
        #expect(text == """
            [{"associatedWith":0,"op":"test","path":"/tags/2","value":"z"},\
            {"op":"remove","path":"/tags/2"},\
            {"associatedWith":"name","op":"test","path":"/rooms/0/name","value":"A"},\
            {"associatedWith":"name","op":"add","path":"/rooms/0/name","value":"B"},\
            {"associatedWith":2,"op":"add","path":"/tags/0","value":"z"}]
            """)
        #expect(try JSONDecoder().decode(JSONDifference.self, from: Data(text.utf8)) == difference)
    }

    @Test func replacingTheWholeValueTestsThenAdds() throws {
        let new: JSONRepresentation = [1]
        #expect(try text(new.difference(from: "a")) == #"[{"op":"test","path":"","value":"a"},{"op":"add","path":"","value":[1]}]"#)
    }

    @Test func keysThatReadAsIndexesCarryTheirJSONPath() throws {
        let old: JSONRepresentation = ["counts": ["0": 1, "01": 2, "a/b~": 3]]
        let new: JSONRepresentation = ["counts": ["01": 2]]
        let difference = new.difference(from: old)
        let text = try text(difference)
        #expect(text.contains(#""jsonPath":"$.counts['0']","op":"test","path":"/counts/0""#))
        #expect(text.contains(#""path":"/counts/a~1b~0""#))
        #expect(!text.contains("$.counts['a/b~']"))
        #expect(try JSONDecoder().decode(JSONDifference.self, from: Data(text.utf8)) == difference)
    }

    @Test func pointersRoundTrip() {
        let path: JSONRepresentation.Path = ["a/b", "m~n", 0, "", "-", "01"]
        #expect(path.pointer == "/a~1b/m~0n/0//-/01")
        #expect(JSONRepresentation.Path(pointer: path.pointer) == path)
        #expect(JSONRepresentation.Path().pointer == "")
        #expect(JSONRepresentation.Path(pointer: "") == JSONRepresentation.Path())
        #expect(JSONRepresentation.Path(pointer: "a") == nil)
        #expect(JSONRepresentation.Path(pointer: "/a~2") == nil)
        #expect(JSONRepresentation.Path(pointer: "/a~") == nil)
    }

    @Test func randomDifferencesRoundTripAndApplyAsPatches() throws {
        var generator = SplitMix64(seed: 7)
        for _ in 0..<300 {
            let old = JSONRepresentation.random(depth: 3, using: &generator)
            let new = old.mutated(using: &generator)
            let difference = new.difference(from: old)
            let data = try JSONEncoder().encode(difference)
            #expect(try JSONDecoder().decode(JSONDifference.self, from: data) == difference)
            var document = old
            let applied = try JSONRepresentation(difference).arrayValue?.allSatisfy { document.apply($0) } ?? false
            #expect(applied)
            #expect(document.isEquivalent(to: new), "\(old) → \(new)")
        }
    }

    @Test func rejectsOperationsThatDoNotSayWhatTheyRemove() {
        for text in [
            #"[{"op":"remove","path":"/a"}]"#,
            #"[{"op":"replace","path":"/a","value":1}]"#,
            #"[{"op":"move","from":"/a","path":"/b"}]"#,
            #"[{"op":"test","path":"/a","value":1}]"#,
            #"[{"op":"test","path":"/a","value":1},{"op":"remove","path":"/b"}]"#,
            #"[{"op":"test","path":"/a"},{"op":"remove","path":"/a"}]"#,
            #"[{"op":"add","path":"/a"}]"#,
            #"[{"op":"add","path":"a","value":1}]"#,
            #"[{"op":"add","path":"/0","jsonPath":"$['1']","value":1}]"#,
            #"[{"op":"add","path":"/a","value":1,"associatedWith":-1}]"#,
            #"{"op":"add","path":"/a","value":1}"#,
        ] {
            #expect(throws: DecodingError.self, "\(text)") { try JSONDecoder().decode(JSONDifference.self, from: Data(text.utf8)) }
        }
    }

    @Test func readsAStandardTestFirstPatch() throws {
        let text = #"[{"op":"test","path":"/a","value":1},{"op":"remove","path":"/a"},{"op":"add","path":"/b","value":2}]"#
        let difference = try JSONDecoder().decode(JSONDifference.self, from: Data(text.utf8))
        #expect(difference == JSONDifference(removals: [.remove(path: ["a"], element: 1, associatedWith: nil)], insertions: [.insert(path: ["b"], element: 2, associatedWith: nil)]))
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
