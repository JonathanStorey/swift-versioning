import Synchronization

/// The one engine behind ``DefaultMerge``: it merges three versions of a JSON value in a single pass, guided by a schema
/// and by what the recorded type declares. A typed merge encodes its versions, merges them here and decodes the result,
/// so a value and its JSON always merge alike.
///
/// Where both sides changed a value:
/// - A `Codable` ``Mergeable`` type merges by its own merge. If that conflicts, so does the value.
/// - An object merges key by key, and a dictionary the same way, also one written as key-value pairs.
/// - An array or set of `Identifiable` elements merges by `id`, each element where its side put it.
/// - Any other set merges by membership, and any other array element by element, like lines.
/// - A tuple, such as a `ClosedRange`, is one value, since a mix of two sides' positions may be a value neither wrote.
/// - Anything else conflicts.
///
/// A metatype holds no state, and a `Mergeable` merge is a function of its arguments, so sharing them across threads is
/// safe.
struct JSONMerge: @unchecked Sendable {
    /// The schema of the values, or `nil` to infer one from them.
    var schema: JSONSchema?
    /// The type of each `Mergeable` value by its path in the schema, where an array's element is at index 0 and a
    /// dictionary's value at key `"*"`.
    var mergeables: [JSONRepresentation.Path: any (Mergeable & Codable).Type] = [:]
    /// The type of each `Identifiable` value by its path in the schema, with the path of its `id` inside its own JSON,
    /// or `nil` when only decoding the value gives its `id`.
    var identifiables: [JSONRepresentation.Path: (type: any (Identifiable & Decodable).Type, idPath: JSONRepresentation.Path?)] = [:]
}

extension JSONMerge {
    /// The guides recorded so far. Recording runs a type's `init(from:)` several times, and a type always records alike.
    private static let recorded = Mutex<[ObjectIdentifier: JSONMerge]>([:])

    /// The guide for `type`, or one that infers its schema when `JSONSchema` cannot describe `type`.
    init<T: Decodable>(for type: T.Type) {
        let id = ObjectIdentifier(type)
        if let known = Self.recorded.withLock({ $0[id] }) { self = known; return }
        // Recorded outside the lock, as it runs the type's own code.
        let guide: JSONMerge = (try? JSONSchema.recording(type)).map(JSONMerge.init(schema:mergeables:identifiables:)) ?? JSONMerge()
        Self.recorded.withLock { $0[id] = guide }
        self = guide
    }

    /// The merge of `ours` and `theirs`, with every conflict settled by `favoring`, or holding ours when it is `nil`,
    /// and the path of each conflict in the merge. Where a removal of an array's element stands although the other side
    /// changed it, the path is the array's.
    ///
    /// Without a base, nothing tells an addition from a removal, so what only one side has is kept, as a conflict.
    ///
    /// `isTyped` skips the merge of the outermost value's own type, which is what asked for this one.
    func merged(
        _ ours: JSONRepresentation, _ theirs: JSONRepresentation, base: JSONRepresentation?,
        favoring: KeepMerge<JSONRepresentation>?, isTyped: Bool = false
    ) -> (merged: JSONRepresentation, conflicts: [JSONRepresentation.Path]) {
        let schema: JSONSchema = schema ?? JSONSchema(inferredFrom: [ours, theirs] + (base.map { [$0] } ?? []))
        let keepsTheirs: Bool = if case .theirs? = favoring { true } else { false }
        var run = Run(isTwoWay: base == nil, keepsTheirs: keepsTheirs, countsAlike: !mergeables.isEmpty)
        let root = Place(schema: schema, guide: self, path: [], scope: schema.references(nil) ? [:] : nil)
        let merged = run.merge(ours, theirs, base: base, at: root, isTyped: isTyped)
        return (merged, run.conflicts)
    }
}

/// A place in the schema of the values one merge walks through, with all the merge needs to know there. Each place is
/// made once, so the elements of a list share theirs.
private final class Place {
    typealias Path = JSONRepresentation.Path

    /// The schema here as its container holds it, or `nil` for a value the schema does not describe.
    let schema: JSONSchema?
    /// The schema of the values themselves: `schema` with references followed, and without optionals and annotations.
    let shape: JSONSchema?
    let isOptional: Bool
    /// The type that merges the values here by its own merge.
    let mergeable: (any (Mergeable & Codable).Type)?

    private let guide: JSONMerge
    /// The path here as `guide` spells it. Inside a recursive type, it continues from the enclosing value that the
    /// reference names, so a tree's every node is merged as its root is.
    private let path: Path
    /// Each titled object from the root to here, by the anchor that references to it name, or `nil` when the schema
    /// holds no references.
    private let scope: [String: JSONSchema]?
    /// The paths of the objects in `scope`.
    private let paths: [String: Path]
    private var children: [Path.Segment: Place] = [:]

    init(schema: JSONSchema?, guide: JSONMerge, path: Path, scope: [String: JSONSchema]?, paths: [String: Path] = [:]) {
        self.schema = schema
        self.guide = guide
        isOptional = schema?.isOptional ?? false
        shape = schema?.shape(in: scope)
        if scope != nil, case .reference(let anchor)? = schema?.unwrapped { self.path = paths[anchor] ?? path } else { self.path = path }
        mergeable = guide.mergeables[self.path]
        self.scope = if let scope, let shape { shape.scope(scope) } else { scope }
        var paths = paths
        if scope != nil, case .object(_, let title?)? = shape { paths[JSONSchema.anchor(title)] = self.path }
        self.paths = paths
    }

    /// The place at `segment` inside this one, described by `schema`.
    func child(_ segment: Path.Segment, _ schema: @autoclosure () -> JSONSchema?) -> Place {
        if let known = children[segment] { return known }
        let child = Place(schema: schema(), guide: guide, path: path + [segment], scope: scope, paths: paths)
        children[segment] = child
        return child
    }

    /// `json` spelled one way, so that equal values are `==`.
    func canonical(_ json: JSONRepresentation) -> JSONRepresentation {
        json.canonical(under: schema, in: scope)
    }

    /// Whether both are missing, or both hold the same data, as this place's type reads it, along with any keys that
    /// it does not declare.
    func areSame(_ lhs: JSONRepresentation?, _ rhs: JSONRepresentation?) -> Bool {
        switch (lhs, rhs) {
        case (nil, nil): true
        case let (lhs?, rhs?): lhs.isEquivalent(to: rhs, under: schema, in: scope)
        default: false
        }
    }

    /// An element's `id`, as JSON where the JSON shows it, which compares much faster than an `AnyHashable`.
    enum ID: Hashable {
        case json(JSONRepresentation)
        case decoded(AnyHashable)
    }

    /// What reads the `id` of each value here, or `nil` when they have none: the value where their `Identifiable` type
    /// encodes its `id`, the `id` of the decoded value, or the value of an `"id"` property.
    private(set) lazy var id: ((JSONRepresentation) -> ID?)? = {
        /// The value at `idPath`, spelled one way, so that a `UUID` matches in either case.
        func value(at idPath: Path) -> (JSONRepresentation) -> ID? {
            let schema: JSONSchema? = shape?.schema(at: idPath)
            return { element in element[idPath].map { .json($0.canonical(under: schema)) } }
        }
        switch guide.identifiables[path] {
        case (_, let idPath?)?:
            return value(at: idPath)
        case (let type, nil)?:
            return { type.id(of: $0).map(ID.decoded) }
        case nil:
            guard case .object(let properties, _)? = shape, properties.contains(where: { $0.key == "id" }) else { return nil }
            return value(at: ["id"])
        }
    }()
}

/// One merge, with the conflicts it has met.
private struct Run {
    typealias Path = JSONRepresentation.Path

    let isTwoWay: Bool
    let keepsTheirs: Bool
    /// Whether a type may count two equal changes as two.
    let countsAlike: Bool
    /// Where the merge is now.
    var path: Path = []
    var conflicts: [Path] = []

    /// Merges a value both sides have. `base` is `nil` when there is no base, or when the base lacks the value, so that
    /// both sides added it.
    mutating func merge(_ ours: JSONRepresentation, _ theirs: JSONRepresentation, base: JSONRepresentation?, at place: Place, isTyped: Bool = false) -> JSONRepresentation {
        if let base {
            if place.areSame(theirs, base) { return ours }
            if place.areSame(ours, base) { return theirs }
        }
        // Both sides changed it. Two equal changes still merge where a type may count both, as a counter does.
        let isAlike: Bool = place.areSame(ours, theirs)
        if isAlike, base == nil || !countsAlike { return ours }

        let base: JSONRepresentation? = base == JSONRepresentation.null ? nil : base
        if ours != .null, theirs != .null {
            if !isTyped, let type = place.mergeable, let result = type.mergedJSON(ours, theirs, base: base) {
                switch result {
                case .success(let merged):
                    return merged
                case .failure(let conflict) where base != nil || isTwoWay:
                    // The type decides that the versions conflict, so its parts merge only to apply what does not.
                    let others = conflicts
                    let merged = mergeByShape(ours, theirs, base: base, isAlike: isAlike, at: place)
                    conflicts = others + conflict.inside(path).paths
                    return merged
                case .failure:
                    break  // Without the value in the base, its parts can still tell that each side added its own.
                }
            }
            return mergeByShape(ours, theirs, base: base, isAlike: isAlike, at: place)
        }
        return isAlike ? ours : conflict(ours, theirs)
    }

    /// Merges two values, neither `null`, by what the schema says they are.
    private mutating func mergeByShape(_ ours: JSONRepresentation, _ theirs: JSONRepresentation, base: JSONRepresentation?, isAlike: Bool, at place: Place) -> JSONRepresentation {
        // A collection both sides added merges as though the base held an empty one.
        switch (place.shape, ours, theirs) {
        case (.object(let properties, _)?, .object(let mine), .object(let yours)):
            return mergeKeys(mine, yours, base: base) { key in place.child(.key(key), properties.first(where: { $0.key == key })?.value) }
        case (.dictionary(let values, _)?, .object(let mine), .object(let yours)):
            let value: Place = place.child("*", values)
            return mergeKeys(mine, yours, base: base) { _ in value }
        case (nil, .object(let mine), .object(let yours)):
            return mergeKeys(mine, yours, base: base) { key in place.child(.key(key), nil) }
        case let (.keyValuePairs(values, keys)?, .array(mine), .array(yours)):
            if let merged = mergePairs(mine, yours, base: base?.arrayValue ?? [], keys: place.child(0, keys), values: place.child(1, values)) { return merged }
        case let (.array(items)?, .array(mine), .array(yours)):
            let item: Place = place.child(0, items)
            // By id first: as lines, an element one side moved and the other changed would be kept twice.
            if let merged = mergeByID(mine, yours, base: base?.arrayValue ?? [], of: item) { return merged }
            if let merged = mergeLines(mine, yours, base: base?.arrayValue, of: item) { return merged }
        case let (.set(items)?, .array(mine), .array(yours)):
            let item: Place = place.child(0, items)
            if let merged = mergeByID(mine, yours, base: base?.arrayValue ?? [], of: item) { return merged }
            if !isTwoWay { return mergeMembers(mine, yours, base: base?.arrayValue ?? [], of: item) }
        case let (nil, .array(mine), .array(yours)):
            if let merged = mergeLines(mine, yours, base: base?.arrayValue, of: place.child(0, nil)) { return merged }
        default:
            break
        }
        return isAlike ? ours : conflict(ours, theirs)
    }

    /// Adds a conflict here, and keeps the favored side.
    private mutating func conflict(_ ours: JSONRepresentation, _ theirs: JSONRepresentation) -> JSONRepresentation {
        conflicts.append(path)
        return keepsTheirs ? theirs : ours
    }

    /// Merges one entry of a container, which either side may lack, or returns `nil` when it goes. `segment` is where
    /// the entry stands if it stays. An entry of an array that goes has no index, so its conflict is at the array.
    private mutating func mergeEntry(_ ours: JSONRepresentation?, _ theirs: JSONRepresentation?, base: JSONRepresentation?, at place: Place, _ segment: Path.Segment) -> JSONRepresentation? {
        path.append(segment)
        defer { path.removeLast() }
        if let ours, let theirs { return merge(ours, theirs, base: base, at: place) }
        guard let changed = ours ?? theirs else { return nil }
        if isTwoWay {
            conflicts.append(path)
            return changed
        }
        guard let base else { return changed }  // One side added it.
        if place.areSame(changed, base) { return nil }  // The other side removed it.
        // One side removed what the other changed.
        let isKept: Bool = (theirs != nil) == keepsTheirs
        if !isKept, case .index? = path.last {
            conflicts.append(Path(path.dropLast()))
        } else {
            conflicts.append(path)
        }
        guard isKept else { return nil }  // Not in a ternary, where `nil` would read as JSON's `null`.
        return changed
    }

    // MARK: Objects

    /// Merges two objects key by key, in ours's key order with keys only theirs has at the end. A missing optional
    /// property counts as `null`.
    private mutating func mergeKeys(_ ours: JSONRepresentation.Object, _ theirs: JSONRepresentation.Object, base: JSONRepresentation?, place: (String) -> Place) -> JSONRepresentation {
        let (mine, yours) = (Dictionary(ours, uniquingKeysWith: { first, _ in first }), Dictionary(theirs, uniquingKeysWith: { first, _ in first }))
        var merged: JSONRepresentation.Object = []
        var seen: Set<String> = []
        for (key, _) in ours + theirs where seen.insert(key).inserted {
            let place: Place = place(key)
            let missing: JSONRepresentation? = place.isOptional ? .null : nil
            let original: JSONRepresentation? = isTwoWay ? nil : base?[key] ?? missing
            guard let value = mergeEntry(mine[key] ?? missing, yours[key] ?? missing, base: original, at: place, .key(key)) else { continue }
            // A side that lacks the key says `null` by leaving it out.
            if value == .null, missing != nil, mine[key] == nil || yours[key] == nil { continue }
            merged.append((key: key, value: value))
        }
        return .object(merged)
    }

    /// Merges two dictionaries written as key-value pairs entry by entry, as `mergeKeys` merges objects. A repeated key
    /// is read as its last value, as `Dictionary` reads it. `nil` when a side has an odd count, which `Dictionary` does
    /// not decode.
    private mutating func mergePairs(_ ours: [JSONRepresentation], _ theirs: [JSONRepresentation], base: [JSONRepresentation], keys: Place, values: Place) -> JSONRepresentation? {
        guard [ours, theirs, base].allSatisfy({ $0.count.isMultiple(of: 2) }) else { return nil }
        /// Each value by its key, spelled one way.
        func entries(_ elements: [JSONRepresentation]) -> [JSONRepresentation: JSONRepresentation] {
            var entries: [JSONRepresentation: JSONRepresentation] = [:]
            for index in stride(from: 0, to: elements.count, by: 2) { entries[keys.canonical(elements[index])] = elements[index + 1] }
            return entries
        }
        let (mine, yours, original) = (entries(ours), entries(theirs), entries(base))
        let all: [JSONRepresentation] = ours + theirs
        var merged: [JSONRepresentation] = []
        var seen: Set<JSONRepresentation> = []
        for index in stride(from: 0, to: all.count, by: 2) {
            let key: JSONRepresentation = keys.canonical(all[index])
            guard seen.insert(key).inserted else { continue }
            if let value = mergeEntry(mine[key], yours[key], base: isTwoWay ? nil : original[key], at: values, .index(merged.count + 1)) {
                merged += [all[index], value]
            }
        }
        return .array(merged)
    }

    // MARK: Arrays

    /// Merges two arrays by the `id` of each element: in ours's order, unless only theirs reordered, with the other
    /// side's additions after the element each follows there. `nil` when the elements have no `id`, or two of one side
    /// have the same.
    private mutating func mergeByID(_ ours: [JSONRepresentation], _ theirs: [JSONRepresentation], base: [JSONRepresentation], of item: Place) -> JSONRepresentation? {
        guard let id = item.id else { return nil }
        // Each `id` met is numbered, so that it is hashed only once.
        var numbers: [Place.ID: Int] = [:]
        var orders: [[Int]] = []
        for side in [ours, theirs, base] {
            var order: [Int] = []
            for element in side {
                guard let id = id(element) else { return nil }
                let next: Int = numbers.count
                order.append(numbers[id, default: next])
                if order.last == next { numbers[id] = next }
            }
            guard Set(order).count == order.count else { return nil }
            orders.append(order)
        }
        /// The elements of `side` by the number of their `id`.
        func elements(_ side: [JSONRepresentation], _ order: [Int]) -> [JSONRepresentation?] {
            var result: [JSONRepresentation?] = Array(repeating: Optional.none, count: numbers.count)
            for (number, element) in zip(order, side) { result[number] = element }
            return result
        }
        let (mine, yours, original) = (elements(ours, orders[0]), elements(theirs, orders[1]), elements(base, orders[2]))
        /// Whether `side` reordered the elements it shares with the base.
        func isReordered(_ side: [JSONRepresentation?], _ order: [Int]) -> Bool {
            order.filter { original[$0] != nil } != orders[2].filter { side[$0] != nil }
        }
        let theirsLead: Bool = !isReordered(mine, orders[0]) && isReordered(yours, orders[1])
        let (leader, follower): ([Int], [Int]) = theirsLead ? (orders[1], orders[0]) : (orders[0], orders[1])

        // Which elements stay, and in what order, is settled before any merges, so that a conflict's path can name the
        // place its element ends at.
        func stays(_ number: Int) -> Bool {
            guard mine[number] == nil || yours[number] == nil, let was = original[number], let changed = mine[number] ?? yours[number] else { return true }
            return !item.areSame(changed, was) && (yours[number] != nil) == keepsTheirs
        }
        var order: [Int] = leader.filter(stays)
        var kept: Set<Int> = Set(order)
        let led: Set<Int> = Set(leader)
        var predecessor: Int?
        for number in follower {
            if !led.contains(number), stays(number) {
                order.insert(number, at: predecessor.flatMap { order.firstIndex(of: $0) }.map { $0 + 1 } ?? 0)
                kept.insert(number)
            }
            if kept.contains(number) { predecessor = number }
        }
        var merged: [JSONRepresentation] = []
        for number in order {
            if let element = mergeEntry(mine[number], yours[number], base: original[number], at: item, .index(merged.count)) { merged.append(element) }
        }
        // An element that a removal took although the other side changed it is a conflict of the whole array.
        for number in orders[0] + orders[1] where !kept.contains(number) {
            _ = mergeEntry(mine[number], yours[number], base: original[number], at: item, .index(merged.count))
        }
        return .array(merged)
    }

    /// Merges two sets by membership: what both kept, and what either added.
    private func mergeMembers(_ ours: [JSONRepresentation], _ theirs: [JSONRepresentation], base: [JSONRepresentation], of item: Place) -> JSONRepresentation {
        let (mine, yours, original) = (Set(ours.map(item.canonical)), Set(theirs.map(item.canonical)), Set(base.map(item.canonical)))
        let kept = ours.filter { element in
            let element = item.canonical(element)
            return yours.contains(element) || !original.contains(element)
        }
        let added = theirs.filter { element in
            let element = item.canonical(element)
            return !mine.contains(element) && !original.contains(element)
        }
        return .array(kept + added)
    }

    /// Merges two arrays element by element, like lines, or returns `nil` when they cannot merge. An element both sides
    /// replaced merges by its shape, and without a base, arrays of the same length merge position by position.
    private mutating func mergeLines(_ ours: [JSONRepresentation], _ theirs: [JSONRepresentation], base: [JSONRepresentation]?, of item: Place) -> JSONRepresentation? {
        guard let base else {
            guard ours.count == theirs.count else { return nil }
            return .array(ours.indices.compactMap { mergeEntry(ours[$0], theirs[$0], base: nil, at: item, .index($0)) })
        }
        let others = conflicts
        let merged = try? ours.mergingElements(with: theirs, from: base) { ours, theirs, base throws(MergeConflict) in
            let element = merge(ours, theirs, base: base, at: item)
            guard conflicts.count == others.count else { throw MergeConflict() }
            return element
        }
        // A conflict in one element is a conflict of the whole array.
        conflicts = others
        return merged.map { .array($0) }
    }
}

private extension Identifiable where Self: Decodable {
    /// The `id` of the value `json` decodes to, or `nil` when it does not decode.
    static func id(of json: JSONRepresentation) -> AnyHashable? {
        json.decoded(Self.self).map { AnyHashable($0.id) }
    }
}

private extension Mergeable where Self: Codable {
    /// `ours` merged with `theirs` by this type's own merge, or `nil` when a version does not decode, as a newer
    /// version's may not.
    static func mergedJSON(_ ours: JSONRepresentation, _ theirs: JSONRepresentation, base: JSONRepresentation?) -> Result<JSONRepresentation, MergeConflict>? {
        guard let mine = ours.decoded(Self.self), let yours = theirs.decoded(Self.self) else { return nil }
        do throws(MergeConflict) {
            let merged: Self
            if let base {
                guard let original = base.decoded(Self.self) else { return nil }
                merged = try mine.merging(with: yours, from: original)
            } else {
                merged = try mine.merging(with: yours)
            }
            return (try? JSONRepresentation(merged)).map { .success($0) }
        } catch {
            return .failure(error)
        }
    }
}

extension JSONRepresentation {
    /// This value decoded as `T`, or `nil`. It is wrapped in an array, since
    /// a top-level fragment is not decodable everywhere.
    func decoded<T: Decodable>(_ type: T.Type) -> T? {
        (try? JSONRepresentation.array([self]).decode([T].self))?.first
    }
}
