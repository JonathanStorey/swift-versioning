import Foundation
import Testing
@testable import Versioning

private enum Mood: String, Codable, CaseIterable { case calm, busy }

/// A type as its first version wrote it.
private struct SettingsV1: Codable {
    var name: String
}

/// The same type after it gained required properties and an optional one.
private struct Settings: Codable, Equatable {
    var name: String
    var isPinned: Bool
    var count: Int
    var tags: [String]
    var subtitle: String?
}

/// Properties whose schemas the plain defaults never match.
private struct Entry: Codable, Equatable {
    var edited: Date
    var mood: Mood
    var level: Int8
}

/// A wrapper that annotates its value's schema and leaves its JSON as it is.
@propertyWrapper private struct Flagged<Value: Codable>: JSONAnnotatedWrapper {
    static var annotations: Set<JSONAnnotation> { [.deprecated] }
    var wrappedValue: Value

    init(wrappedValue: Value) { self.wrappedValue = wrappedValue }
}

/// `Settings` held every way a value can be nested.
private struct Board: Codable {
    var cards: [Settings]
    var pinned: Settings?
    var lookup: [String: Settings]
    @Flagged var flagged: Settings
    @Flagged var isShared: Bool
}

/// Values `JSONDecoder` reads itself rather than through `init(from:)`.
private struct Attachment: Codable, Equatable {
    var data: Data
    var chunks: [Data]
    var link: URL
    var amount: Decimal
    var count: Int
}

/// A value that reads a `userInfo` entry, and a date under the decoder's strategy.
private struct Stamp: Codable {
    var at: Date
    var source: String

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        at = try container.decode(Date.self, forKey: .at)
        source = decoder.userInfo[.source] as? String ?? "none"
    }
}

private struct Log: Codable {
    var stamp: Stamp
    var count: Int
}

private extension CodingUserInfoKey {
    static let source = CodingUserInfoKey(rawValue: "source")!
}

private let defaults: JSONSchema.Defaults = [.boolean: false, .integer(): 0, .string(): "", .array(.string()): []]

/// Whether `body` throws `DecodingError.keyNotFound`.
private func throwsKeyNotFound(_ body: () throws -> Void) -> Bool {
    do {
        try body()
        return false
    } catch DecodingError.keyNotFound {
        return true
    } catch {
        return false
    }
}

@Suite struct JSONSchemaDefaultsTests {
    @Test func aMissingPropertyTakesItsDefault() throws {
        let old: JSONRepresentation = ["name": "A"]
        #expect(throwsKeyNotFound { _ = try old.decode(Settings.self) })
        #expect(try old.decode(Settings.self, defaults: defaults) == Settings(name: "A", isPinned: false, count: 0, tags: [], subtitle: nil))
    }

    @Test func aWrittenValueIsNeverReplaced() throws {
        let json: JSONRepresentation = ["name": "A", "isPinned": true, "count": 3, "tags": ["x"], "subtitle": "B"]
        #expect(try json.decode(Settings.self, defaults: defaults) == Settings(name: "A", isPinned: true, count: 3, tags: ["x"], subtitle: "B"))

        #expect(throws: DecodingError.self, "A value of the wrong type still fails.") {
            try (["name": "A", "isPinned": "yes"] as JSONRepresentation).decode(Settings.self, defaults: defaults)
        }
        #expect(throws: DecodingError.self, "A required null still fails.") {
            try (["name": .null] as JSONRepresentation).decode(Settings.self, defaults: defaults)
        }
    }

    @Test func aSchemaWithoutAnEntryHasNoDefault() throws {
        let plain: JSONSchema.Defaults = [.number(): 0, .string(): "", .integer(): 0]
        #expect(throwsKeyNotFound { _ = try JSONRepresentation.object([]).decode(Entry.self, defaults: plain) }, "A Date, an enum and an Int8 match no plain key.")

        let exact: JSONSchema.Defaults = [.number(format: .date): 0, .string(cases: ["calm", "busy"]): "calm", .integer(minimum: -128, maximum: 127): 0]
        let entry = try JSONRepresentation.object([]).decode(Entry.self, defaults: exact)
        #expect(entry == Entry(edited: Date(timeIntervalSinceReferenceDate: 0), mood: .calm, level: 0))
    }

    @Test func anUnknownCaseIsNotRescued() {
        let exact: JSONSchema.Defaults = [.number(format: .date): 0, .string(cases: ["calm", "busy"]): "calm", .integer(minimum: -128, maximum: 127): 0]
        let newer: JSONRepresentation = ["edited": 0, "mood": "sleepy", "level": 1]
        #expect(throws: DecodingError.self) { try newer.decode(Entry.self, defaults: exact) }
    }

    @Test func nestedValuesTakeDefaults() throws {
        let json: JSONRepresentation = [
            "cards": [["name": "A"]],
            "pinned": ["name": "B"],
            "lookup": ["k": ["name": "C"]],
            "flagged": ["name": "D"],
        ]
        let board = try json.decode(Board.self, defaults: defaults)
        #expect(board.cards == [Settings(name: "A", isPinned: false, count: 0, tags: [])])
        #expect(board.pinned?.name == "B")
        #expect(board.lookup["k"]?.name == "C")
        #expect(board.flagged.name == "D")
        #expect(board.isShared == false, "Annotations do not change which default applies.")
    }

    @Test func valuesJSONDecoderReadsItselfStillDecode() throws {
        let attachment = Attachment(data: Data([1, 2]), chunks: [Data([3])], link: URL(string: "https://example.com/a")!, amount: Decimal(string: "0.1")!, count: 4)
        var json = try JSONRepresentation(attachment)
        json[["count"]] = nil
        var expected = attachment
        expected.count = 0
        #expect(try json.decode(Attachment.self, defaults: defaults) == expected)
    }

    @Test func jsonDecoderKeepsItsStrategiesAndUserInfo() throws {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        decoder.userInfo[.source] = "test"
        let log = try decoder.decode(Log.self, from: Data(#"{"stamp":{"at":86400}}"#.utf8), defaults: defaults)
        #expect(log.stamp.at == Date(timeIntervalSince1970: 86400))
        #expect(log.stamp.source == "test")
        #expect(log.count == 0)
    }

    @Test func containsAgreesWithDecode() throws {
        let schema = try JSONSchema(for: Settings.self)
        let old: JSONRepresentation = ["name": "A"]
        #expect(!schema.contains(old))
        #expect(schema.contains(old, defaults: defaults))
        #expect(!schema.contains(old, defaults: [.boolean: false]), "Every missing required property needs a default.")

        let wrong: JSONSchema.Defaults = [.boolean: 0, .integer(): 0, .string(): "", .array(.string()): []]
        #expect(!schema.contains(old, defaults: wrong), "A default must fit its schema.")
        #expect(throws: DecodingError.self) { try old.decode(Settings.self, defaults: wrong) }

        #expect(schema.contains(["name": "A", "isPinned": true, "count": 1, "tags": []], defaults: [:]), "No defaults is contains(_:).")
        #expect(!schema.contains(["name": "A", "isPinned": .null, "count": 1, "tags": []], defaults: defaults), "Only a missing property takes a default.")
    }

    @Test func aReaderWithDefaultsReadsAnOlderWriter() throws {
        let saved = try JSONSchema(for: SettingsV1.self)
        let current = try JSONSchema(for: Settings.self)
        #expect(!current.isSuperset(of: saved))
        #expect(current.isSuperset(of: saved, defaults: defaults))
        #expect(!current.isSuperset(of: saved, defaults: [.boolean: false]))
        #expect(saved.isSuperset(of: current, defaults: defaults))
    }

    @Test func aWholeValueIsBuiltFromDefaults() throws {
        let schema = try JSONSchema(for: Settings.self)
        let expected: JSONRepresentation = ["name": "", "isPinned": false, "count": 0, "tags": []]
        let built = JSONRepresentation(for: schema, defaults: defaults)
        #expect(built == expected, "Optional properties are left out.")
        #expect(try built?.decode(Settings.self) == Settings(name: "", isPinned: false, count: 0, tags: []))

        let nested: JSONSchema = .object([(key: "settings", value: schema)])
        #expect(JSONRepresentation(for: nested, defaults: defaults) == ["settings": expected])
        let entry = try JSONSchema(for: Entry.self)
        #expect(JSONRepresentation(for: entry, defaults: defaults) == nil, "A Date has no default.")
        #expect(JSONRepresentation(for: .optional(.boolean), defaults: [:]) == .null)
    }
}
