import Foundation
import Testing
@testable import Versioning

private struct Address: Codable {
    var city: String
    var zip: Int?
    var isHome: Bool
}

private enum Mood: String, Codable, CaseIterable {
    case calm, busy
}

private enum Only: String, Codable, CaseIterable {
    case one
}

private struct Note: Codable {
    var id: UUID
    var title: String
    var isPinned: Bool
    var isArchived: Bool
    var mood: Mood
    var only: Only
    var address: Address
    var stops: [Address]
    var tags: [String]
    var counts: [String: Int]
    var flags: [Bool]

    var wordCount: Int { title.split(separator: " ").count }
    var heading: String { title }
    var isUnpinned: Bool { !isPinned }
    var isEither: Bool { isPinned || isArchived }
    var isBusy: Bool { mood == .busy }
    var home: Address { Address(city: address.city, zip: address.zip, isHome: !address.isHome) }

    enum CodingKeys: String, CodingKey {
        case id, isPinned, isArchived, mood, only, address, stops, tags, counts, flags
        case title = "name"
    }
}

/// `JSONRepresentation.Path(keyPath:)` finds where a key path's value is stored.
struct PathKeyPathTests {
    private func path(_ keyPath: PartialKeyPath<Note>) -> String? {
        JSONRepresentation.Path(keyPath: keyPath)?.description
    }

    @Test func scalarsFollowTheirCodingKeys() {
        #expect(path(\.id) == "$.id")
        #expect(path(\.title) == "$.name", "The path follows CodingKeys.")
        #expect(path(\.address.city) == "$.address.city")
        #expect(path(\.address.zip) == "$.address.zip")
        #expect(path(\.stops[0].city) == "$.stops[0].city")
    }

    @Test func boolsAndEnumsAreFoundByFlipping() {
        #expect(path(\.isPinned) == "$.isPinned")
        #expect(path(\.isArchived) == "$.isArchived", "Two Bools are told apart.")
        #expect(path(\.address.isHome) == "$.address.isHome")
        #expect(path(\.mood) == "$.mood")
    }

    @Test func containersAreFoundThroughWhatTheyHold() {
        #expect(path(\.address) == "$.address")
        #expect(path(\.stops) == "$.stops")
        #expect(path(\.tags) == "$.tags")
        #expect(path(\.counts) == "$.counts")
        #expect(path(\.flags) == "$.flags", "An array of Bools is found by flipping its element.")
        #expect(path(\.self) == "$")
    }

    @Test func computedPropertiesHaveNoPath() {
        #expect(path(\.wordCount) == nil)
        #expect(path(\.title.count) == nil)
    }

    @Test func aComputedPropertyReturningAStoredOneFindsIt() {
        #expect(path(\.heading) == "$.name")
    }

    @Test func aValueDerivedFromStoredOnesHasNoPath() {
        #expect(path(\.isUnpinned) == nil, "Its opposite is stored, so it must not find $.isPinned.")
        #expect(path(\.isEither) == nil, "Two stored values change it, so neither path is its own.")
        #expect(path(\.isBusy) == nil, "It changes with $.mood, but a Bool is not stored there.")
        #expect(path(\.home) == nil, "One value inside is stored, another is its opposite.")
    }

    @Test func aValueThatCannotBeToldApartHasNoPath() {
        #expect(path(\.only) == nil, "An enum with one case never changes.")
    }

    @Test func anEnumWhoseCaseEqualsAnotherPlaceholderIsFound() {
        #expect(JSONRepresentation.Path(keyPath: \Ticket.level)?.description == "$.level", "Its first case is 1, as id's unique number was, and its own unique number is not a case.")
        #expect(JSONRepresentation.Path(keyPath: \Ticket.word)?.description == "$.word", "Its first case is title's unique string.")
        #expect(JSONRepresentation.Path(keyPath: \Ticket.id)?.description == "$.id")
        #expect(JSONRepresentation.Path(keyPath: \Ticket.title)?.description == "$.title")
        #expect(JSONRepresentation.Path(keyPath: \Ticket.count)?.description == "$.count")
    }
}

/// Each enum's first case equals a unique placeholder handed out before it.
private struct Ticket: Codable {
    enum Level: Int, Codable, CaseIterable {
        case low = 1, high = 10
    }

    enum Word: String, Codable, CaseIterable {
        case first = "uNIQUE2", second
    }

    var id: Int
    var title: String
    var level: Level
    var word: Word
    var count: Int
}
