# swift-versioning

Swift-first JSON for `Codable` types: a value tree that matches `JSONEncoder`,
schemas that describe a type and tell you whether two versions of it can read
each other's data, and differences between two values that can be applied,
inverted and stored.

## Installation

```swift
.package(url: "https://github.com/JonathanStorey/swift-versioning", from: "0.1.0")
```

Then add the product to a target:

```swift
.product(name: "Versioning", package: "swift-versioning")
```

```swift
import Versioning
```

## JSONRepresentation

`JSONRepresentation` is a JSON value as an enum: `null`, `bool`, `number`,
`string`, `array` and `object`. Numbers keep their exact text, so a 64-bit
integer never loses precision, and objects keep their key order while
comparing equal regardless of it.

```swift
struct Settings: Codable {
    var theme: String
    var fontSize: Int
    var tags: [String]
}

let json = try JSONRepresentation(Settings(theme: "dark", fontSize: 14, tags: ["a"]))
print(json)                      // {"theme":"dark","fontSize":14,"tags":["a"]}
json["theme"]                    // Optional(.string("dark"))
json["tags"]?[0]                 // Optional(.string("a"))

let settings = try json.decode(Settings.self)
```

`init(_:)` produces the same value as a default `JSONEncoder()`, built
directly as a tree. `decode(_:)` reads it back with `JSONDecoder` after
checking that every number is valid JSON and no object repeats a key.

`init(parsing:)` reads JSON text, as `Data` or `String`, into the same tree
`JSONDecoder` builds, with object keys in document order. It reads the bytes
by hand, about ten times faster than decoding a `JSONRepresentation` with
`JSONDecoder`, and throws `DecodingError.dataCorrupted` for invalid JSON, a
repeated key, or nesting deeper than 512:

```swift
let stored = try JSONRepresentation(parsing: #"{"theme":"dark","fontSize":14}"#)
```

Values can also be written as literals:

```swift
let value: JSONRepresentation = ["name": "Ada", "scores": [1, 2.5], "nickname": nil]
```

`JSONRepresentation` is `Codable`, `Hashable` and `Sendable`. Encoding a
representation with `JSONEncoder` writes the same bytes as encoding the
original value, as long as both use `.sortedKeys`. Without it, `JSONEncoder`
does not promise a key order.

### Defaults

A type that gains a required property can no longer decode what an older
version wrote, because `JSONDecoder` throws `keyNotFound`. Passing
`defaults` fills a missing property, at any depth, with an empty value when
its type belongs to a kind you choose:

```swift
let settings = try json.decode(Settings.self, defaults: [.booleans, .numbers, .strings, .collections])
let fromData = try JSONDecoder().decode(Settings.self, from: data, defaults: [.strings, .collections])
```

| Kind | Types | Empty value |
|---|---|---|
| `.booleans` | `ExpressibleByBooleanLiteral`, such as `Bool` | `false` |
| `.numbers` | `ExpressibleByIntegerLiteral` or `FloatLiteral`, such as `Int`, `Double` and `Decimal` | `0` |
| `.strings` | `ExpressibleByStringLiteral`, such as `String` | `""` |
| `.collections` | `ExpressibleByArrayLiteral` or `DictionaryLiteral`, such as `Array`, `Set` and `Dictionary`, and `Data` | empty |
| `.dates` | `Date` | `Date.distantPast` |
| `.uuids` | `UUID` | all zeros |

Kinds go by Swift type, not JSON shape. A `Date` is written as a number and a
`UUID` as a string, but only `.dates` and `.uuids` fill them, so leaving those
out keeps them required. That is usually right: a placeholder date reads as
real, and every missing UUID gets the same value. `URL` and raw-value enums
are never filled by a kind.

A type can supply its own value instead by conforming to `JSONDefaultable`,
which comes before any kind. This covers structs and enums you own:

```swift
struct Layout: Codable, JSONDefaultable {
    var columns: Int
    static var defaultValue: Layout { Layout(columns: 1) }
}
```

No literal initializer is called. The empty value is decoded, so a type that
rejects it, such as one that refuses empty text, gets no default. A property
wrapper that leaves its value's JSON as it is takes its value's default.

Only a missing property is filled. A value of the wrong type, a required
`null` or an unknown enum case was written by a version this one cannot read,
and inventing a value there would overwrite it on the next save, so it still
fails. Plain `decode(_:)` never fills anything, and the `JSONDecoder`
overload keeps the decoder's strategies and `userInfo`.

### Paths

A `JSONRepresentation.Path` locates a value inside another. It is a
collection of `.key` and `.index` segments, written as array literals and
described in JSONPath notation.

```swift
var json: JSONRepresentation = ["rooms": [["name": "A"], ["name": "B"]]]
let path: JSONRepresentation.Path = ["rooms", 1, "name"]
print(path)                      // $.rooms[1].name
json[path]                       // Optional(.string("B"))
json[path] = "C"                 // replaces the value at the path
JSONRepresentation.Path("$.rooms[0].name") // parses the description back
```

Each segment is a `CodingKey`, so a `DecodingError`'s `codingPath` converts
to a path that points at the failing value.

## JSONSchema

`JSONSchema(for:)` describes the JSON a default `JSONEncoder()` writes for a
`Decodable` type. Property names come from `CodingKeys`, optional properties
are marked optional, and `String` and `Int` raw-value enums list their cases.

```swift
let schema = try JSONSchema(for: Settings.self)
print(schema)                    // JSON Schema text
schema.json                      // a 2020-12 document with "$schema"
```

Schemas are written in [JSON Schema draft 2020-12](https://json-schema.org/draft/2020-12),
using only keywords that dialect defines, so the schema says more than the
JSON's shape:

| Swift | Schema | 2020-12 keywords |
| --- | --- | --- |
| `UUID` | `.string(format: .uuid)` | `"format": "uuid"` |
| `URL` | `.string(format: .uriReference)` | `"format": "uri-reference"` |
| `Data` | `.string(format: .base64)` | `"contentEncoding": "base64"` |
| `Date` | `.number(format: .date)` | `"format": "seconds-since-2001"` |
| `Decimal` | `.number(format: .decimal)` | `"format": "decimal"` |
| `Float` | `.number(format: .float)` | `"format": "float"` |
| `Int8`, `UInt16`, … | `.integer(minimum: -128, maximum: 127)` | `"minimum"`, `"maximum"` |
| `UInt`, `UInt64` | `.integer(minimum: 0)` | `"minimum": 0` |
| `Set<Element>` | `.set(element)` | `"uniqueItems": true` |
| `ClosedRange<Int>`, `CGPoint` | `.tuple([.integer(), .integer()])` | `"prefixItems"`, `"minItems"` |
| `CaseIterable` enum without raw values | `.cases([(case, payload)])` | `"oneOf"` |
| `[String: Value]` | `.dictionary(value)` | `"additionalProperties": <value>` |
| `[Int: Value]` | `.dictionary(value, keys: .integer())` | `"propertyNames": {"type": "string", "pattern": "^[+-]?[0-9]+$"}` |

A struct, class or raw-value enum also records its Swift name as a `title`,
such as `"title": "Note"`. `title` is a 2020-12 annotation, so it describes
the schema without changing what it accepts. Equality, compatibility and `id`
ignore it, so renaming a type keeps its schema the same.

A type that conforms to `JSONAnnotatable` adds its `JSONAnnotation`s to the
schema of every value it wraps. A property wrapper conforms through
`JSONAnnotatedWrapper`, which supplies its `Codable` conformance so the JSON
is unchanged, and keeps a wrapped optional optional: missing decodes as `nil`,
and `nil` is left out.

```swift
@propertyWrapper
struct Deprecated<Value: Codable>: JSONAnnotatedWrapper {
    var wrappedValue: Value
    init(wrappedValue: Value) { self.wrappedValue = wrappedValue }
    static var annotations: Set<JSONAnnotation> { [.deprecated, .description("Use title instead.")] }
}

struct Note: Codable {
    @Deprecated var name: String   // "name": {"type": "string", "deprecated": true, "description": "Use title instead."}
}
```

The annotations are the 2020-12 keywords `description`, `$comment`,
`deprecated`, `readOnly` and `writeOnly`, plus custom keywords written with
an `x-` prefix, such as `.keyword("indexed")` for `"x-indexed": true`.
Wrappers stack. A keyword's values merge, so `@Queryable @Sortable` can
write `"x-cloudkit": ["queryable", "sortable"]`, and a repeated flag or text
is kept once. Two different texts for `description` or `$comment`, or
`readOnly` with `writeOnly`, throw. Like
`title`, annotations never change equality, compatibility, merging or `id`.

A dictionary keyed by any `CodingKeyRepresentable` type also records as
`.dictionary`, since `JSONEncoder` writes it as an object, and its `keys`
schema says which key text decodes. A `String` key accepts any text and an
`Int` key a whole number. A raw-value enum key records its raw type, with
its raw values as `cases` when it is `CaseIterable`, written as
`propertyNames`. So `contains` refuses `{"abc": "x"}` for `[Int: String]`,
and `isCompatible` refuses a change from `String` keys to `Int` keys, though
`String` keys can read what `Int` keys wrote. Other keys, such as `UUID` or
an enum with associated values, are written as an array of keys and values
in turn, which has no schema, so `JSONSchema(for:)` throws.

An enum is a closed set of values, so its schema lists them, and an enum
must conform to `CaseIterable` for `JSONSchema(for:)` to record it. A
raw-value enum records its raw values as `cases`. An enum without raw
values, which `JSONEncoder` writes as an object whose one key is its case,
records `.cases`, written as JSON Schema `oneOf` with one alternative per
case. Its `allCases` lists one value of each case, with any payloads:

```swift
enum Shape: Codable, CaseIterable {
    case circle(radius: Double)   // {"circle": {"radius": 2}}
    case point(Int, Int)          // {"point": {"_0": 1, "_1": 2}}
    case none                     // {"none": {}}
    static var allCases: [Shape] { [.circle(radius: 0), .point(0, 0), .none] }
}

try JSONSchema(for: Shape.self)
// .cases([("circle", .object([("radius", .number())])),
//         ("point", .object([("_0", .integer()), ("_1", .integer())])),
//         ("none", .object([]))], title: "Shape")
```

`contains` requires exactly one known case key, as the synthesized
`init(from:)` does. Adding a case keeps old data readable, and removing one
does not. A case may hold the enum itself, as an `indirect` case does, which
records a reference. An enum that does not list its cases throws, naming
`CaseIterable` as the fix, even when it is `JSONDefaultable`, since its
schema would otherwise accept values it does not decode.

An array read by position, such as `ClosedRange`'s `[lower, upper]` or
`CGPoint`'s `[x, y]`, records `.tuple`, written as `prefixItems` with
`minItems`. Extra elements are ignored, as `JSONDecoder` ignores them.

`JSONSchema(for:)` reads a type by running its `init(from:)` on stand-in
values: `""`, `0` and `false`. A type those cannot build, such as one that
rejects empty values, is built from its `JSONDefaultable.defaultValue`
instead and records its raw type. A struct that reads its keys at run time
records `.any` from its default. Without the conformance, such a type throws.

A type that holds itself through an `Optional`, `Array`, `Set` or
`Dictionary`, such as a tree node's children, records a reference to itself
there. The enclosing object declares `"$anchor": "Node"` and the recursive
spot writes `"$ref": "#Node"`, both 2020-12 keywords, so the schema stays
finite. `contains` and compatibility follow references. Merging and
differences treat a referenced value as one without a schema.

`seconds-since-2001`, `decimal` and `float` are custom formats, which 2020-12
allows. A validator that does not know them accepts any number, and a `Date`,
`Decimal` or `Float` property decodes any number, so they never change
compatibility.

`Int`, `Int64`, `UInt` and `UInt64` have no upper bound, so a schema is the
same on every platform. Stored schemas are read back with `Codable`, with or
without `"$schema"`.

### Compatibility

The three checks follow the rules `JSONDecoder` actually applies: extra keys
are ignored, an optional property may be missing or `null`, an integer is
accepted where a number is expected, and enum cases and integer bounds must
cover what the other side can send. A `UUID` reader does not accept any
string, and a `Set` reader does not accept an array, because it would drop
repeated elements.

```swift
let saved = try JSONSchema(for: SettingsV1.self)
let current = try JSONSchema(for: SettingsV2.self)

current.isSuperset(of: saved)    // V2 can read everything V1 wrote
current.isSubset(of: saved)      // V1 can read everything V2 writes
current.isCompatible(with: saved) // both directions
```

`contains(_:)` asks the same question of a single value: whether the type
behind the schema can decode it.

```swift
current.contains(storedJSON)     // V2 can decode this stored value
```

### Identity

`id` is a stable `UUID` computed from the schema alone: the ``Checksum`` of
its JSON text with every object's keys sorted. It is the same on every
platform, launch and Swift version, and equal schemas share it, so it works as
a version tag for stored data. Compatibility is not transitive, so use the
checks above rather than comparing ids when versions differ.

A schema stored with `Codable` reads back to an equal schema with the same
`id`.

## JSONDifference

`difference(from:)` lists the changes that turn one value into another.
Changes are deep, so an edit inside a nested object is reported at its own
path, and numbers compare by value, so `1` and `1.0` are not a change.

```swift
let old: JSONRepresentation = ["keep": 1, "drop": "x", "change": "A"]
let new: JSONRepresentation = ["keep": 1, "change": "B", "add": true]

let difference = new.difference(from: old)
print(difference)
// - $.drop: "x"
// ~ $.change: "A" → "B"
// + $.add: true

old.applying(difference) == new             // true
new.applying(difference.inverted()) == old  // true
```

A `JSONDifference` is a collection of `Change` values, removals first, each
either `.remove` or `.insert` with a `path`, an `element` and an optional
`associatedWith` segment. A linked removal and insertion form a replacement
(`~`) when their elements differ, or a move (`>`) when they are the same.
Moves are inferred, so a reordered array or a renamed key is reported as
moves rather than as removals and insertions:

```text
> $[2] → $[0]: "z"
> $.nickname → $.alias: {"first":"Ada"}
```

`applying(_:)` returns `nil` when the difference does not fit, such as when a
removed value is not where the difference expects it.

### Differences a type can see

`difference(from:as:)` compares two values the way a `Decodable` type reads
them. Keys the type does not declare are ignored, and an optional property
that is missing or `null` counts as unchanged. This suits stored data, where
the question is what changed for the current version of the type.

```swift
let stored: JSONRepresentation = ["theme": "dark", "fontSize": 14, "tags": ["a"], "legacy": true]
let current = try JSONRepresentation(Settings(theme: "light", fontSize: 14, tags: ["a"]))

print(current.difference(from: stored))
// ~ $.theme: "dark" → "light"
// - $.legacy: true

print(try current.difference(from: stored, as: Settings.self))
// ~ $.theme: "dark" → "light"
```

Applying it to `stored` gives a value that `Settings` decodes the same as
`current`. It throws when `JSONSchema(for:)` cannot describe the type.

### Storing a difference

`JSONDifference` is `Codable`, `Hashable` and `Sendable`. It encodes as a
JSON Patch (RFC 6902) that any patch library can apply, and its `description`
is the readable form shown above.

```json
[{"op": "test", "path": "/theme", "value": "dark", "associatedWith": "theme"},
 {"op": "add", "path": "/theme", "value": "light", "associatedWith": "theme"}]
```

A removal is a `test` of the old value, then a `remove` unless the `add` that
follows replaces it in place. `associatedWith` links a moved or replaced
value to its partner, and `jsonPath` appears when a key such as `"0"` would
otherwise read as an index. Patch readers ignore both. Decoding reads these
patches back, and throws on `replace`, `move`, `copy` or a `remove` without
its `test`, since a difference must know every value it removes.

## DiffableByElement

`DiffableByElement` is the shape `Array` already has: `difference(from:by:)`
measures a change one element at a time as a `CollectionDifference`, and
`applying(_:)` replays it. Code written against the protocol can edit a copy,
measure the change and apply it elsewhere, such as to a store that records
each insertion and removal. `inverse()` gives the undo.

```swift
struct Tag: Identifiable { var id: Int }

let tags: [Tag] = [Tag(id: 1), Tag(id: 2), Tag(id: 3)]
var edited = tags
edited.removeFirst()
edited.append(Tag(id: 1))

let difference = edited.difference(from: tags) { $0.id == $1.id }
tags.applying(difference)                // ids 2, 3, 1
edited.applying(difference.inverse())    // ids 1, 2, 3
```

`Array` conforms with no code of its own, since the standard library already
gives any bidirectional, range-replaceable collection both methods, so any
such collection can conform with an empty extension. Elements that are
`Equatable` also get `difference(from:)` with no closure.

`Optional` conforms as zero or one element. Its offsets carry no meaning, so
applying ignores them: a removal makes it `nil` and an insertion sets the
wrapped value, a replacement is a removal and an insertion, and its
`applying(_:)` never returns `nil`. Any value without an order can conform the
same way:

```swift
let old: Folder? = inbox
let new: Folder? = archive
let difference = new.difference(from: old) { $0.id == $1.id }   // remove inbox, insert archive
old.applying(difference)                                         // archive
```

## Merging

A `MergeStrategy` decides how a value merges when both sides changed it, and
throws `MergeConflict` when it cannot.

```swift
struct LongerMerge: MergeStrategy {
    func merge(base: String, ours: String, theirs: String) throws(MergeConflict) -> String {
        ours.count >= theirs.count ? ours : theirs
    }
}
```

Without a base, only equal values merge, unless the strategy implements
`merge(ours:theirs:)`.

A `MergeConflict` carries `paths`, where the versions conflict, relative to
the merged value. A strategy for one value conflicts at `[]`, the whole value.
One that merges parts reports every part that conflicts, so an app can ask the
user about only those:

```swift
do {
    note = try ours.merging(with: theirs, from: base)
} catch {
    for path in error.paths {
        print(path, try JSONRepresentation(ours)[path], try JSONRepresentation(theirs)[path])
    }   // $.title "Ours" "Theirs"
}
```

A strategy decides only when both sides changed a value. Where only one side
changed it, keep that side.

| Strategy | Dot syntax | Works with | Merges | Needs a base |
| --- | --- | --- | --- | --- |
| `KeepMerge` | `.keep(.ours)`, `.keep(.theirs)` | anything | the named side | no |
| `ComparableMaximumMerge` | `.maximum()` | any `Comparable` | the larger | no |
| `NumericSumMerge` | `.sum()` | any `Numeric` | both changes added, as a counter | yes |
| `BoolTrueWinsMerge` | `.trueWins()` | `Bool` | `true` if either is | no |
| `SetAlgebraMembershipMerge` | `.byMembership()` | `Set`, any `OptionSet` | additions and removals from both | yes |
| `SetAlgebraUnionMerge` | `.union()` | `Set`, any `OptionSet` | as membership, or every element without a base | no |
| `DictionaryKeyedMerge` | `.byKey()` | any `Codable` `Dictionary` | key by key, each value by its own type | no |
| `RangeReplaceableCollectionElementMerge` | `.byElement()` | arrays, `String` | element by element, like lines | yes |
| `StringWordMerge` | `.byWord()` | `String` | word by word | yes |
| `IdentifiedElementMerge` | `.byID()` | arrays of `Identifiable & Codable` | element by `id`, each by its own merge | no |
| `PropertyMerge` | `.byProperty()` | any `Codable` | property by property, by the encoded shape | no |
| `DefaultMerge` | `.default(favoring:)` | any `Codable` | property by property, each property by its type's own rules | no |
| `RawValueMerge` | `.rawValue(_:)` | any `RawRepresentable` | its raw value, by another strategy | as that strategy |

The dot syntax works wherever a strategy is expected. Each strategy that can
conflict (`.sum()`, `.byMembership()`, `.byKey()`, `.byElement()`, `.byWord()`,
`.byID()`, `.byProperty()` and `.default()`) holds a settable `favoring` side, kept wherever it conflicts:

```swift
try ours.merging(with: theirs, from: base, using: .byWord(favoring: .ours))

var strategy = StringWordMerge<String>()
strategy.favoring = .theirs
```

`.byProperty(favoring:)` and `.default(favoring:)` keep the side only at each
conflicting value, and every other change from both sides. `.byProperty()` reads
only the encoded shape. `DefaultMerge` also lets each property's type
decide, and is what a `Codable` `Mergeable` type uses by default.

A type that merges with another version of itself conforms to `Mergeable`. A
`Codable` type has nothing to write: it merges with `DefaultMerge`,
field by field. Wherever both sides changed a property whose type is `Mergeable`, at any
depth, that type's own merge decides, so a `Views` property in a `Note` sums.
An array or set of `Identifiable` elements merges by `id`, as `.byID()` does,
and a dictionary merges by key, whatever its key type, each value by its own
merge. Any type can name a strategy instead, and a caller can choose one for a
single merge:

```swift
struct Note: Codable, Mergeable {
    var title = ""
    var tags: Set<String> = []
}

struct Views: RawRepresentable, Codable, Mergeable {
    var rawValue: Int
    func merging(with theirs: Views, from base: Views) throws(MergeConflict) -> Views {
        try merging(with: theirs, from: base, using: .rawValue(.sum()))
    }
}

let merged = try ours.merging(with: theirs, from: base)
let favoringTheirs = try ours.merging(with: theirs, from: base, using: .default(favoring: .theirs))
```

### Merging JSON

`merging(_:base:under:)` merges two `JSONRepresentation` values, guided by a
`JSONSchema`. A value only one side changed keeps that side. Where both
changed it, objects and dictionaries merge key by key, sets by membership and
arrays element by element. It returns the merged value and the path of every
conflict, where the merged value holds ours.

```swift
let (merged, conflicts) = ours.merging(theirs, base: base, under: try JSONSchema(for: Note.self))
for path in conflicts {
    print(path, ours[path], theirs[path])   // $.place.city "Bergen" "Tromsø"
}
```

`PropertyMerge` does the same for a `Codable` value. It throws on a
conflict, or keeps the named side at each one:

```swift
try PropertyMerge<Note>().merge(base: base, ours: ours, theirs: theirs)
try PropertyMerge<Note>(favoring: .theirs).merge(base: base, ours: ours, theirs: theirs)
```

`DefaultMerge<JSONRepresentation>` merges JSON that may not decode, such as a
newer version's. Made for a type, each `Codable` `Mergeable` value inside it
merges by its own rules wherever both sides changed it, decoding only that
value, so a `Views` counter sums even when the rest of the JSON is unreadable.
An array of `Identifiable` elements merges by `id`, wherever the type encodes
it. Given only a schema, or nothing, it infers the shape and matches elements
by an `"id"` property. With a favored side it never throws. Without one, a
conflict throws with the path of every conflict.

```swift
let merged = try DefaultMerge<JSONRepresentation>(favoring: .ours, for: Note.self).merge(base: base, ours: ours, theirs: theirs)
let strict = try DefaultMerge<JSONRepresentation>(using: schema).merge(base: base, ours: ours, theirs: theirs)  // throws on a conflict
```

## Checksums and timestamps

A `Checksum` is the first 16 bytes of a SHA-256 digest, stable across
launches, platforms and languages, so it can be stored or compared with one
computed elsewhere. A type conforms to `Digestible` the way it would to
`Hashable`:

```swift
struct Account: Digestible {
    var id: UUID
    var name: String

    func digest(into digester: inout Digester) {
        digester.combine(id)
        digester.combine(name)
    }
}

let checksum = account.checksum()                                  // typed: deterministic CBOR
let file = data.checksum(using: Digester(encoding: .bytes))        // the plain bytes, like shasum
```

The digester hashes as values arrive, so a large file is never held twice.

`Timestamp` is a moment stored as a time-ordered version 7 UUID, which keeps
its `Date` exactly. `Timestamp()` is now, `Timestamp(date)` stores a date, and
`date` reads it back. Timestamps made in one process keep their creation
order, even when the clock repeats a reading or steps backward. It encodes as
the UUID's text, and decoding rejects any UUID that is not a timestamp. Its
schema adds `"x-uuid-version": "7"` beside `"format": "uuid"`.

```swift
struct Edit: Codable {
    var timestamp = Timestamp()
}
```

## Requirements

- Swift 6.0 or later (Xcode 16+)
- macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2

## Testing

Tests use [Swift Testing](https://github.com/swiftlang/swift-testing).

```sh
swift test
```

Every schema is checked for 2020-12 keywords in the tests. To check them with
an independent validator as CI does, write the fixtures and run the script:

```sh
JSON_SCHEMA_FIXTURES=/tmp/schemas swift test
pip install jsonschema
python3 Scripts/validate-json-schemas.py /tmp/schemas
```
