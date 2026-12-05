import Foundation
import Testing
@testable import Versioning

private struct Place: Codable {
    var city: String
    var zip: Int?
}

private struct Note: Codable, Equatable {
    var title: String
    var subtitle: String?
    var rank: Int
    var place: Place
    var tags: [String]

    var wordCount: Int { title.split(separator: " ").count }

    static func == (lhs: Note, rhs: Note) -> Bool {
        lhs.title == rhs.title && lhs.subtitle == rhs.subtitle && lhs.rank == rhs.rank
            && lhs.place.city == rhs.place.city && lhs.place.zip == rhs.place.zip && lhs.tags == rhs.tags
    }

    enum CodingKeys: String, CodingKey {
        case subtitle, rank, place, tags
        case title = "name"
    }
}

/// `JSONRepresentation[keyPath]` reads and writes one property of stored JSON.
struct KeyPathSubscriptTests {
    private let note = Note(title: "A", subtitle: nil, rank: 2, place: Place(city: "Austin", zip: nil), tags: ["x"])

    @Test func readsThroughCodingKeys() throws {
        let json = try JSONRepresentation(note)
        #expect(json[\Note.title] == "A")
        #expect(json[\Note.rank] == 2)
        #expect(json[\Note.place.city] == "Austin")
        #expect(json[\Note.tags] == ["x"])
    }

    @Test func missingOptionalReadsAsNil() throws {
        let json = try JSONRepresentation(note)
        let subtitle = json[\Note.subtitle]
        #expect(subtitle == .some(nil))
        #expect(json[\Note.place.zip] == .some(nil))
    }

    @Test func unstoredOrMismatchedValuesReadNil() throws {
        let json = try JSONRepresentation(note)
        #expect(json[\Note.wordCount] == nil)
        #expect(JSONRepresentation.object([("name", 3)])[\Note.title] == nil)
    }

    @Test func writesThroughCodingKeys() throws {
        var json = try JSONRepresentation(note)
        json[\Note.title] = "B"
        json[\Note.place.zip] = 78701
        json[\Note.subtitle] = "sub"
        var expected = note
        expected.title = "B"
        expected.place.zip = 78701
        expected.subtitle = "sub"
        #expect(try json.decode(Note.self) == expected)
        #expect(json["name"] == "B")
    }

    @Test func nilRemovesTheKey() throws {
        var json = try JSONRepresentation(note)
        json[\Note.subtitle] = "sub"
        json[\Note.subtitle] = .some(nil)
        #expect(json["subtitle"] == nil)
        json[\Note.rank] = nil
        #expect(json["rank"] == nil)
    }

    @Test func unstoredValuesWriteNothing() throws {
        var json = try JSONRepresentation(note)
        let before = json
        json[\Note.wordCount] = 5
        #expect(json == before)
    }
}
