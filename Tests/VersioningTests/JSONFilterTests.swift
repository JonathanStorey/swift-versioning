import Foundation
import Testing
@testable import Versioning

private struct Card: Codable {
    struct Stop: Codable {
        var city: String
        var isOpen: Bool
    }

    struct Address: Codable {
        var city: String
    }

    var title: String
    var rank: Int
    var subtitle: String?
    var isPinned: Bool
    var labels: [String]
    var stops: [Stop]
    var address: Address?

    var isUnpinned: Bool { !isPinned }
    var loudTitle: String { title.uppercased() }

    enum CodingKeys: String, CodingKey {
        case rank, subtitle, isPinned, labels, stops, address
        case title = "name"
    }
}

/// A trip whose stops are a collection wrapping an array, and whose cities are a set.
private struct Trip: Codable {
    /// Stops in order, encoded as a plain array.
    struct Stops: RandomAccessCollection, Codable {
        var elements: [Card.Stop]
        var startIndex: Int { elements.startIndex }
        var endIndex: Int { elements.endIndex }
        subscript(position: Int) -> Card.Stop { elements[position] }

        init(from decoder: any Decoder) throws {
            elements = try decoder.singleValueContainer().decode([Card.Stop].self)
        }

        func encode(to encoder: any Encoder) throws {
            var container = encoder.singleValueContainer()
            try container.encode(elements)
        }
    }

    var stops: Stops
    var cities: Set<String>
}

/// `JSONFilter.init(_:)` translates a Foundation predicate into a filter on stored JSON.
struct JSONFilterTests {
    private func filter(_ predicate: Predicate<Card>) -> String? {
        JSONFilter(predicate)?.description
    }

    @Test func comparisonsUseStoredKeys() {
        #expect(filter(#Predicate { $0.title == "A" }) == #"@.name == "A""#)
        #expect(filter(#Predicate { $0.title != "A" }) == #"@.name != "A""#)
        #expect(filter(#Predicate { $0.rank < 2 }) == "@.rank < 2")
        #expect(filter(#Predicate { $0.rank <= 2 }) == "@.rank <= 2")
        #expect(filter(#Predicate { $0.rank > 2 }) == "@.rank > 2")
        #expect(filter(#Predicate { $0.rank >= 2 }) == "@.rank >= 2")
    }

    @Test func constantOnTheLeftSwapsTheOperator() {
        #expect(filter(#Predicate { 2 < $0.rank }) == "@.rank > 2")
        #expect(filter(#Predicate { "A" == $0.title }) == #"@.name == "A""#)
    }

    @Test func conditionsCombine() {
        #expect(filter(#Predicate { $0.title == "A" && $0.rank > 2 }) == #"(@.name == "A" && @.rank > 2)"#)
        #expect(filter(#Predicate { $0.title == "A" || $0.rank > 2 }) == #"(@.name == "A" || @.rank > 2)"#)
        #expect(filter(#Predicate { !($0.rank > 2) }) == "!(@.rank > 2)")
    }

    @Test func nilAndBooleans() {
        #expect(filter(#Predicate { $0.subtitle == nil }) == "@.subtitle == null")
        #expect(filter(#Predicate { $0.isPinned }) == "@.isPinned == true")
        #expect(filter(#Predicate { !$0.isPinned }) == "!(@.isPinned == true)")
        #expect(filter(#Predicate { $0.isPinned == false }) == "@.isPinned == false")
    }

    @Test func computedPropertiesThatDeriveAValueDoNotTranslate() {
        #expect(filter(#Predicate { $0.isUnpinned }) == nil, "It must not become @.isPinned == true.")
        #expect(filter(#Predicate { !$0.isUnpinned }) == nil)
        #expect(filter(#Predicate { $0.loudTitle == "A" }) == nil, "It must not become @.name == \"A\".")
        #expect(filter(#Predicate { $0.rank > 0 && $0.isUnpinned }) == nil, "One part that does not translate gives nil.")
    }

    @Test func aConstantListBecomesEqualities() {
        let ranks = [1, 2, 3]
        #expect(filter(#Predicate { ranks.contains($0.rank) }) == "((@.rank == 1 || @.rank == 2) || @.rank == 3)")
        let one = ["A"]
        #expect(filter(#Predicate { one.contains($0.title) }) == #"@.name == "A""#)
        let none: [Int] = []
        #expect(filter(#Predicate { none.contains($0.rank) }) == "false")
        #expect(filter(#Predicate { !none.contains($0.rank) }) == "!false")
    }

    @Test func aStoredListContainsAConstant() {
        #expect(filter(#Predicate { $0.labels.contains("A") }) == #"@.labels[?@ == "A"]"#)
        #expect(filter(#Predicate { !$0.labels.contains("A") }) == #"!@.labels[?@ == "A"]"#)
    }

    @Test func anElementMeetsACondition() {
        #expect(filter(#Predicate { $0.labels.contains { $0 == "A" } }) == #"@.labels[?@ == "A"]"#)
        #expect(filter(#Predicate { $0.stops.contains { $0.city == "Austin" } }) == #"@.stops[?@.city == "Austin"]"#)
        #expect(filter(#Predicate { $0.stops.contains { $0.isOpen } }) == "@.stops[?@.isOpen == true]")
        #expect(filter(#Predicate { $0.stops.contains { $0.isOpen && $0.city != "Austin" } })
            == #"@.stops[?(@.isOpen == true && @.city != "Austin")]"#)
        #expect(filter(#Predicate { $0.rank > 2 && $0.stops.contains { $0.isOpen } }) == "(@.rank > 2 && @.stops[?@.isOpen == true])")
    }

    @Test func anElementOfAnyOrderedCollectionMeetsACondition() {
        #expect(JSONFilter(#Predicate<Trip> { $0.stops.contains { $0.isOpen } })?.description == "@.stops[?@.isOpen == true]")
        #expect(JSONFilter(#Predicate<Trip> { $0.cities.contains { $0 == "Austin" } }) == nil, "A set has no first element.")
    }

    @Test func anElementConditionReadsOnlyTheElement() {
        #expect(filter(#Predicate { card in card.stops.contains { stop in stop.isOpen && card.isPinned } }) == nil)
    }

    @Test func optionalChainingReadsThrough() {
        #expect(filter(#Predicate { $0.address?.city == "Austin" }) == #"@.address.city == "Austin""#)
        #expect(filter(#Predicate { $0.address?.city == nil }) == "@.address.city == null")
        #expect(JSONRepresentation.Path(keyPath: \Card.address?.city)?.description == "$.address.city")
    }

    @Test func stringMethodsTestAStoredString() {
        let search = "A"
        #expect(filter(#Predicate { $0.title.contains(search) }) == #"contains(@.name, "A")"#)
        #expect(filter(#Predicate { $0.title.starts(with: "A") }) == #"starts_with(@.name, "A")"#)
        #expect(filter(#Predicate { !$0.title.contains("A") }) == #"!contains(@.name, "A")"#)
        #expect(filter(#Predicate { $0.rank > 2 && $0.title.contains("A") }) == #"(@.rank > 2 && contains(@.name, "A"))"#)
        #expect(filter(#Predicate { $0.address?.city.contains("A") == true }) == nil, "Optional chaining into a method does not translate.")
    }

    @Test func anElementStringMeetsAStringMethod() {
        #expect(filter(#Predicate { $0.labels.contains { $0.starts(with: "A") } }) == #"@.labels[?starts_with(@, "A")]"#)
        #expect(filter(#Predicate { $0.stops.contains { $0.city.contains("A") } }) == #"@.stops[?contains(@.city, "A")]"#)
    }

    @Test func stringMethodsNeedAStoredStringAndAConstant() {
        #expect(filter(#Predicate { $0.title.contains($0.title) }) == nil)
        #expect(filter(#Predicate { "Austin".contains($0.title) }) == nil, "The constant must be the argument.")
        #expect(filter(#Predicate { $0.loudTitle.contains("A") }) == nil, "A computed string is not stored.")
        #expect(filter(#Predicate { $0.labels.starts(with: ["A"]) }) == nil, "Only a string is tested with a method.")
    }

    #if canImport(Darwin)
    @Test func localizedStandardContainsTranslatesOnApplePlatforms() {
        #expect(filter(#Predicate { $0.title.localizedStandardContains("a") }) == #"localized_standard_contains(@.name, "a")"#)
    }
    #endif

    @Test func unsupportedPredicatesGiveNil() {
        #expect(filter(#Predicate { $0.title == $0.title }) == nil)
        #expect(filter(#Predicate { $0.title.count > 2 }) == nil)
        #expect(filter(#Predicate { $0.rank > 2 && $0.title.isEmpty }) == nil)
    }

    @Test func keyPathsAreCachedOnce() {
        let first = JSONRepresentation.Path(keyPath: \Card.title)
        #expect(first?.description == "$.name")
        #expect(JSONRepresentation.Path(keyPath: \Card.title) == first)
        #expect(JSONRepresentation.Path(keyPath: \Card.subtitle)?.description == "$.subtitle")
    }
}
