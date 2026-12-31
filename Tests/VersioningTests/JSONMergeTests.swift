import Foundation
import Testing
@testable import Versioning

private struct Entry: Codable, Identifiable, Equatable {
    var id: Int
    var text: String
}

private struct Note: Codable, Equatable {
    var title: String
    var tags: Set<String>
    var entries: [Entry]
}

/// A counter that merges by adding both sides' changes.
private struct Views: RawRepresentable, Codable, Equatable, Mergeable {
    var rawValue: Int

    func merging(with theirs: Views, from base: Views) throws(MergeConflict) -> Views {
        try merging(with: theirs, from: base, using: .rawValue(.sum()))
    }
}

private struct Card: Codable, Equatable {
    var id: String
    var views: Views
}

private struct Board: Codable, Equatable {
    var title: String
    var views: Views
    var tasks: [Card]
    var counts: [String: Views]
}

/// A type that merges as a whole, by keeping the longer text.
private struct Longest: Codable, Equatable, Mergeable {
    var text: String

    func merging(with theirs: Longest, from base: Longest) throws(MergeConflict) -> Longest {
        text.count >= theirs.text.count ? self : theirs
    }
}

/// An element whose `id` is encoded as `"uuid"`.
private struct Tagged: Codable, Identifiable, Hashable {
    var id: String
    var text: String
    var count: Int?

    enum CodingKeys: String, CodingKey {
        case id = "uuid"
        case text, count
    }
}

private struct Shelf: Codable {
    var items: [Tagged]
}

private let noteSchema = try! JSONSchema(for: Note.self)

/// Merges three notes and decodes the result.
private func merge(
    base: Note, ours: Note, theirs: Note, favoring: KeepMerge<JSONRepresentation> = .ours, schema: JSONSchema? = noteSchema
) throws -> (merged: Note, conflicts: [JSONRepresentation.Path]) {
    let result = try DefaultMerge<JSONRepresentation>(favoring: favoring, using: schema)
        .merged(JSONRepresentation(ours), JSONRepresentation(theirs), base: JSONRepresentation(base))
    return (try result.merged.decode(Note.self), result.conflicts)
}

private func json(_ text: String) throws -> JSONRepresentation {
    try JSONDecoder().decode(JSONRepresentation.self, from: Data(text.utf8))
}

struct JSONMergeTests {
    fileprivate let base = Note(title: "Plan", tags: ["home"], entries: [Entry(id: 1, text: "one"), Entry(id: 2, text: "two")])

    @Test func keepsChangesFromBothSides() throws {
        var ours = base, theirs = base
        ours.title = "Weekend plan"
        theirs.tags.insert("garden")
        let result = try merge(base: base, ours: ours, theirs: theirs)
        #expect(result.merged.title == "Weekend plan")
        #expect(result.merged.tags == ["home", "garden"])
        #expect(result.conflicts.isEmpty)
    }

    @Test func conflictsTakeTheFavoredSide() throws {
        var ours = base, theirs = base
        ours.title = "Ours"
        theirs.title = "Theirs"
        let favoringOurs = try merge(base: base, ours: ours, theirs: theirs, favoring: .ours)
        let favoringTheirs = try merge(base: base, ours: ours, theirs: theirs, favoring: .theirs)
        #expect(favoringOurs.merged.title == "Ours")
        #expect(favoringTheirs.merged.title == "Theirs")
        #expect(favoringOurs.conflicts == [["title"]])
    }

    @Test func mergesSetsByMembership() throws {
        var ours = base, theirs = base
        ours.tags = ["work"]
        theirs.tags = ["home", "garden"]
        #expect(try merge(base: base, ours: ours, theirs: theirs).merged.tags == ["work", "garden"])
    }

    @Test func mergesIdentifiedArraysByID() throws {
        var ours = base, theirs = base
        ours.entries = [Entry(id: 2, text: "two"), Entry(id: 1, text: "one, edited by us")]
        theirs.entries = [Entry(id: 1, text: "one"), Entry(id: 2, text: "two, edited by them"), Entry(id: 3, text: "three")]
        let result = try merge(base: base, ours: ours, theirs: theirs)
        let texts = Dictionary(uniqueKeysWithValues: result.merged.entries.map { ($0.id, $0.text) })
        #expect(texts == [1: "one, edited by us", 2: "two, edited by them", 3: "three"])
        #expect(result.conflicts.isEmpty)
    }

    @Test func removalBeatsAnUnchangedElement() throws {
        var ours = base, theirs = base
        ours.entries = [Entry(id: 2, text: "two"), Entry(id: 1, text: "one, edited by us")]
        theirs.entries = [Entry(id: 1, text: "one")]
        let result = try merge(base: base, ours: ours, theirs: theirs)
        #expect(result.merged.entries == [Entry(id: 1, text: "one, edited by us")])
    }

    /// One side moves an element that the other changes. As lines it would be in the array twice.
    @Test func anElementMovedAndChangedIsKeptOnce() throws {
        var base = base, ours = base, theirs = base
        base.entries = [Entry(id: 1, text: "one"), Entry(id: 2, text: "two")]
        ours.entries = [Entry(id: 2, text: "two"), Entry(id: 1, text: "one")]
        theirs.entries = [Entry(id: 1, text: "one, edited"), Entry(id: 2, text: "two")]
        let merged = [Entry(id: 2, text: "two"), Entry(id: 1, text: "one, edited")]
        #expect(try merge(base: base, ours: ours, theirs: theirs).merged.entries == merged)
        #expect(try merge(base: base, ours: theirs, theirs: ours).merged.entries == merged)
    }

    /// JSON merges as the values do: every edit, addition, removal and move of random lists, favoring either side.
    @Test(arguments: [true, false]) func identifiedArraysMergeAsTheirTypeDoes(favorsOurs: Bool) throws {
        var random = SystemRandomNumberGenerator()
        func edited(_ entries: [Entry], adding ids: ClosedRange<Int>) -> [Entry] {
            var entries = entries
            for id in ids where Bool.random(using: &random) {
                switch Int.random(in: 0..<4, using: &random) {
                case 0: entries.insert(Entry(id: id, text: "new"), at: Int.random(in: 0...entries.count, using: &random))
                case 1: if let index = entries.indices.randomElement(using: &random) { entries.remove(at: index) }
                case 2: if let index = entries.indices.randomElement(using: &random) { entries[index].text += " \(id)" }
                default: entries.shuffle(using: &random)
                }
            }
            return entries
        }
        for _ in 0..<500 {
            let base = (0..<Int.random(in: 0..<6, using: &random)).map { Entry(id: $0, text: "\($0)") }
            let ours = edited(base, adding: 10...13), theirs = edited(base, adding: 20...23)
            let typed = try DefaultMerge<[Entry]>(favoring: favorsOurs ? .ours : .theirs).merge(base: base, ours: ours, theirs: theirs)
            let json = try DefaultMerge<JSONRepresentation>(favoring: favorsOurs ? .ours : .theirs, for: [Entry].self)
                .merge(base: JSONRepresentation(base), ours: JSONRepresentation(ours), theirs: JSONRepresentation(theirs))
            #expect(try json.decode([Entry].self) == typed, "base \(base) ours \(ours) theirs \(theirs)")
        }
    }

    @Test func infersSchemaWhenNoneGiven() throws {
        var ours = base, theirs = base
        ours.title = "Ours"
        ours.entries = [Entry(id: 2, text: "two"), Entry(id: 1, text: "one, edited by us")]
        theirs.title = "Theirs"
        theirs.entries = [Entry(id: 1, text: "one"), Entry(id: 2, text: "two, edited by them"), Entry(id: 3, text: "three")]
        let result = try merge(base: base, ours: ours, theirs: theirs, favoring: .theirs, schema: nil)
        let texts = Dictionary(uniqueKeysWithValues: result.merged.entries.map { ($0.id, $0.text) })
        #expect(result.merged.title == "Theirs")
        #expect(texts == [1: "one, edited by us", 2: "two, edited by them", 3: "three"])
        #expect(result.conflicts == [["title"]])
    }

    @Test func infersOptionalsAndNumbers() {
        let schema = JSONSchema(inferredFrom: [["count": 1, "note": nil], ["count": 2.5]])
        #expect(schema == .object([(key: "count", value: .number()), (key: "note", value: .optional(.null))]))
    }

    @Test func isAMergeStrategy() throws {
        let merged = try DefaultMerge<JSONRepresentation>(favoring: .theirs)
            .merge(base: ["a": 1, "b": 1], ours: ["a": 2, "b": 1], theirs: ["a": 3, "b": 2])
        #expect(merged == ["a": 3, "b": 2])
        let dotSyntax: DefaultMerge<JSONRepresentation> = .default(favoring: .ours)
        #expect(try dotSyntax.merge(base: ["a": 1], ours: ["a": 2], theirs: ["a": 3]) == ["a": 2])
    }

    @Test func withoutAFavoredSideConflictsThrow() {
        do {
            _ = try DefaultMerge<JSONRepresentation>().merge(base: ["a": 1, "b": 1], ours: ["a": 2, "b": 1], theirs: ["a": 3, "b": 1])
            Issue.record("The conflict at a did not throw.")
        } catch {
            #expect(error.paths == [["a"]])
        }
    }

    @Test func identifiedElementsMatchByTheirEncodedID() throws {
        let base: JSONRepresentation = ["items": [["uuid": "a", "text": "one"], ["uuid": "b", "text": "two"]]]
        let ours: JSONRepresentation = ["items": [["uuid": "b", "text": "two"], ["uuid": "a", "text": "one, ours"]]]
        let theirs: JSONRepresentation = ["items": [["uuid": "a", "text": "one"], ["uuid": "b", "text": "two, theirs"], ["uuid": "c", "text": "three"]]]
        let result = DefaultMerge<JSONRepresentation>(for: Shelf.self).merged(ours, theirs, base: base)
        let texts = try result.merged.decode(Shelf.self).items.map(\.text)
        #expect(Set(texts) == ["one, ours", "two, theirs", "three"])
        #expect(result.conflicts.isEmpty)
    }

    /// Both sides edit one element of a set, which by membership alone would be a removal and two additions.
    @Test func anIdentifiedElementOfASetIsKeptOnce() throws {
        struct Folder: Codable { var entries: Set<Tagged> }
        let merged = try DefaultMerge<JSONRepresentation>(for: Folder.self).merge(
            base: ["entries": [["uuid": "a", "text": "one", "count": 0]]], ours: ["entries": [["uuid": "a", "text": "ours", "count": 0]]],
            theirs: ["entries": [["uuid": "a", "text": "one", "count": 1]]])
        #expect(merged == ["entries": [["uuid": "a", "text": "ours", "count": 1]]])
    }

    /// Inside a recursive type, the schema only refers to the element, which must still merge by `id`.
    @Test func aRecursiveTypesChildrenMergeByID() throws {
        struct Node: Codable, Identifiable {
            var id: Int
            var name: String
            var children: [Node]
        }
        func node(_ id: Int, _ name: String, _ children: [JSONRepresentation] = []) -> JSONRepresentation {
            ["id": .number(String(id)), "name": .string(name), "children": .array(children)]
        }
        let base = node(0, "root", [node(1, "a", [node(3, "c"), node(4, "d")]), node(2, "b")])
        let ours = node(0, "root", [node(2, "b"), node(1, "a", [node(4, "d"), node(3, "c")])])
        let theirs = node(0, "root", [node(1, "A", [node(3, "C"), node(4, "d")]), node(2, "b")])
        let merged = try DefaultMerge<JSONRepresentation>(for: Node.self).merge(base: base, ours: ours, theirs: theirs)
        #expect(merged == node(0, "root", [node(2, "b"), node(1, "A", [node(4, "d"), node(3, "C")])]))
    }

    /// A server may write a `UUID` in lowercase, where Swift writes it in uppercase, and `null` for a missing optional.
    @Test func whatAServerSpellsItsOwnWayIsUnchanged() throws {
        struct Step: Codable, Identifiable { var id: UUID; var text: String; var note: String? }
        let (first, second) = ("E621E1F8-C36C-495A-93FC-0C247A3E6E5F", "0F5B6A52-8C1D-4E36-9C3B-5B1C2D7E8F90")
        func step(_ id: String, _ text: String) -> JSONRepresentation { ["id": .string(id), "text": .string(text)] }
        func served(_ id: String, _ text: String) -> JSONRepresentation { ["id": .string(id.lowercased()), "text": .string(text), "note": nil] }
        let merge = DefaultMerge<JSONRepresentation>(for: [Step].self)
        #expect(try merge.merge(base: [served(first, "a"), served(second, "b")], ours: [step(first, "ours"), step(second, "b")], theirs: [served(first, "a"), served(second, "theirs")])
            == [step(first, "ours"), served(second, "theirs")])
        #expect(try merge.merge(base: [served(first, "a"), served(second, "b")], ours: [step(first, "ours"), step(second, "b")], theirs: [served(first, "a")])
            == [step(first, "ours")], "Ours did not change the second step, so theirs's removal stands.")
    }

    @Test func anIDMadeOfSeveralPropertiesMatches() throws {
        struct Seat: Codable, Identifiable {
            struct ID: Hashable { var row: Int; var number: Int }
            var row: Int
            var number: Int
            var name: String
            var id: ID { ID(row: row, number: number) }
        }
        func seat(_ row: Int, _ number: Int, _ name: String) -> JSONRepresentation {
            ["row": .number(String(row)), "number": .number(String(number)), "name": .string(name)]
        }
        let merged = try DefaultMerge<JSONRepresentation>(for: [Seat].self).merge(
            base: [seat(1, 1, "a"), seat(1, 2, "b")], ours: [seat(1, 2, "b"), seat(1, 1, "a")], theirs: [seat(1, 1, "A"), seat(1, 2, "b")])
        #expect(merged == [seat(1, 2, "b"), seat(1, 1, "A")])
    }

    /// The path of a conflict in key-value pairs is its index in the merge, which is not where theirs has the key.
    @Test func aConflictInKeyValuePairsTakesTheirsAtItsKey() throws {
        let ids = ["E621E1F8-C36C-495A-93FC-0C247A3E6E5F", "0F5B6A52-8C1D-4E36-9C3B-5B1C2D7E8F90"].map(JSONRepresentation.string)
        let merged = try DefaultMerge<JSONRepresentation>(favoring: .theirs, for: [UUID: Int].self)
            .merge(base: [ids[0], 1, ids[1], 2], ours: [ids[0], 10, ids[1], 20], theirs: [ids[1], 200, ids[0], 100])
        #expect(merged == [ids[0], 100, ids[1], 200])
    }

    @Test func aMergeableTypesOwnConflictIsReported() throws {
        struct Locked: Codable, Mergeable {
            var a = 1, b = 1
            func merging(with theirs: Locked, from base: Locked) throws(MergeConflict) -> Locked { throw MergeConflict() }
        }
        struct Box: Codable { var locked = Locked() }
        #expect(throws: MergeConflict(at: [["locked"]])) {
            try DefaultMerge<JSONRepresentation>(for: Box.self).merge(base: ["locked": ["a": 1, "b": 1]], ours: ["locked": ["a": 2, "b": 1]], theirs: ["locked": ["a": 1, "b": 2]])
        }
    }

    @Test func collectionsBothSidesAddedAreCombined() throws {
        struct Draft: Codable { var tags: Set<String>?; var scores: [String: Int]?; var steps: [Tagged]? }
        let merged = try DefaultMerge<JSONRepresentation>(for: Draft.self).merge(
            base: [:], ours: ["tags": ["a"], "scores": ["x": 1], "steps": [["uuid": "a", "text": "a", "count": 0]]],
            theirs: ["tags": ["b"], "scores": ["y": 2], "steps": [["uuid": "b", "text": "b", "count": 0]]])
        #expect(merged == ["tags": ["a", "b"], "scores": ["x": 1, "y": 2], "steps": [["uuid": "b", "text": "b", "count": 0], ["uuid": "a", "text": "a", "count": 0]]])
    }

    // MARK: Mergeable values

    @Test func mergeableValuesMergeByTheirOwnRules() throws {
        let merge = DefaultMerge<JSONRepresentation>(for: Board.self)
        let base = try json(#"{"title":"A","views":10,"tasks":[{"id":"t","views":1}],"counts":{"x":5}}"#)
        let ours = try json(#"{"title":"A","views":12,"tasks":[{"id":"t","views":2}],"counts":{"x":6}}"#)
        let theirs = try json(#"{"title":"A","views":15,"tasks":[{"id":"t","views":4}],"counts":{"x":9}}"#)
        let result = merge.merged(ours, theirs, base: base)
        #expect(try result.merged == json(#"{"title":"A","views":17,"tasks":[{"id":"t","views":5}],"counts":{"x":10}}"#))
        #expect(result.conflicts.isEmpty)
    }

    @Test func sameChangeOnBothSidesStillMerges() throws {
        let merge = DefaultMerge<JSONRepresentation>(for: Board.self)
        let base = try json(#"{"title":"A","views":10,"tasks":[],"counts":{}}"#)
        let raised = try json(#"{"title":"A","views":11,"tasks":[],"counts":{}}"#)
        #expect(merge.merged(raised, raised, base: base).merged["views"] == 12)
    }

    @Test func mergeableValuesMergeInJSONTheTypeCannotRead() throws {
        let merge = DefaultMerge<JSONRepresentation>(favoring: .theirs, for: Board.self)
        // A newer version renamed `tasks` and added a key, so neither side decodes as `Board`.
        let base = try json(#"{"title":"A","views":10,"items":[]}"#)
        let ours = try json(#"{"title":"Ours","views":12,"items":[]}"#)
        let theirs = try json(#"{"title":"Theirs","views":15,"items":[],"new":true}"#)
        let result = merge.merged(ours, theirs, base: base)
        #expect(try result.merged == json(#"{"title":"Theirs","views":17,"items":[],"new":true}"#))
        #expect(result.conflicts == [["title"]])
    }

    @Test func identifiedElementsPairByIDWhenReordered() throws {
        let merge = DefaultMerge<JSONRepresentation>(for: Board.self)
        let base = try json(#"{"title":"A","views":0,"tasks":[{"id":"a","views":1},{"id":"b","views":1}],"counts":{}}"#)
        let ours = try json(#"{"title":"A","views":0,"tasks":[{"id":"b","views":2},{"id":"a","views":1}],"counts":{}}"#)
        let theirs = try json(#"{"title":"A","views":0,"tasks":[{"id":"a","views":1},{"id":"b","views":3}],"counts":{}}"#)
        let merged = merge.merged(ours, theirs, base: base).merged
        let views = merged["tasks"]?.arrayValue?.first { $0["id"] == "b" }?["views"]
        #expect(views == 4)
    }

    @Test func aMergeableTypeMergesAsAWhole() throws {
        let merge = DefaultMerge<JSONRepresentation>(favoring: .ours, for: Longest.self)
        let result = merge.merged(["text": "ours"], ["text": "theirs, longer"], base: ["text": "base"])
        #expect(result.merged == ["text": "theirs, longer"])
        #expect(result.conflicts.isEmpty)
    }

    @Test func withoutABaseMergeableValuesUseTheirTwoWayMerge() throws {
        let merge = DefaultMerge<JSONRepresentation>(favoring: .ours, for: Board.self)
        let ours = try json(#"{"title":"A","views":12,"tasks":[],"counts":{}}"#)
        let theirs = try json(#"{"title":"A","views":15,"tasks":[],"counts":{}}"#)
        // `Views` has no merge without a base, so the conflict keeps ours.
        let result = merge.merged(ours, theirs, base: nil)
        #expect(result.merged["views"] == 12)
        #expect(result.conflicts == [["views"]])
    }
}

private extension DefaultMerge where Value == JSONRepresentation {
    /// The merge with every conflict's path, which never throws.
    func merged(_ ours: JSONRepresentation, _ theirs: JSONRepresentation, base: JSONRepresentation?) -> (merged: JSONRepresentation, conflicts: [JSONRepresentation.Path]) {
        json.merged(ours, theirs, base: base, favoring: favoring)
    }
}
