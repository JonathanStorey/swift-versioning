import Foundation

/// A value whose changes are described one element at a time, as `CollectionDifference` describes them, so that a
/// change made to a copy can be measured and applied to the original.
///
/// Both requirements are the standard library's own on a collection that is both bidirectional and
/// range-replaceable, so such a collection conforms with an empty extension, as `Array` does. `Optional` conforms as
/// a value of zero or one element.
///
/// ```swift
/// var edited = tags
/// edited.move(fromOffsets: [0], toOffset: 2)
/// let difference = edited.difference(from: tags) { $0.id == $1.id }
/// tags.applying(difference)                 // edited
/// edited.applying(difference.inverse())     // tags
/// ```
public protocol DiffableByElement<Element> {
    associatedtype Element

    /// The removals and insertions that turn `other` into this value, matching elements with `areEquivalent`.
    func difference(from other: Self, by areEquivalent: (Element, Element) -> Bool) -> CollectionDifference<Element>

    /// This value with `difference` applied, or `nil` when the difference does not fit it.
    func applying(_ difference: CollectionDifference<Element>) -> Self?
}

extension DiffableByElement where Element: Equatable {
    /// The removals and insertions that turn `other` into this value, matching equal elements.
    public func difference(from other: Self) -> CollectionDifference<Element> {
        difference(from: other, by: ==)
    }
}

// The standard library's `difference(from:by:)` and `applying(_:)` are the requirements.
extension Array: DiffableByElement {}
extension ArraySlice: DiffableByElement {}
extension ContiguousArray: DiffableByElement {}
extension String: DiffableByElement {}
extension Substring: DiffableByElement {}
extension Data: DiffableByElement {}

// `Element` is `Wrapped`. Swift 6.3 accepts spelling that `DiffableByElement<Wrapped>`, but the older compilers CI runs do not.
extension Optional: DiffableByElement {
    /// The difference between the two values taken as zero or one element each: the old value's removal, the new
    /// value's insertion, both for a replacement, or nothing when `areEquivalent` matches them.
    public func difference(from other: Wrapped?, by areEquivalent: (Wrapped, Wrapped) -> Bool) -> CollectionDifference<Wrapped> {
        let elements: [Wrapped] = map { [$0] } ?? []
        return elements.difference(from: other.map { [$0] } ?? [], by: areEquivalent)
    }

    /// This value with `difference` applied: a removal makes it `nil` and an insertion sets the wrapped value.
    /// Removals come first, so a replacement ends on the new value. Never `nil`, since every difference fits.
    public func applying(_ difference: CollectionDifference<Wrapped>) -> Wrapped?? {
        var value: Wrapped? = self
        for change in difference {
            switch change {
            case .remove: value = nil
            case .insert(_, let element, _): value = element
            }
        }
        return value
    }
}
