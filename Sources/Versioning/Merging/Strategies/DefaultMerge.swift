/// The best merge for a `Codable` value, and what a `Codable` ``Mergeable`` type uses unless it names another.
///
/// It merges property by property, through the value's coding keys. A property only one side changed keeps that side.
/// Where both sides changed it, its type decides, at any depth:
///
/// - A ``Mergeable`` type merges by its own merge, so a `Views` counter sums.
/// - A type with properties merges property by property.
/// - An array or set of `Identifiable` elements merges by `id`, wherever each element moved. An element either side
///   added is kept, after the element it follows there. The order is ours, unless only theirs reordered.
/// - A dictionary merges by key, whatever its key type, each value by its own type.
/// - Any other set merges by membership, and any other array element by element, like lines.
/// - Anything else conflicts, and so does a removal of what the other side changed.
///
/// Without `favoring`, the conflicts throw together, as one ``MergeConflict`` with the path of each in the merge. With
/// it, each conflicting value takes that side, as `git merge -X theirs` does, and every other change from both sides
/// still applies. If the merge does not decode, the whole named side is kept.
///
/// Without a base, nothing tells an addition from a removal, so whatever the sides do not share conflicts. With
/// `favoring`, a key or an identified element that only one side has is then kept, so that no data is lost.
///
/// It encodes and decodes on every merge, which suits syncing better than tight loops.
/// `DefaultMerge<JSONRepresentation>` merges JSON guided by a schema or a type, and never needs to decode the whole
/// value. See ``init(favoring:for:)``.
///
/// ```swift
/// try ours.merging(with: theirs, from: base, using: .default(favoring: .theirs))
/// ```
public struct DefaultMerge<Value>: Sendable {
    /// The side kept at each conflicting value, or `nil` to throw.
    public var favoring: KeepMerge<Value>?
    /// What guides a merge of `JSONRepresentation` values.
    var json = JSONMerge()

    public init(favoring: KeepMerge<Value>? = nil) {
        self.favoring = favoring
    }
}

extension DefaultMerge where Value == JSONRepresentation {
    /// Merges JSON of the shape `schema` describes, or of the shape inferred from the three versions when it is `nil`.
    ///
    /// Inferring finds objects and arrays of objects with an `"id"`, but cannot tell a set from an array or an optional
    /// property from a removed one.
    public init(favoring: KeepMerge<JSONRepresentation>? = nil, using schema: JSONSchema?) {
        self.init(favoring: favoring)
        json = JSONMerge(schema: schema)
    }

    /// Merges the JSON of `type` as `type` itself merges, by the rules of every type in it, `type` included.
    ///
    /// Only what a ``Mergeable`` type merges is decoded, so JSON that `type` cannot read, such as a newer version's,
    /// still merges. A type ``JSONSchema/init(for:)`` cannot describe merges by the inferred shape instead.
    public init<T: Decodable>(favoring: KeepMerge<JSONRepresentation>? = nil, for type: T.Type) {
        self.init(favoring: favoring)
        json = JSONMerge(for: type)
    }
}

extension DefaultMerge: MergeStrategy where Value: Codable {
    public func merge(base: Value, ours: Value, theirs: Value) throws(MergeConflict) -> Value {
        try merged(ours, theirs, base: base)
    }

    public func merge(ours: Value, theirs: Value) throws(MergeConflict) -> Value {
        try merged(ours, theirs, base: nil)
    }

    private func merged(_ ours: Value, _ theirs: Value, base: Value?) throws(MergeConflict) -> Value {
        if let ours = ours as? JSONRepresentation, let theirs = theirs as? JSONRepresentation {
            let result = json.merged(ours, theirs, base: base as? JSONRepresentation, favoring: favoring?.retyped())
            if favoring == nil, !result.conflicts.isEmpty { throw MergeConflict(at: result.conflicts) }
            return result.merged as! Value
        }
        do {
            let result = JSONMerge(for: Value.self).merged(
                try JSONRepresentation(ours), try JSONRepresentation(theirs), base: try base.map { try JSONRepresentation($0) },
                favoring: favoring?.retyped(), isTyped: true)
            if favoring == nil, !result.conflicts.isEmpty { throw MergeConflict(at: result.conflicts) }
            return try result.merged.decode(Value.self)
        } catch {
            // A value that does not encode, or a merge that does not decode, conflicts as a whole.
            guard let favoring else { throw error as? MergeConflict ?? MergeConflict() }
            return try favoring.merge(ours: ours, theirs: theirs)
        }
    }
}
