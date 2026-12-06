import Foundation
import Testing
@testable import Versioning

private struct Card: Codable {
    var title: String
    var rank: Int
    var subtitle: String?
    var isPinned: Bool

    var isUnpinned: Bool { !isPinned }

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

    @Test func aComputedBoolIsNeverReadAsItsOpposite() {
        #expect(filter(#Predicate { $0.isUnpinned }) == nil, "It must not become @.isPinned == true.")
        #expect(filter(#Predicate { !$0.isUnpinned }) == nil)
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

    @Test func largeIntegersOrderExactly() {
        let rank = JSONRepresentation.Path("$.rank")!
        let value = JSONRepresentation.object([("rank", .number("9007199254740993"))])
        #expect(JSONFilter.comparison(rank, .greater, .number("9007199254740992")).matches(value), "A Double would call these equal.")
        #expect(!JSONFilter.comparison(rank, .equal, .number("9007199254740992")).matches(value))
        #expect(JSONFilter.comparison(rank, .less, .number("9223372036854775807")).matches(value))
    }

    @Test func stringsCompareByScalarAsSQLiteDoes() {
        let name = JSONRepresentation.Path("$.name")!
        let composed = JSONRepresentation.object([("name", .string("\u{E9}"))])
        let decomposed = JSONRepresentation.object([("name", .string("e\u{301}"))])
        #expect(JSONFilter.comparison(name, .equal, .string("\u{E9}")).matches(composed))
        #expect(!JSONFilter.comparison(name, .equal, .string("\u{E9}")).matches(decomposed), "Swift's == calls these equal, SQLite does not.")
        #expect(JSONFilter.comparison(name, .less, .string("\u{E9}")).matches(decomposed), "U+0065 sorts before U+00E9.")
        #expect(JSONFilter.comparison(name, .less, .string("a")).matches(.object([("name", .string("B"))])), "Uppercase sorts first, by scalar.")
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
