// MARK: - DefaultMerge for JSON

extension DefaultMerge where Value == JSONRepresentation {
    /// Merges JSON of the shape `schema` describes, or of the shape inferred
    /// from the three versions when it is `nil`.
    ///
    /// Inferring finds objects and arrays of objects with an `"id"`, but
    /// cannot tell a set from an array or an optional property from a
    /// removed one.
    public init(favoring: KeepMerge<JSONRepresentation>? = nil, using schema: JSONSchema?) {
        self.init(favoring: favoring)
        json = JSONMerge(schema: schema)
    }

    /// Merges the JSON of `type`, guided by its schema. Each `Codable`
    /// ``Mergeable`` value inside it, `type` included, merges by its own rules,
    /// and each array of `Identifiable` elements merges by `id`.
    ///
    /// Only what conflicts is decoded, so JSON that `type` cannot read, such
    /// as a newer version's, still merges. A type ``JSONSchema/init(for:)``
    /// cannot describe merges by the inferred shape instead.
    public init<T: Decodable>(favoring: KeepMerge<JSONRepresentation>? = nil, for type: T.Type) {
        self.init(favoring: favoring)
        if let recorded = try? JSONSchema.recording(type) {
            json = JSONMerge(schema: recorded.schema, mergeables: recorded.mergeables, identifiers: recorded.identifiers)
        }
    }
}

// MARK: - Engine

/// What guides a merge of JSON: the schema, the type of each `Mergeable`
/// value and where each `Identifiable` element keeps its `id`, each by its
/// path in the schema, where an array's element is at index 0 and a
/// dictionary's value at key `"*"`.
///
/// A metatype holds no state, and a `Mergeable` merge is a function of its
/// arguments, so sharing them across threads is safe.
struct JSONMerge: @unchecked Sendable {
    var schema: JSONSchema?
    var mergeables: [JSONRepresentation.Path: any (Mergeable & Codable).Type] = [:]
    var identifiers: [JSONRepresentation.Path: JSONRepresentation.Path] = [:]
}

extension JSONMerge {
    /// The merge, with every conflict settled by `favoring`, or holding ours when it is `nil`.
    func merged(
        _ ours: JSONRepresentation,
        _ theirs: JSONRepresentation,
        base: JSONRepresentation?,
        favoring: KeepMerge<JSONRepresentation>?
    ) -> (merged: JSONRepresentation, conflicts: [JSONRepresentation.Path]) {
        var merge = self
        if merge.schema == nil { merge.schema = JSONSchema(inferredFrom: [ours, theirs] + (base.map { [$0] } ?? [])) }
        var (merged, conflicts) = merge.mergedByShape(ours, theirs, base: base, favoring: favoring)
        guard !mergeables.isEmpty else { return (merged, conflicts) }
        var settled: [JSONRepresentation.Path] = []
        merged = merge.settling(merged, ours, theirs, base: base, isTwoWay: base == nil, under: merge.schema, at: [], [], settled: &settled)
        conflicts.removeAll { conflict in settled.contains { conflict.starts(with: $0) } }
        return (merged, conflicts)
    }
}

// MARK: Merging by shape

private extension JSONMerge {
    /// The merge of JSON alone: by schema, with each array of identified
    /// elements by `id`, and each conflict by `favoring`.
    func mergedByShape(
        _ ours: JSONRepresentation,
        _ theirs: JSONRepresentation,
        base: JSONRepresentation?,
        favoring: KeepMerge<JSONRepresentation>?
    ) -> (merged: JSONRepresentation, conflicts: [JSONRepresentation.Path]) {
        guard let schema else { return (ours, ours == theirs ? [] : [[]]) }
        // What `favoring` settled by id, at its place in the merge.
        var settled: [JSONRepresentation.Path] = []
        var conflicts: [JSONRepresentation.Path] = []
        var merged = ours.merging(theirs, base: base, under: schema, at: [], conflicts: &conflicts) { mine, yours, original, element, path, conflicts in
            let elementPath = schema.spelling(of: path) + [.index(0)]
            guard let idPath = idPath(at: elementPath, element: element),
                  let result = rooted(at: elementPath, schema: element).mergedByID(mine, yours, base: original, by: idPath, favoring: favoring) else { return nil }
            let paths = result.conflicts.map { path + $0 }
            if favoring == nil { conflicts += paths } else { settled += paths }
            return result.merged
        }
        if case .theirs? = favoring {
            for path in conflicts { merged[path] = theirs[path] }
        }
        return (merged, conflicts + settled)
    }

    /// Arrays merged by the `id` at `idPath` in each element, as
    /// ``IdentifiedElementMerge`` does: in ours's order, unless only theirs
    /// reordered, with the other side's additions after the element each
    /// follows there. `nil` when an element has no `id`, or two have the same.
    /// Here `self` merges one element.
    func mergedByID(
        _ ours: [JSONRepresentation],
        _ theirs: [JSONRepresentation],
        base: [JSONRepresentation]?,
        by idPath: JSONRepresentation.Path,
        favoring: KeepMerge<JSONRepresentation>?
    ) -> (merged: [JSONRepresentation], conflicts: [JSONRepresentation.Path])? {
        guard let oursByID = ours.byID(idPath), let theirsByID = theirs.byID(idPath), let baseByID = (base ?? []).byID(idPath) else { return nil }
        /// The ids of the elements `side` shares with the base, in its order.
        func shared(_ side: [JSONRepresentation]) -> [JSONRepresentation] { side.map { $0[idPath]! }.filter { baseByID[$0] != nil } }
        /// Whether `side` reordered the elements it shares with the base.
        func isReordered(_ side: [JSONRepresentation], _ byID: [JSONRepresentation: JSONRepresentation]) -> Bool {
            shared(side) != shared(base ?? []).filter { byID[$0] != nil }
        }
        let theirsLead = !isReordered(ours, oursByID) && isReordered(theirs, theirsByID)
        let (leader, follower, leaderByID) = theirsLead ? (theirs, ours, theirsByID) : (ours, theirs, oursByID)
        let keepsTheirs = if case .theirs? = favoring { true } else { false }

        /// The element with `id`, merged, or `nil` when it goes.
        func element(_ id: JSONRepresentation) -> (id: JSONRepresentation, value: JSONRepresentation, conflicts: [JSONRepresentation.Path])? {
            let original = baseByID[id]
            switch (oursByID[id], theirsByID[id]) {
            case let (mine?, yours?):
                let result = mergedByShape(mine, yours, base: original, favoring: favoring)
                return (id, result.merged, result.conflicts)
            case (let mine?, nil):
                guard let original else { return (id, mine, []) }  // Ours added it.
                if mine.isEquivalent(to: original) { return nil }
                // Theirs removed what ours changed.
                removals += keepsTheirs ? 1 : 0
                return keepsTheirs ? nil : (id, mine, [[]])
            case (nil, let yours?):
                guard let original else { return (id, yours, []) }  // Theirs added it.
                if yours.isEquivalent(to: original) { return nil }
                // Ours removed what theirs changed.
                removals += keepsTheirs ? 0 : 1
                return keepsTheirs ? (id, yours, [[]]) : nil
            case (nil, nil):
                return nil
            }
        }
        // The conflicts that a removal won, which have no place in the merge.
        var removals = 0
        var merged = leader.compactMap { element($0[idPath]!) }
        var kept = Set(merged.map(\.id))
        var predecessor: JSONRepresentation?
        for other in follower {
            let id = other[idPath]!
            if leaderByID[id] == nil, let element = element(id) {
                let index = merged.firstIndex { $0.id == predecessor }.map { $0 + 1 } ?? 0
                merged.insert(element, at: index)
                kept.insert(id)
            }
            if kept.contains(id) { predecessor = id }
        }
        var conflicts: [JSONRepresentation.Path] = removals > 0 ? [[]] : []
        for (index, element) in merged.enumerated() { conflicts += element.conflicts.map { [.index(index)] + $0 } }
        return (merged.map(\.value), conflicts)
    }

    /// The path of the `id` in each element of the array whose element is at
    /// `elementPath`: where its `Identifiable` type encodes it, or `"id"` when
    /// the element is an object with that property.
    func idPath(at elementPath: JSONRepresentation.Path, element: JSONSchema) -> JSONRepresentation.Path? {
        if let idPath = identifiers[elementPath] { return idPath }
        guard case .object(let properties, _) = element.unwrapped, properties.contains(where: { $0.key == "id" }) else { return nil }
        return ["id"]
    }

    /// The guide for the value at `prefix`, described by `schema`.
    func rooted(at prefix: JSONRepresentation.Path, schema: JSONSchema) -> JSONMerge {
        var identifiers: [JSONRepresentation.Path: JSONRepresentation.Path] = [:]
        for (path, idPath) in self.identifiers where path.starts(with: prefix) {
            identifiers[JSONRepresentation.Path(Array(path.dropFirst(prefix.count)))] = idPath
        }
        return JSONMerge(schema: schema, identifiers: identifiers)
    }
}

// MARK: Mergeable values

private extension JSONMerge {
    /// `merged`, at `path`, with each `Mergeable` value both sides changed
    /// replaced by its own merge of `ours` and `theirs`. Appends the path of
    /// each value it replaced to `settled`.
    ///
    /// `schemaPath` is `path` as the schema spells it. Elements of an array
    /// pair up by `id`, or by position when no array changed its length.
    func settling(
        _ merged: JSONRepresentation,
        _ ours: JSONRepresentation,
        _ theirs: JSONRepresentation,
        base: JSONRepresentation?,
        isTwoWay: Bool,
        under schema: JSONSchema?,
        at schemaPath: JSONRepresentation.Path,
        _ path: JSONRepresentation.Path,
        settled: inout [JSONRepresentation.Path]
    ) -> JSONRepresentation {
        if let type = mergeables[schemaPath] {
            // As a typed merge does, both sides making the same change still merges, so two raises add up.
            let bothChanged = if isTwoWay {
                !ours.isEquivalent(to: theirs)
            } else if let base {
                !ours.isEquivalent(to: base) && !theirs.isEquivalent(to: base)
            } else {
                false  // Both sides added it.
            }
            guard bothChanged, let value = type.mergedJSON(ours, theirs, base: base) else { return merged }
            settled.append(path)
            return value
        }

        /// The child at `segment`, settled, when both sides have it.
        func child(
            _ value: JSONRepresentation,
            at segment: JSONRepresentation.Path.Segment,
            spelled schemaSegment: JSONRepresentation.Path.Segment,
            _ mine: JSONRepresentation?,
            _ yours: JSONRepresentation?,
            _ original: JSONRepresentation?,
            under schema: JSONSchema?,
            settled: inout [JSONRepresentation.Path]
        ) -> JSONRepresentation {
            guard let mine, let yours else { return value }
            return settling(value, mine, yours, base: original, isTwoWay: isTwoWay, under: schema, at: schemaPath + [schemaSegment], path + [segment], settled: &settled)
        }

        switch (schema?.unwrapped, merged) {
        case (.object(let properties, _)?, .object(let pairs)):
            var result: JSONRepresentation.Object = []
            for pair in pairs {
                let schema = properties.first { $0.key == pair.key }?.value
                let value = child(pair.value, at: .key(pair.key), spelled: .key(pair.key), ours[pair.key], theirs[pair.key], base?[pair.key], under: schema, settled: &settled)
                result.append((key: pair.key, value: value))
            }
            return .object(result)
        case (.tuple(let items)?, .array(let elements)):
            let (mine, yours, originals) = (ours.elements ?? [], theirs.elements ?? [], base?.elements)
            return .array(elements.enumerated().map { index, value in
                guard index < items.count, index < mine.count, index < yours.count else { return value }
                let original: JSONRepresentation? = originals.flatMap { index < $0.count ? $0[index] : nil }
                return child(value, at: .index(index), spelled: .index(index), mine[index], yours[index], original, under: items[index], settled: &settled)
            })
        case (.dictionary(let values, _)?, .object(let pairs)):
            var result: JSONRepresentation.Object = []
            for pair in pairs {
                let value = child(pair.value, at: .key(pair.key), spelled: "*", ours[pair.key], theirs[pair.key], base?[pair.key], under: values, settled: &settled)
                result.append((key: pair.key, value: value))
            }
            return .object(result)
        case (.array(let element)?, .array(let elements)):
            let (mine, yours, originals) = (ours.elements ?? [], theirs.elements ?? [], base?.elements)
            let samePositions = mine.count == elements.count && yours.count == elements.count
                && (originals?.count ?? elements.count) == elements.count
            let idPath = idPath(at: schemaPath + [.index(0)], element: element)
            var result: [JSONRepresentation] = []
            for (index, value) in elements.enumerated() {
                if let idPath, let id = value[idPath] {
                    // An identified element pairs with the same `id` on each side, wherever it is.
                    let match = { (elements: [JSONRepresentation]?) in elements?.first { $0[idPath] == id } }
                    result.append(child(value, at: .index(index), spelled: .index(0), match(mine), match(yours), match(originals), under: element, settled: &settled))
                } else if samePositions {
                    result.append(child(value, at: .index(index), spelled: .index(0), mine[index], yours[index], originals?[index], under: element, settled: &settled))
                } else {
                    result.append(value)
                }
            }
            return .array(result)
        default:
            return merged
        }
    }
}

private extension Mergeable where Self: Codable {
    /// `ours` merged with `theirs` by this type's own merge, or `nil` when a
    /// version does not decode or the merge conflicts.
    static func mergedJSON(_ ours: JSONRepresentation, _ theirs: JSONRepresentation, base: JSONRepresentation?) -> JSONRepresentation? {
        guard let mine = ours.decoded(Self.self), let yours = theirs.decoded(Self.self) else { return nil }
        let original: Self?
        if let base {
            guard let value = base.decoded(Self.self) else { return nil }
            original = value
        } else {
            original = nil
        }
        guard let merged = try? merged(mine, yours, base: original) else { return nil }
        return try? JSONRepresentation(merged)
    }
}

// MARK: - Helpers

private extension JSONRepresentation.Path {
    static func + (lhs: Self, rhs: Self) -> Self {
        var path = lhs
        path.append(contentsOf: rhs)
        return path
    }
}

extension JSONRepresentation {
    /// The elements of an array, or `nil` for any other value.
    var elements: [JSONRepresentation]? {
        if case .array(let elements) = self { elements } else { nil }
    }
}

private extension [JSONRepresentation] {
    /// Each element keyed by the `id` at `idPath`, or `nil` when one has no
    /// `id` or two have the same.
    func byID(_ idPath: JSONRepresentation.Path) -> [JSONRepresentation: JSONRepresentation]? {
        var result: [JSONRepresentation: JSONRepresentation] = [:]
        for element in self {
            guard let id = element[idPath], result.updateValue(element, forKey: id) == nil else { return nil }
        }
        return result
    }
}

extension JSONSchema {
    /// The schema of the value at `path`, or `nil` when the schema does not describe it.
    func schema(at path: JSONRepresentation.Path) -> JSONSchema? {
        var current: JSONSchema? = self
        for segment in path {
            current = switch (current?.unwrapped, segment) {
            case (.object(let properties, _)?, .key(let key)): properties.first { $0.key == key }?.value
            case (.tuple(let items)?, .index(let index)): index < items.count ? items[index] : nil
            case let (.keyValuePairs(values, keys)?, .index(index)): index.isMultiple(of: 2) ? keys : values
            case (.dictionary(let value, _)?, .key): value
            case (.array(let element)?, .index), (.set(let element)?, .index): element
            default: nil
            }
        }
        return current
    }

    /// `path` as the schema spells it: each array index as 0 and each
    /// dictionary key as `"*"`.
    func spelling(of path: JSONRepresentation.Path) -> JSONRepresentation.Path {
        var current: JSONSchema? = self
        var spelled: JSONRepresentation.Path = []
        for segment in path {
            switch (current?.unwrapped, segment) {
            case (.object(let properties, _)?, .key(let key)):
                spelled.append(segment)
                current = properties.first { $0.key == key }?.value
            case (.tuple(let items)?, .index(let index)):
                // Each position has its own schema, so it keeps its index.
                spelled.append(segment)
                current = index < items.count ? items[index] : nil
            case (.dictionary(let value, _)?, .key):
                spelled.append("*")
                current = value
            case let (.keyValuePairs(values, keys)?, .index(index)):
                // Every key is spelled as the first, and every value as the second.
                let isKey: Bool = index.isMultiple(of: 2)
                spelled.append(.index(isKey ? 0 : 1))
                current = isKey ? keys : values
            case (.array(let element)?, .index), (.set(let element)?, .index):
                spelled.append(.index(0))
                current = element
            default:
                spelled.append(segment)
                current = nil
            }
        }
        return spelled
    }
}

extension JSONSchema {
    /// This schema without any `.optional` or annotations around it.
    var unwrapped: JSONSchema {
        switch self {
        case .optional(let wrapped), .annotated(let wrapped, _): wrapped.unwrapped
        default: self
        }
    }
}
