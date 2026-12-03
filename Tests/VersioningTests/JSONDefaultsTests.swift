import Foundation
import Testing
@testable import Versioning

private enum Mood: String, Codable, CaseIterable { case calm, busy }

/// A type after it gained a property of each kind a literal can fill.
private struct Settings: Codable, Equatable {
    var name: String
    var isPinned: Bool
    var count: Int
    var ratio: Double
    var scale: Float
    var amount: Decimal
    var level: UInt8
    var tags: [String]
    var labels: Set<String>
    var scores: [String: Int]
    var subtitle: String?
}

/// Properties whose types have no literal.
private struct Entry: Codable {
    var edited: Date
    var mood: Mood
    var id: UUID
    var link: URL
}

/// Text that rejects being empty, and would stop the process if its literal initializer were called with `""`.
private struct Name: Codable, ExpressibleByStringLiteral {
    var text: String

    init(stringLiteral value: String) {
        precondition(!value.isEmpty)
        text = value
    }

    init(from decoder: any Decoder) throws {
        text = try decoder.singleValueContainer().decode(String.self)
        guard !text.isEmpty else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "A name cannot be empty."))
        }
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(text)
    }
}

private struct Person: Codable {
    var name: Name
}

/// A wrapper that annotates its value's schema and leaves its JSON as it is.
@propertyWrapper private struct Flagged<Value: Codable>: JSONAnnotatedWrapper {
    static var annotations: Set<JSONAnnotation> { [.deprecated] }
    var wrappedValue: Value

    init(wrappedValue: Value) { self.wrappedValue = wrappedValue }
}

private struct Card: Codable, Equatable {
    var title: String
    var isDone: Bool
}

/// `Card` held every way a value can be nested.
private struct Board: Codable {
    var cards: [Card]
    var pinned: Card?
    var lookup: [String: Card]
    @Flagged var flagged: Card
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

/// A type that supplies its own default.
private struct Layout: Codable, Equatable, JSONDefaultable {
    var columns: Int
    static var defaultValue: Layout { Layout(columns: 1) }
}

/// A count written as a bare number, which `.numbers` could fill, but which supplies its own default.
private struct Count: Codable, Equatable, ExpressibleByIntegerLiteral, JSONDefaultable {
    var value: Int
    static var defaultValue: Count { Count(value: 7) }

    init(value: Int) { self.value = value }
    init(integerLiteral value: Int) { self.value = value }
    init(from decoder: any Decoder) throws { value = try decoder.singleValueContainer().decode(Int.self) }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(value)
    }
}

private struct Page: Codable {
    var title: String
    var layout: Layout
    var count: Count
    @Flagged var flaggedLayout: Layout
}

/// The kinds that cannot be mistaken for real data.
private let empty: JSONDefaults = [.booleans, .numbers, .strings, .collections]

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

@Suite struct JSONDefaultsTests {
    private let old: JSONRepresentation = ["name": "A"]

    @Test func aMissingPropertyTakesItsEmptyValue() throws {
        #expect(throwsKeyNotFound { _ = try old.decode(Settings.self) })
        let settings = try old.decode(Settings.self, defaults: empty)
        #expect(settings == Settings(name: "A", isPinned: false, count: 0, ratio: 0, scale: 0, amount: 0, level: 0, tags: [], labels: [], scores: [:]))
    }

    @Test func onlyTheChosenKindsFill() throws {
        #expect(throwsKeyNotFound { _ = try old.decode(Settings.self, defaults: [.strings, .collections]) }, "A Bool is not a string or a collection.")
        #expect(throwsKeyNotFound { _ = try old.decode(Settings.self, defaults: []) }, "No kinds is decode(_:).")

        var json = try JSONRepresentation(Settings(name: "A", isPinned: true, count: 1, ratio: 1, scale: 1, amount: 1, level: 1, tags: ["x"], labels: ["y"], scores: ["z": 1]))
        json[["tags"]] = nil
        json[["scores"]] = nil
        let settings = try json.decode(Settings.self, defaults: .collections)
        #expect(settings.tags.isEmpty && settings.scores.isEmpty && settings.isPinned)
    }

    @Test func typesNoKindCoversStayRequired() throws {
        let entry: JSONRepresentation = ["edited": 0, "mood": "calm", "id": "E621E1F8-C36C-495A-93FC-0C247A3E6E5F", "link": "https://example.com"]
        _ = try entry.decode(Entry.self)
        for key in ["edited", "mood", "id", "link"] {
            var json = entry
            json[[.key(key)]] = nil
            #expect(throwsKeyNotFound { _ = try json.decode(Entry.self, defaults: empty) }, "\(key) is not filled.")
        }
        for key in ["mood", "link"] {
            var json = entry
            json[[.key(key)]] = nil
            #expect(throwsKeyNotFound { _ = try json.decode(Entry.self, defaults: [.booleans, .numbers, .strings, .collections, .dates, .uuids]) }, "\(key) has no kind.")
        }
    }

    @Test func onlyDatesAndUUIDsFillDatesAndUUIDs() throws {
        let entry: JSONRepresentation = ["mood": "calm", "link": "https://example.com"]
        #expect(throwsKeyNotFound { _ = try entry.decode(Entry.self, defaults: [.numbers, .strings]) }, "A Date is a JSON number, but not a number kind.")
        #expect(throwsKeyNotFound { _ = try entry.decode(Entry.self, defaults: [.numbers, .strings, .dates]) }, "A UUID is a JSON string, but not a string kind.")
        let filled = try entry.decode(Entry.self, defaults: [.dates, .uuids])
        #expect(filled.edited == .distantPast)
        #expect(filled.id == UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)))
    }

    @Test func aTypeSuppliesItsOwnDefault() throws {
        let json: JSONRepresentation = ["title": "A"]
        #expect(throwsKeyNotFound { _ = try json.decode(Page.self) }, "decode(_:) never fills.")
        let page = try json.decode(Page.self, defaults: [])
        #expect(page.layout == Layout(columns: 1))
        #expect(page.flaggedLayout == Layout(columns: 1), "A wrapper takes its value's own default.")
        #expect(try json.decode(Page.self, defaults: .numbers).count == Count(value: 7), "A type's own default comes before its kind.")
    }

    @Test func aTypeThatRejectsTheEmptyLiteralGetsNoDefault() {
        #expect(throwsKeyNotFound { _ = try JSONRepresentation.object([]).decode(Person.self, defaults: empty) })
    }

    @Test func aWrittenValueIsNeverReplaced() throws {
        #expect(throws: DecodingError.self, "A value of the wrong type still fails.") {
            try (["name": "A", "isPinned": "yes"] as JSONRepresentation).decode(Settings.self, defaults: empty)
        }
        #expect(throws: DecodingError.self, "A required null still fails.") {
            try (["name": .null] as JSONRepresentation).decode(Settings.self, defaults: empty)
        }
        let newer: JSONRepresentation = ["edited": 0, "mood": "sleepy", "id": "E621E1F8-C36C-495A-93FC-0C247A3E6E5F", "link": "https://example.com"]
        #expect(throws: DecodingError.self, "An unknown enum case still fails.") { try newer.decode(Entry.self, defaults: empty) }
    }

    @Test func nestedValuesFill() throws {
        let json: JSONRepresentation = [
            "cards": [["title": "A"]],
            "pinned": ["title": "B"],
            "lookup": ["k": ["title": "C"]],
            "flagged": ["title": "D"],
        ]
        let board = try json.decode(Board.self, defaults: empty)
        #expect(board.cards == [Card(title: "A", isDone: false)])
        #expect(board.pinned == Card(title: "B", isDone: false))
        #expect(board.lookup["k"] == Card(title: "C", isDone: false))
        #expect(board.flagged == Card(title: "D", isDone: false))
        #expect(board.isShared == false, "A wrapper takes its value's default.")
    }

    @Test func valuesJSONDecoderReadsItselfStillDecode() throws {
        let attachment = Attachment(data: Data([1, 2]), chunks: [Data([3])], link: URL(string: "https://example.com/a")!, amount: Decimal(string: "0.1")!, count: 4)
        var json = try JSONRepresentation(attachment)
        json[["count"]] = nil
        var expected = attachment
        expected.count = 0
        #expect(try json.decode(Attachment.self, defaults: empty) == expected)

        json[["data"]] = nil
        expected.data = Data()
        #expect(try json.decode(Attachment.self, defaults: [.collections, .numbers]) == expected, "Data is an empty collection.")
    }

    @Test func jsonDecoderKeepsItsStrategiesAndUserInfo() throws {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        decoder.userInfo[.source] = "test"
        let log = try decoder.decode(Log.self, from: Data(#"{"stamp":{"at":86400}}"#.utf8), defaults: empty)
        #expect(log.stamp.at == Date(timeIntervalSince1970: 86400))
        #expect(log.stamp.source == "test")
        #expect(log.count == 0)
    }
}
