extension JSONRepresentation {
    /// This value, ours, merged with `theirs`, guided by `schema`, along with
    /// the path of every value the two sides changed differently.
    ///
    /// A value only one side changed keeps that side. Where both changed it:
    /// - An object merges key by key, and a `Dictionary` the same way, also
    ///   one written as key-value pairs, whose entries are matched by key.
    /// - A `Set` merges by membership: an element either side added is kept,
    ///   and one either side removed is dropped.
    /// - An array merges element by element, like lines. If it cannot, the
    ///   conflict is the whole array.
    /// - A tuple, such as a `ClosedRange` or a `Duration`, is one value: its
    ///   positions are not merged apart, since a mix of two sides' positions,
    ///   such as one side's lower bound with the other's upper bound, may be
    ///   a value neither wrote or one that does not decode.
    /// - Anything else conflicts.
    ///
    /// At each conflicting path, `merged` holds ours, so `ours[path]`,
    /// `theirs[path]` and `base?[path]` show what each side has there. A key
    /// one side removed while the other changed it conflicts too.
    ///
    /// Without a `base`, only what both sides share merges: objects key by
    /// key where both have the key, arrays of the same length element by
    /// element, and sets with the same elements.
    ///
    /// ```swift
    /// let (merged, conflicts) = ours.merging(theirs, base: base, under: try JSONSchema(for: Note.self))
    /// ```
    public func merging(_ theirs: JSONRepresentation, base: JSONRepresentation?, under schema: JSONSchema) -> (merged: JSONRepresentation, conflicts: [Path]) {
        var conflicts: [Path] = []
        let merged = merging(theirs, base: base, under: schema, at: [], conflicts: &conflicts)
        return (merged, conflicts)
    }
}

extension JSONRepresentation {
    /// Merges `ours`, `theirs` and the base of the array at a path, whose
    /// elements a schema describes, adding what conflicts.
    typealias ArrayMerge = (_ ours: [JSONRepresentation], _ theirs: [JSONRepresentation], _ base: [JSONRepresentation]?, _ items: JSONSchema, _ path: Path, _ conflicts: inout [Path]) -> [JSONRepresentation]?

    /// Merges as the public `merging(_:base:under:)` does. A `nil` schema,
    /// such as for a key the schema does not declare, merges objects key by
    /// key and arrays element by element.
    ///
    /// `byID` merges an array both sides changed by the ids of its elements, or
    /// returns `nil` for one without them, which merges element by element. An
    /// element inside another array is at index 0 of its path there.
    func merging(
        _ theirs: JSONRepresentation, base: JSONRepresentation?, under schema: JSONSchema?, at path: Path, conflicts: inout [Path],
        byID: ArrayMerge = { _, _, _, _, _, _ in nil }
    ) -> JSONRepresentation {
        // Changes are found by value, including in keys the schema does not
        // declare, so neither side's changes are lost.
        if let base {
            if theirs.isEquivalent(to: base) { return self }
            if isEquivalent(to: base) { return theirs }
        }
        if isEquivalent(to: theirs) { return self }

        // Both sides changed it, differently.
        switch (schema?.flattened, self, theirs) {
        case (.optional(let wrapped)?, _, _) where self != .null && theirs != .null:
            return merging(theirs, base: base == JSONRepresentation.null ? nil : base, under: wrapped, at: path, conflicts: &conflicts, byID: byID)
        case (.object(let properties, _)?, .object, .object):
            return mergingKeys(theirs, base: base, at: path, conflicts: &conflicts, byID: byID) { key in properties.first { $0.key == key }?.value }
        case (.tuple?, .array, .array):
            // Both sides changed one value differently.
            break
        case let (.keyValuePairs(values, keys)?, .array(ours), .array(theirs)):
            if let merged = Self.mergingPairs(ours, theirs, base: base, keys: keys, values: values, at: path, conflicts: &conflicts, byID: byID) { return merged }
        case (.dictionary(let values, _)?, .object, .object):
            return mergingKeys(theirs, base: base, at: path, conflicts: &conflicts, byID: byID) { _ in values }
        case (nil, .object, .object):
            return mergingKeys(theirs, base: base, at: path, conflicts: &conflicts, byID: byID) { _ in nil }
        case let (.set(items)?, .array(ours), .array(theirs)):
            if let merged = Self.mergingMembers(ours, theirs, base: base, under: items) { return merged }
        case let (.array(items)?, .array(ours), .array(theirs)):
            // By id first: as lines, an element one side moved and the other changed would be kept twice.
            if let merged = byID(ours, theirs, base?.elements, items, path, &conflicts) { return .array(merged) }
            if let merged = Self.mergingElements(ours, theirs, base: base, under: items, at: path, conflicts: &conflicts, byID: byID) { return merged }
        case let (nil, .array(ours), .array(theirs)):
            if let merged = Self.mergingElements(ours, theirs, base: base, under: nil, at: path, conflicts: &conflicts, byID: byID) { return merged }
        default:
            break
        }
        conflicts.append(path)
        return self
    }
}

private extension JSONRepresentation {
    /// Merges two objects key by key, in ours's key order with keys only
    /// theirs has at the end. A missing optional property counts as `null`.
    func mergingKeys(_ theirs: JSONRepresentation, base: JSONRepresentation?, at path: Path, conflicts: inout [Path], byID: ArrayMerge, schemaForKey: (String) -> JSONSchema?) -> JSONRepresentation {
        guard case .object(let ours) = self, case .object(let other) = theirs else { return self }
        var keys = ours.map { $0.key }
        keys += other.map { $0.key }.filter { !keys.contains($0) }
        var merged: Object = []
        for key in keys {
            let schema = schemaForKey(key)
            let missing: JSONRepresentation? = schema?.isOptional == true ? .null : nil
            let (mine, yours) = (self[key], theirs[key])
            let (lhs, rhs) = (mine ?? missing, yours ?? missing)
            var keyPath = path
            keyPath.append(.key(key))
            let value: JSONRepresentation?
            if let base {
                let original = base[key] ?? missing
                if rhs.isEquivalent(to: original) {
                    value = mine
                } else if lhs.isEquivalent(to: original) {
                    value = yours
                } else if let lhs, let rhs {
                    value = lhs.merging(rhs, base: original, under: schema, at: keyPath, conflicts: &conflicts, byID: byID)
                } else {
                    conflicts.append(keyPath)
                    value = mine
                }
            } else if let lhs, let rhs {
                value = lhs.merging(rhs, base: nil, under: schema, at: keyPath, conflicts: &conflicts, byID: byID)
            } else {
                conflicts.append(keyPath)
                value = mine
            }
            if let value { merged.append((key: key, value: value)) }
        }
        return .object(merged)
    }

    /// Merges two dictionaries written as key-value pairs entry by entry, as
    /// `mergingKeys` merges objects,
    /// matching keys by equivalence. Entries keep ours's order, with keys
    /// only theirs has at the end. A conflict's path is the index of the
    /// value in the merged array. `nil` when any side has an odd count, which
    /// `Dictionary` does not decode.
    static func mergingPairs(_ ours: [JSONRepresentation], _ theirs: [JSONRepresentation], base: JSONRepresentation?, keys: JSONSchema, values: JSONSchema, at path: Path, conflicts: inout [Path], byID: ArrayMerge) -> JSONRepresentation? {
        typealias Entries = [(key: JSONRepresentation, value: JSONRepresentation)]
        /// The entries of a flat array, keeping the last value of a repeated key, as `Dictionary` reads it.
        func entries(_ elements: [JSONRepresentation]) -> Entries? {
            guard elements.count.isMultiple(of: 2) else { return nil }
            var entries: Entries = []
            for index in stride(from: 0, to: elements.count, by: 2) {
                entries.removeAll { $0.key.isEquivalent(to: elements[index], under: keys) }
                entries.append((key: elements[index], value: elements[index + 1]))
            }
            return entries
        }
        func value(for key: JSONRepresentation, in entries: Entries) -> JSONRepresentation? {
            entries.first { $0.key.isEquivalent(to: key, under: keys) }?.value
        }
        guard let mine = entries(ours), let yours = entries(theirs) else { return nil }
        var original: Entries? = nil
        if let base {
            guard case .array(let elements) = base, let baseEntries = entries(elements) else { return nil }
            original = baseEntries
        }

        let order: [JSONRepresentation] = mine.map(\.key) + yours.map(\.key).filter { key in value(for: key, in: mine) == nil }
        var merged: [JSONRepresentation] = []
        for key in order {
            let (lhs, rhs) = (value(for: key, in: mine), value(for: key, in: yours))
            var valuePath = path
            valuePath.append(.index(merged.count + 1))
            let result: JSONRepresentation?
            if let original {
                let old = value(for: key, in: original)
                if rhs.isEquivalent(to: old) {
                    result = lhs
                } else if lhs.isEquivalent(to: old) {
                    result = rhs
                } else if let lhs, let rhs {
                    result = lhs.merging(rhs, base: old, under: values, at: valuePath, conflicts: &conflicts, byID: byID)
                } else {
                    conflicts.append(valuePath)
                    result = lhs
                }
            } else if let lhs, let rhs {
                result = lhs.merging(rhs, base: nil, under: values, at: valuePath, conflicts: &conflicts, byID: byID)
            } else {
                conflicts.append(valuePath)
                result = lhs
            }
            if let result { merged += [key, result] }
        }
        return .array(merged)
    }

    /// Merges two sets by membership, matching elements by equivalence, or
    /// `nil` when they cannot merge.
    static func mergingMembers(_ ours: [JSONRepresentation], _ theirs: [JSONRepresentation], base: JSONRepresentation?, under items: JSONSchema) -> JSONRepresentation? {
        func contains(_ elements: [JSONRepresentation], _ element: JSONRepresentation) -> Bool {
            elements.contains { $0.isEquivalent(to: element, under: items) }
        }
        guard case .array(let base)? = base else {
            let same = ours.count == theirs.count && ours.allSatisfy { contains(theirs, $0) }
            return same ? .array(ours) : nil
        }
        let kept = ours.filter { contains(theirs, $0) || !contains(base, $0) }
        let added = theirs.filter { !contains(ours, $0) && !contains(base, $0) }
        return .array(kept + added)
    }

    /// Merges two arrays element by element, or `nil` when they cannot
    /// merge. With a base, an element both sides replaced merges by its
    /// shape. Without one, arrays of the same length merge position by
    /// position.
    static func mergingElements(_ ours: [JSONRepresentation], _ theirs: [JSONRepresentation], base: JSONRepresentation?, under items: JSONSchema?, at path: Path, conflicts: inout [Path], byID: ArrayMerge) -> JSONRepresentation? {
        guard case .array(let base)? = base else {
            guard ours.count == theirs.count else { return nil }
            var merged: [JSONRepresentation] = []
            for index in ours.indices {
                var elementPath = path
                elementPath.append(.index(index))
                merged.append(ours[index].merging(theirs[index], base: nil, under: items, at: elementPath, conflicts: &conflicts, byID: byID))
            }
            return .array(merged)
        }
        let merged = try? ours.mergingElements(with: theirs, from: base) { ours, theirs, base throws(MergeConflict) in
            var inner: [Path] = []
            let element = ours.merging(theirs, base: base, under: items, at: path + [.index(0)], conflicts: &inner, byID: byID)
            guard inner.isEmpty else { throw MergeConflict() }
            return element
        }
        return merged.map { .array($0) }
    }
}

private extension Optional<JSONRepresentation> {
    /// Whether both are missing, or both are present and equivalent.
    func isEquivalent(to other: JSONRepresentation?) -> Bool {
        switch (self, other) {
        case (nil, nil): true
        case let (lhs?, rhs?): lhs.isEquivalent(to: rhs)
        default: false
        }
    }
}
