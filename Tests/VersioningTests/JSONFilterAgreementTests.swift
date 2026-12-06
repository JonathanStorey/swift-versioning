import Foundation
import Testing
@testable import Versioning

private struct Item: Codable {
    enum Priority: String, Codable, CaseIterable {
        case low, high
    }

    struct Place: Codable {
        var city: String
        var isOpen: Bool
    }

    var id: UUID
    var title: String
    var subtitle: String?
    var rank: Int
    var big: Int64
    var score: Double
    var isPinned: Bool
    var isArchived: Bool
    var priority: Priority
    var due: Date
    var place: Place

    var isUnpinned: Bool { !isPinned }
    var isEither: Bool { isPinned || isArchived }
    var isUrgent: Bool { priority == .high }
    var loudTitle: String { title.uppercased() }

    enum CodingKeys: String, CodingKey {
        case id, subtitle, rank, big, score, isPinned, isArchived, priority, due, place
        case title = "name"
    }
}

/// `JSONFilter.matches(_:)` on an item's JSON agrees with `Predicate.evaluate(_:)` on the item, for every translation.
struct JSONFilterAgreementTests {
    /// Values at the edges: missing optionals, zero and negatives, integers past `Double`'s precision, empty and
    /// non-ASCII text, the earliest and latest dates, and every enum case.
    private static let items: [Item] = {
        let start = Date(timeIntervalSinceReferenceDate: 0)
        var items: [Item] = []
        let titles = ["", "A", "B", "a", "b", "\u{E9}", "Zebra", "\u{1F600}"]
        let ranks = [Int.min, -1, 0, 1, 2, 3, 42, Int.max]
        let bigs: [Int64] = [0, 9_007_199_254_740_992, 9_007_199_254_740_993, Int64.max]
        for (index, title) in titles.enumerated() {
            items.append(Item(
                id: UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", index))!,
                title: title,
                subtitle: index.isMultiple(of: 2) ? nil : title,
                rank: ranks[index % ranks.count],
                big: bigs[index % bigs.count],
                score: [-1.5, 0, 0.25, 1e300][index % 4],
                isPinned: index.isMultiple(of: 2),
                isArchived: index.isMultiple(of: 3),
                priority: index.isMultiple(of: 2) ? .low : .high,
                due: [Date.distantPast, start, Date.distantFuture][index % 3],
                place: Item.Place(city: index < 4 ? "Austin" : "Boston", isOpen: index.isMultiple(of: 3))
            ))
        }
        return items
    }()

    /// Every operator in both orders, logic nested three deep, `nil` checks and constant lists.
    private static let predicates: [Predicate<Item>] = {
        let high = Item.Priority.high
        let cutoff = Date(timeIntervalSinceReferenceDate: 0)
        let edge: Int64 = 9_007_199_254_740_992
        let ranks = [0, 2, 42]
        let none: [Int] = []
        let titles = ["A", "\u{E9}"]
        let first = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
        return [
            #Predicate { $0.title == "A" },
            #Predicate { $0.title != "A" },
            #Predicate { $0.title < "b" },
            #Predicate { "b" <= $0.title },
            #Predicate { $0.title > "" },
            #Predicate { $0.subtitle == nil },
            #Predicate { $0.subtitle != nil },
            #Predicate { $0.rank < 0 },
            #Predicate { $0.rank >= 2 },
            #Predicate { 3 > $0.rank },
            #Predicate { $0.big > edge },
            #Predicate { $0.big == edge },
            #Predicate { $0.score <= 0.25 },
            #Predicate { $0.isPinned },
            #Predicate { !$0.isPinned },
            #Predicate { $0.isPinned == false },
            #Predicate { $0.priority == high },
            #Predicate { $0.priority != high },
            #Predicate { $0.due < cutoff },
            #Predicate { $0.due >= cutoff },
            #Predicate { $0.id == first },
            #Predicate { $0.place.city == "Austin" },
            #Predicate { $0.place.isOpen },
            #Predicate { ranks.contains($0.rank) },
            #Predicate { none.contains($0.rank) },
            #Predicate { titles.contains($0.title) },
            #Predicate { $0.isPinned && ($0.rank > 0 || !($0.title == "A" && $0.place.isOpen)) },
            #Predicate { !($0.isArchived || $0.subtitle == nil) && $0.big >= edge },
        ]
    }()

    @Test func everyTranslationMatchesWhatThePredicateAccepts() throws {
        for predicate in Self.predicates {
            let filter = try #require(JSONFilter(predicate))
            for item in Self.items {
                let json = try JSONRepresentation(item)
                #expect(try filter.matches(json) == predicate.evaluate(item), "\(filter) on \(json)")
            }
        }
    }

    @Test func computedPropertiesThatDeriveAValueDoNotTranslate() {
        #expect(JSONFilter(#Predicate<Item> { $0.isUnpinned }) == nil)
        #expect(JSONFilter(#Predicate<Item> { $0.isEither }) == nil)
        #expect(JSONFilter(#Predicate<Item> { $0.isUrgent }) == nil)
        #expect(JSONFilter(#Predicate<Item> { $0.loudTitle == "A" }) == nil)
        #expect(JSONFilter(#Predicate<Item> { $0.rank > 0 && $0.isUnpinned }) == nil, "One part that does not translate gives nil.")
    }

    @Test func decomposedTextIsTheOneIntendedDifference() throws {
        var item = Self.items[0]
        item.title = "e\u{301}"
        let predicate = #Predicate<Item> { $0.title == "\u{E9}" }
        #expect(try predicate.evaluate(item), "Swift's == normalizes.")
        #expect(try JSONFilter(predicate)?.matches(JSONRepresentation(item)) == false, "matches compares scalars, as SQLite does.")
    }
}
