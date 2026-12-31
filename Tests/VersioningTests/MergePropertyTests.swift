import Foundation
import Testing
@testable import Versioning

/// What holds for every merge, checked on thousands of random edits to one value with every shape that merges its own
/// way: identified arrays and sets, plain arrays and sets, dictionaries written both ways, counters, optionals, tuples
/// and a recursive type. Each check names the property that broke it.
@Suite struct MergePropertyTests {
    static let seeds: [UInt64] = [1, 2, 3, 4]
    /// Few enough for a debug build. `FUZZ_ROUNDS=20000 swift test -c release` looks harder.
    private let rounds: Int = ProcessInfo.processInfo.environment["FUZZ_ROUNDS"].flatMap { Int($0) } ?? 60

    /// Compares each merge as a typed value and as JSON, since the two are used apart.
    @Test(arguments: seeds) func everyMergeKeepsItsPromises(seed: UInt64) throws {
        var random = Random(generator: SplitMix64(seed: seed))
        for round in 0..<rounds {
            let base = random.document(), ours = random.edited(base), theirs = random.edited(base)
            let context: Comment = "seed \(seed), round \(round)\nbase \(try JSONRepresentation(base))\nours \(try JSONRepresentation(ours))\ntheirs \(try JSONRepresentation(theirs))"

            for side: KeepMerge<Document>? in [nil, .ours, .theirs] {
                let typed = Result { try DefaultMerge<Document>(favoring: side).merge(base: base, ours: ours, theirs: theirs) }
                let json = Result {
                    try DefaultMerge<JSONRepresentation>(favoring: side?.retyped(), for: Document.self)
                        .merge(base: JSONRepresentation(base), ours: JSONRepresentation(ours), theirs: JSONRepresentation(theirs))
                }
                switch (typed, json) {
                case let (.success(typed), .success(json)):
                    #expect(try json.decode(Document.self) == typed, "A value and its JSON merge alike. \(context)")
                    check(typed, base: base, ours: ours, theirs: theirs, context)
                case let (.failure(typed as MergeConflict), .failure(json as MergeConflict)):
                    #expect(side == nil, "A favored side settles every conflict. \(context)")
                    #expect(Set(typed.paths.map(\.first)) == Set(json.paths.map(\.first)), "A value and its JSON conflict alike. \(context)")
                default:
                    Issue.record("Only one of the typed merge and the JSON merge conflicts, favoring \(String(describing: side)). \(context)")
                }
            }

            // Which side is ours decides only the order of what each added.
            let swapped = try? DefaultMerge<Document>().merge(base: base, ours: theirs, theirs: ours)
            let merged = try? DefaultMerge<Document>().merge(base: base, ours: ours, theirs: theirs)
            #expect((merged == nil) == (swapped == nil), "\(context)")
            if let merged, let swapped {
                #expect(Set(merged.items) == Set(swapped.items) && merged.tags == swapped.tags && merged.counts == swapped.counts && merged.members == swapped.members, "\(context)")
            }

            #expect(try DefaultMerge<Document>().merge(base: base, ours: ours, theirs: base) == ours, "\(context)")
            #expect(try DefaultMerge<Document>().merge(base: base, ours: base, theirs: ours) == ours, "\(context)")
            #expect(try DefaultMerge<Document>().merge(ours: ours, theirs: ours) == ours, "\(context)")
            // Without a base, a favored side still settles everything, and no element is lost or kept twice.
            for side: KeepMerge<Document> in [.ours, .theirs] {
                let merged = try DefaultMerge<Document>(favoring: side).merge(ours: ours, theirs: theirs)
                #expect(Set(merged.items.map(\.id)) == Set((ours.items + theirs.items).map(\.id)), "\(context)")
                #expect(!merged.repeatsAnID, "\(context)")
            }
        }
    }

    private func check(_ merged: Document, base: Document, ours: Document, theirs: Document, _ context: Comment) {
        #expect(!merged.repeatsAnID, "No element is kept twice. \(context)")
        /// A property only one side changed keeps that side.
        func survives<Value: Equatable>(_ property: KeyPath<Document, Value>, _ name: String) {
            if theirs[keyPath: property] == base[keyPath: property] { #expect(merged[keyPath: property] == ours[keyPath: property], "\(name), changed by ours. \(context)") }
            if ours[keyPath: property] == base[keyPath: property] { #expect(merged[keyPath: property] == theirs[keyPath: property], "\(name), changed by theirs. \(context)") }
        }
        survives(\.title, "title")
        survives(\.priority, "priority")
        survives(\.items, "items")
        survives(\.optionalItems, "optionalItems")
        survives(\.members, "members")
        survives(\.tags, "tags")
        survives(\.lines, "lines")
        survives(\.byName, "byName")
        survives(\.byID, "byID")
        survives(\.likes, "likes")
        survives(\.counts, "counts")
        survives(\.range, "range")
        survives(\.tree, "tree")
        // An element only one side changed or added is in the merge as that side has it.
        let byID = { (items: [Item]) in Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }) }
        let (was, mine, yours, now) = (byID(base.items), byID(ours.items), byID(theirs.items), byID(merged.items))
        for id in Set(was.keys).union(mine.keys).union(yours.keys) {
            if yours[id] == was[id] { #expect(now[id] == mine[id], "Item \(id), changed by ours. \(context)") }
            if mine[id] == was[id] { #expect(now[id] == yours[id], "Item \(id), changed by theirs. \(context)") }
        }
        #expect(merged.likes.rawValue == ours.likes.rawValue + theirs.likes.rawValue - base.likes.rawValue, "Both sides' likes count. \(context)")
    }
}

// MARK: - The value

private struct Item: Codable, Hashable, Identifiable {
    var id: Int
    var text: String
    var count: Int
    var note: String?
}

private struct Likes: Codable, Hashable, RawRepresentable, Mergeable {
    var rawValue: Int

    func merging(with theirs: Likes, from base: Likes) throws(MergeConflict) -> Likes {
        try merging(with: theirs, from: base, using: .rawValue(.sum()))
    }
}

private struct Node: Codable, Hashable, Identifiable {
    var id: Int
    var name: String
    var children: [Node]
    var tags: Set<String>

    var repeatsAnID: Bool { Set(children.map(\.id)).count != children.count || children.contains(where: \.repeatsAnID) }
}

private struct Document: Codable, Hashable, Mergeable {
    var title: String
    var priority: Int?
    var items: [Item]
    var optionalItems: [Item]?
    var members: Set<Item>
    var tags: Set<Int>
    var lines: [String]
    var byName: [String: Item]
    var byID: [UUID: Int]
    var likes: Likes
    var counts: [String: Likes]
    var range: ClosedRange<Int>
    var tree: Node

    var repeatsAnID: Bool {
        [items, optionalItems ?? [], Array(members)].contains { Set($0.map(\.id)).count != $0.count } || tree.repeatsAnID
    }
}

private struct Random {
    var generator: SplitMix64
    static let ids: [UUID] = (1...4).map { UUID(uuidString: "00000000-0000-0000-0000-00000000000\($0)")! }

    mutating func below(_ limit: Int) -> Int { Int.random(in: 0..<limit, using: &generator) }
    mutating func pick(_ texts: [String]) -> String { texts[below(texts.count)] }
    mutating func coin() -> Bool { Bool.random(using: &generator) }

    mutating func item(_ id: Int) -> Item {
        Item(id: id, text: pick(["x", "y", "z"]), count: below(3), note: coin() ? nil : "note")
    }

    mutating func items() -> [Item] {
        var items: [Item] = []
        for id in 0..<5 where coin() { items.append(item(id)) }
        return items.shuffled(using: &generator)
    }

    mutating func node(_ id: Int, depth: Int) -> Node {
        var children: [Node] = []
        if depth > 0 { for id in 0..<3 where coin() { children.append(node(id, depth: depth - 1)) } }
        return Node(id: id, name: pick(["x", "y"]), children: children, tags: coin() ? ["p", "q"] : ["q"])
    }

    mutating func document() -> Document {
        var byID: [UUID: Int] = [:]
        for id in Self.ids where coin() { byID[id] = below(3) }
        return Document(
            title: pick(["a", "b"]), priority: coin() ? nil : below(3), items: items(), optionalItems: coin() ? nil : items(), members: Set(items()),
            tags: Set((0..<4).filter { _ in Bool.random(using: &generator) }), lines: (0..<below(4)).map { "\($0)" }, byName: ["k": item(0), "l": item(1)], byID: byID,
            likes: Likes(rawValue: below(5)), counts: ["a": Likes(rawValue: below(4))], range: 0...(1 + below(4)), tree: node(0, depth: 2))
    }

    /// One insertion, removal, move or edit. A new element's `id` is unlikely to match the other side's.
    mutating func edited(_ items: [Item]) -> [Item] {
        var items = items
        let index = items.isEmpty ? 0 : below(items.count)
        switch below(5) {
        case 0 where !items.isEmpty: items.remove(at: index)
        case 1 where !items.isEmpty: items[index].text = pick(["x", "y", "z", "w"])
        case 2 where !items.isEmpty: items[index].count = below(5)
        case 3: items.shuffle(using: &generator)
        default:
            let new = item(5 + below(10))
            if !items.contains(where: { $0.id == new.id }) { items.insert(new, at: index) }
        }
        return items
    }

    mutating func edited(_ node: Node) -> Node {
        var node = node
        if !node.children.isEmpty, coin() {
            let index = below(node.children.count)
            node.children[index] = edited(node.children[index])
            return node
        }
        switch below(5) {
        case 0: node.name = pick(["n", "m"])
        case 1: node.children.shuffle(using: &generator)
        case 2 where !node.children.isEmpty: node.children.remove(at: below(node.children.count))
        case 3: node.tags.formSymmetricDifference([pick(["p", "q", "r"])])
        default:
            let id = 5 + below(20)
            if !node.children.contains(where: { $0.id == id }) { node.children.append(self.node(id, depth: 0)) }
        }
        return node
    }

    mutating func edited(_ document: Document) -> Document {
        var document = document
        for _ in 0...below(4) {
            switch below(14) {
            case 0: document.title = pick(["a", "b", "c"])
            case 1: document.priority = coin() ? nil : below(4)
            case 2, 3: document.items = edited(document.items)
            case 4: document.optionalItems = document.optionalItems.map { edited($0) } ?? items()
            case 5: document.members = Set(edited(Array(document.members).sorted { $0.id < $1.id }))
            case 6: document.tags.formSymmetricDifference([below(6)])
            case 7: document.lines.insert(pick(["x", "v"]), at: below(document.lines.count + 1))
            case 8: document.byName[pick(["k", "m"])] = coin() ? nil : item(3)
            case 9: document.byID[Self.ids[below(4)]] = coin() ? nil : below(4)
            case 10: document.likes.rawValue += 1
            case 11: document.counts["a"]?.rawValue += 1
            case 12: document.range = below(2)...(3 + below(3))
            default: document.tree = edited(document.tree)
            }
        }
        return document
    }
}
