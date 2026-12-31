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

    /// RFC 6901 escapes a `/` or a `~` wherever it stands, also where a combining mark after it makes one `Character`
    /// of the two.
    @Test func pointersEscapeByScalar() {
        for key in ["/\u{301}", "~\u{301}", "a/\u{301}b", "\u{301}", "\r\n/", "👩‍👩‍👧"] {
            let path: JSONRepresentation.Path = [.key(key), .key(key)]
            #expect(path.pointer.unicodeScalars.filter { $0 == "/" }.count == 2, "\(key.debugDescription)")
            #expect(JSONRepresentation.Path(pointer: path.pointer) == path, "\(key.debugDescription)")
        }
        #expect((["/\u{301}"] as JSONRepresentation.Path).pointer == "/~1\u{301}")
        #expect(JSONRepresentation.Path(pointer: "/\u{301}") == ["\u{301}"])
    }

    /// Every example RFC 6901 gives in section 5, against the document it gives them for.
    @Test func pointersReadAsTheStandardsExamples() throws {
        let document = try JSONRepresentation(parsing: #"{"foo":["bar","baz"],"":0,"a/b":1,"c%d":2,"e^f":3,"g|h":4,"i\\j":5,"k\"l":6," ":7,"m~n":8}"#)
        let examples: [(pointer: String, value: JSONRepresentation)] = [
            ("", document), ("/foo", ["bar", "baz"]), ("/foo/0", "bar"), ("/", 0), ("/a~1b", 1), ("/c%d", 2), ("/e^f", 3), ("/g|h", 4), ("/i\\j", 5),
            ("/k\"l", 6), ("/ ", 7), ("/m~0n", 8),
        ]
        for (pointer, value) in examples {
            let path = try #require(JSONRepresentation.Path(pointer: pointer))
            #expect(document[path] == value, "\(pointer)")
            #expect(path.pointer == pointer)
        }
        #expect(JSONRepresentation.Path(pointer: "/~01") == ["~1"], "`~1` is read before `~0`.")
    }

    @Test(arguments: [1, 2, 3, 4]) func randomDifferencesRoundTripAndApplyAsPatches(seed: UInt64) throws {
        for (old, new) in Self.randomEdits(300, seed: seed) {
            let difference = new.difference(from: old)
            #expect(old.applying(difference)?.isEquivalent(to: new) == true, "\(old) → \(new)")
            #expect(new.applying(difference.inverted())?.isEquivalent(to: old) == true, "\(new) → \(old)")
            let decoded = try JSONDecoder().decode(JSONDifference.self, from: JSONEncoder().encode(difference))
            #expect(old.applying(decoded)?.isEquivalent(to: new) == true, "\(old) → \(new)")
            #expect(decoded.map(\.parts.path) == difference.map(\.parts.path), "\(old) → \(new)")
            var document = old
            let applied = try JSONRepresentation(difference).arrayValue?.allSatisfy { document.apply($0) } ?? false
            #expect(applied, "\(old) → \(new)")
            #expect(document.isEquivalent(to: new), "\(old) → \(new)")
        }
    }

    fileprivate static func randomEdits(_ count: Int, seed: UInt64) -> [(old: JSONRepresentation, new: JSONRepresentation)] {
        var generator = SplitMix64(seed: seed)
        return (0..<count).map { _ in
            let old = JSONRepresentation.tricky(depth: 3, using: &generator)
            return (old, old.trickilyEdited(using: &generator))
        }
    }

    /// Writes patches for `Scripts/validate-json-schemas.py` to apply with an independent RFC 6902 implementation.
    @Test func writesPatchesForAnIndependentReader() throws {
        guard let folder = ProcessInfo.processInfo.environment["JSON_SCHEMA_FIXTURES"] else { return }
        let directory = URL(fileURLWithPath: folder, isDirectory: true).appendingPathComponent("patches")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let patches: [JSONRepresentation] = try Self.randomEdits(1000, seed: 5).map { old, new in
            ["old": old, "new": new, "patch": try JSONRepresentation(new.difference(from: old))]
        }
        try Data(JSONRepresentation.array(patches).description.utf8).write(to: directory.appendingPathComponent("random.json"))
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
            // A difference would apply the removal first, so this patch would mean something else.
            #"[{"op":"add","path":"/b","value":1},{"op":"test","path":"/a","value":1},{"op":"remove","path":"/a"}]"#,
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
        // By scalar, as the standard reads it: `~1` first, then `~0`.
        let tokens: [String] = pointer.unicodeScalars.split(separator: "/", omittingEmptySubsequences: false).dropFirst().map { token in
            var (key, rest) = (String.UnicodeScalarView(), token[...])
            while let scalar = rest.popFirst() {
                if scalar == "~" { key.append(rest.popFirst() == "1" ? "/" : "~") } else { key.append(scalar) }
            }
            return String(key)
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
