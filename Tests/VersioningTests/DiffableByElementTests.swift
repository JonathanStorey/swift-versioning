import Foundation
import Testing
@testable import Versioning

/// An element that is not `Equatable`, so it can only be matched by `id`.
private struct Tag: Identifiable {
    var id: Int
}

/// Checks that `difference` turns `old` into `new` and its inverse turns `new` back into `old`, through the
/// protocol alone, then returns it for further checks.
@discardableResult
private func checkedDifference<Value: DiffableByElement>(
    from old: Value, to new: Value, by areEquivalent: (Value.Element, Value.Element) -> Bool,
    equal: (Value?, Value) -> Bool
) -> CollectionDifference<Value.Element> {
    let difference: CollectionDifference<Value.Element> = new.difference(from: old, by: areEquivalent)
    #expect(equal(old.applying(difference), new))
    #expect(equal(new.applying(difference.inverse()), old))
    return difference
}

@Suite struct DiffableByElementTests {
    @Test func anArrayOfAnyElementDiffsAndApplies() {
        let old: [Tag] = [Tag(id: 1), Tag(id: 2), Tag(id: 3)]
        let new: [Tag] = [Tag(id: 3), Tag(id: 1), Tag(id: 4)]
        checkedDifference(from: old, to: new, by: { $0.id == $1.id }) { $0?.map(\.id) == $1.map(\.id) }
    }

    @Test func equalElementsNeedNoClosure() {
        func viaProtocol<Value: DiffableByElement>(_ new: Value, from old: Value) -> CollectionDifference<Value.Element>
        where Value.Element: Equatable {
            new.difference(from: old)
        }
        let old: [Int] = [1, 2, 3]
        let new: [Int] = [3, 1, 4]
        #expect(viaProtocol(new, from: old) == new.difference(from: old))
        #expect(old.applying(viaProtocol(new, from: old)) == new)
    }

    @Test func textAndBytesDiffAndApply() {
        checkedDifference(from: "kitten", to: "sitting", by: ==) { $0 == $1 }
        checkedDifference(from: "a kitten".dropFirst(2), to: "a mitten".dropFirst(2), by: ==) { $0 == $1 }
        checkedDifference(from: Data([1, 2, 3]), to: Data([3, 2, 4]), by: ==) { $0 == $1 }
        checkedDifference(from: ContiguousArray([1, 2]), to: [2], by: ==) { $0 == $1 }
        checkedDifference(from: [1, 2, 3][1...], to: [0, 2][1...], by: ==) { $0 == $1 }
    }

    @Test func aDifferenceThatDoesNotFitAnArrayIsNil() {
        #expect([9].applying([Int]().difference(from: [1, 2])) == nil)
    }

    @Test func anOptionalDiffsAsZeroOrOneElement() {
        let one: Tag? = Tag(id: 1)
        let two: Tag? = Tag(id: 2)
        let none: Tag? = nil
        let sameID: (Tag, Tag) -> Bool = { $0.id == $1.id }
        let equal: (Tag??, Tag?) -> Bool = { applied, expected in
            guard let applied else { return false }
            return applied?.id == expected?.id
        }

        let added = checkedDifference(from: none, to: one, by: sameID, equal: equal)
        #expect(added.insertions.count == 1 && added.removals.isEmpty)
        let cleared = checkedDifference(from: one, to: none, by: sameID, equal: equal)
        #expect(cleared.removals.count == 1 && cleared.insertions.isEmpty)
        let replaced = checkedDifference(from: one, to: two, by: sameID, equal: equal)
        #expect(replaced.removals.count == 1 && replaced.insertions.count == 1)
        #expect(one.difference(from: Tag(id: 1), by: sameID).isEmpty)
        #expect(none.difference(from: nil, by: sameID).isEmpty)
    }

    @Test func anInsertionSetsAnOptionalAndARemovalMakesItNil() {
        let five: Int? = 5
        #expect(five.applying([7].difference(from: [])) == .some(7))
        #expect(five.applying([Int]().difference(from: [5])) == .some(nil))
        #expect(five.applying([8].difference(from: [5])) == .some(8))
        #expect(five.applying([Int]().difference(from: [])) == .some(5))
        #expect(Int?.none.applying([1, 2].difference(from: [])) == .some(2))
        #expect(five.difference(from: 6) == [5].difference(from: [6]))
    }
}
