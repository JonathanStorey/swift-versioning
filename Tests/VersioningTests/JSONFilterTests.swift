import Foundation
import Testing
@testable import Versioning

private struct Card: Codable {
    var title: String
    var rank: Int
    var subtitle: String?
    var isPinned: Bool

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

    @Test func unsupportedPredicatesGiveNil() {
        #expect(filter(#Predicate { $0.title == $0.title }) == nil)
        #expect(filter(#Predicate { $0.title.contains("A") }) == nil)
        #expect(filter(#Predicate { $0.rank > 2 && $0.title.contains("A") }) == nil)
    }

    @Test func matchesJSON() throws {
        let json = try JSONRepresentation(Card(title: "B", rank: 3, subtitle: nil, isPinned: true))
        let matching: [Predicate<Card>] = [
            #Predicate { $0.title == "B" && $0.rank > 2 },
            #Predicate { $0.rank >= 3 && $0.rank <= 3 },
            #Predicate { $0.title > "A" },
            #Predicate { $0.subtitle == nil },
            #Predicate { $0.isPinned || $0.rank == 0 },
        ]
        let failing: [Predicate<Card>] = [
            #Predicate { $0.title == "A" },
            #Predicate { $0.rank < 3 },
            #Predicate { !$0.isPinned },
            #Predicate { $0.subtitle != nil },
        ]
        for predicate in matching {
            #expect(JSONFilter(predicate)?.matches(json) == true)
        }
        for predicate in failing {
            #expect(JSONFilter(predicate)?.matches(json) == false)
        }
    }

    @Test func numbersCompareByValue() {
        let filter = JSONFilter.comparison(JSONRepresentation.Path("$.rank")!, .equal, .number("3"))
        #expect(filter.matches(.object([("rank", .number("3.0"))])))
        #expect(!JSONFilter.comparison(JSONRepresentation.Path("$.rank")!, .less, .string("4"))
            .matches(.object([("rank", .number("3"))])))
    }

    @Test func keyPathsAreCachedOnce() {
        let first = JSONRepresentation.Path(keyPath: \Card.title)
        #expect(first?.description == "$.name")
        #expect(JSONRepresentation.Path(keyPath: \Card.title) == first)
        #expect(JSONRepresentation.Path(keyPath: \Card.subtitle)?.description == "$.subtitle")
    }
}
