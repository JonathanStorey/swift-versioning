import Foundation
import Testing
@testable import Versioning

private struct Card: Codable {
    var title: String
    var rank: Int
    var subtitle: String?
    var isPinned: Bool

    var isUnpinned: Bool { !isPinned }
    var loudTitle: String { title.uppercased() }

    enum CodingKeys: String, CodingKey {
        case rank, subtitle, isPinned
        case title = "name"
    }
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

    @Test func unsupportedPredicatesGiveNil() {
        #expect(filter(#Predicate { $0.title == $0.title }) == nil)
        #expect(filter(#Predicate { $0.title.contains("A") }) == nil)
        #expect(filter(#Predicate { $0.rank > 2 && $0.title.contains("A") }) == nil)
    }

    @Test func keyPathsAreCachedOnce() {
        let first = JSONRepresentation.Path(keyPath: \Card.title)
        #expect(first?.description == "$.name")
        #expect(JSONRepresentation.Path(keyPath: \Card.title) == first)
        #expect(JSONRepresentation.Path(keyPath: \Card.subtitle)?.description == "$.subtitle")
    }
}
