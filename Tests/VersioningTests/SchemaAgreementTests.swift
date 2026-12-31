#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Foundation
import Testing
@testable import Versioning

// MARK: - Fixtures

private enum Level: Int, Codable, CaseIterable { case low = 1, high = 2 }
private enum Shade: String, Codable, CaseIterable { case light, dark }

private struct Room: Codable {
    var name: String
    var level: Level
    var note: String?
}

private struct Building: Codable {
    var title: String
    var floors: Int
    var height: Double
    var open: Bool
    var shade: Shade?
    var rooms: [Room]
    var lobby: Room?
    var grid: [[Int?]]

    enum CodingKeys: String, CodingKey {
        case title = "display_title"
        case floors, height, open, shade, rooms, lobby, grid
    }
}

// MARK: - Tests

/// `JSONSchema(for:)` and `JSONRepresentation(_:)` are built by separate
/// machinery. These tests check that the schema of a type describes every
/// value of that type, so the two cannot drift apart.
@Suite struct SchemaAgreementTests {
    @Test func schemaDescribesEncodedValues() throws {
        let schema = try JSONSchema(for: Building.self)
        let full = Building(
            title: "Main", floors: 3, height: 12.5, open: true, shade: .dark,
            rooms: [Room(name: "A", level: .low, note: "corner"), Room(name: "B", level: .high, note: nil)],
            lobby: Room(name: "L", level: .high, note: nil),
            grid: [[1, nil], []]
        )
        let empty = Building(
            title: "", floors: 0, height: 0, open: false, shade: nil,
            rooms: [], lobby: nil, grid: []
        )
        for building in [full, empty] {
            #expect(schema.describes(try JSONRepresentation(building)))
        }
    }

    @Test func schemaRejectsAValueOfAnotherShape() throws {
        let schema = try JSONSchema(for: Room.self)
        #expect(schema.describes(["name": "A", "level": 1]))
        #expect(!schema.describes(["name": "A", "level": 3]))
        #expect(!schema.describes(["name": "A"]))
        #expect(!schema.describes(["name": "A", "level": 1, "extra": true]))
        #expect(!schema.describes(["name": 1, "level": 1]))
    }
}

// MARK: - Against JSONDecoder

private enum Ratio: Int, Codable, CaseIterable, Hashable { case one = 1, nine = 9 }
private enum Key: String, Codable, CaseIterable, CodingKeyRepresentable { case one, two }
private enum NumberKey: Int, Codable, CaseIterable, CodingKeyRepresentable { case one = 1, two }

private struct Tree: Codable, Hashable {
    var name: String
    var children: [Tree]
    var byName: [String: Tree]?
}

private struct Scalars: Codable {
    var isOn = true
    var int = -1
    var int8: Int8 = -3
    var uint8: UInt8 = 200
    var uint: UInt = 4
    var uint64: UInt64 = .max
    var int64: Int64 = .min
    var double = 0.1
    var float: Float = 1.5
    var text = "x"
    var decimal = Decimal(string: "12.50")!
    var date = Date(timeIntervalSinceReferenceDate: 100.25)
    var url = URL(string: "https://example.com/a?b")!
    var data = Data([1, 2, 3])
    var uuid = UUID(uuidString: "E621E1F8-C36C-495A-93FC-0C247A3E6E5F")!
}

private struct Optionals: Codable {
    var isOn: Bool? = true
    var int: Int? = 2
    var date: Date? = .distantPast
    var url: URL? = URL(string: "x")
    var list: [Int?]? = [1, nil]
    var shade: Shade? = .dark
    var tree: Tree? = Tree(name: "a", children: [])
}

private struct Collections: Codable {
    var array = [1, 2]
    var set: Set<Int> = [1, 2]
    var texts: Set<String> = ["a", "b"]
    var ratios: Set<Ratio> = [.one]
    var byText = ["x": 1.5]
    var byInt = [1: "a"]
    var byKey: [Key: Int] = [.one: 1]
    var byNumberKey: [NumberKey: Int] = [.two: 2]
    var byUUID = [UUID(uuidString: "E621E1F8-C36C-495A-93FC-0C247A3E6E5F")!: 3]
    var byShade: [Shade: Int?] = [.dark: nil]
    var point = CGPoint(x: 1, y: 2)
    var nested = [["a": [1]]]
}

/// `contains(_:)` must say what `JSONDecoder` does, for values near those a type writes: one value replaced, added,
/// repeated or removed, among them the numbers and texts at the edge of every type. Numbers too
/// small for a `Double` are left out, as `JSONDecoder` reads them as 0 for an integer, which a schema does not.
@Suite struct SchemaContainsAgreementTests {
    private static let values: [JSONRepresentation] = [
        .null, true, false, 0, 1, -1, 9, 200, 300, .number("1.0"), .number("1.5"), .number("1e2"), .number("-0"),
        .number("9223372036854775807"), .number("9223372036854775808"), .number("-9223372036854775809"), .number("18446744073709551615"),
        .number("18446744073709551616"), .number("1e40"), .number("1e-60"), .number("1e200"), .number("1e999"),
        "", "a", "light", "dark", "one", "1", "+1", "2", "https://a.b/ c", "é", "AQID", "AQI",
        "E621E1F8-C36C-495A-93FC-0C247A3E6E5F", "e621e1f8-c36c-495a-93fc-0c247a3e6e5f", [], [:], [1, 2], [1, 2, 3], ["dark", 1],
        ["x": 1], ["1": "a"], ["+1": "a"], ["01": "a"], ["1": 1], ["2": 1], ["one": 1],
    ]

    @Test func recursiveTypes() throws {
        try agrees(Tree(name: "a", children: [Tree(name: "b", children: [Tree(name: "c", children: [])])], byName: ["k": Tree(name: "d", children: [])]))
    }

    @Test func scalars() throws { try agrees(Scalars()) }
    @Test func optionals() throws { try agrees(Optionals()) }
    @Test func collections() throws { try agrees(Collections()) }

    private func agrees<T: Codable>(_ value: T) throws {
        var generator = SplitMix64(seed: 3)
        let schema = try JSONSchema(for: T.self), json = try JSONRepresentation(value)
        #expect(schema.contains(json))
        for _ in 0..<3000 {
            let edited = json.poked(with: Self.values, using: &generator)
            // `Set` reads a repeated element once, and a schema refuses it, as `uniqueItems` does.
            guard !edited.repeatsAnElement else { continue }
            let decodes = (try? edited.decode(T.self)) != nil
            #expect(schema.contains(edited) == decodes, "\(T.self) \(decodes ? "decodes" : "does not decode") \(edited)")
        }
    }
}

private extension JSONRepresentation {
    /// This value with one value somewhere inside it replaced, repeated, added or removed.
    func poked(with values: [JSONRepresentation], using generator: inout SplitMix64) -> JSONRepresentation {
        let action = Int.random(in: 0..<6, using: &generator)
        switch self {
        case .array(var elements) where !elements.isEmpty && action > 0:
            let index = elements.indices.randomElement(using: &generator)!
            switch action {
            case 1: elements.remove(at: index)
            case 2: elements.append(elements[index])
            default: elements[index] = elements[index].poked(with: values, using: &generator)
            }
            return .array(elements)
        case .object(var pairs) where !pairs.isEmpty && action > 0:
            let index = pairs.indices.randomElement(using: &generator)!
            switch action {
            case 1: pairs.remove(at: index)
            case 2: pairs.append((key: "undeclared", value: 1))
            default: pairs[index].value = pairs[index].value.poked(with: values, using: &generator)
            }
            return .object(pairs)
        default:
            return values.randomElement(using: &generator)!
        }
    }

    /// Whether an array under a key that holds a set repeats an element.
    var repeatsAnElement: Bool {
        guard case .object(let pairs) = self else { return false }
        return pairs.contains { key, value in
            guard ["set", "texts", "ratios"].contains(key), case .array(let elements) = value else { return false }
            return Set(elements.map { $0.canonical() }).count < elements.count
        }
    }
}

private extension JSONSchema {
    /// Whether `json` has exactly this shape: every required property is
    /// present, there are no extra properties, and enum values are cases.
    func describes(_ json: JSONRepresentation) -> Bool {
        switch (self, json) {
        case (.optional, .null), (.null, .null), (.boolean, .bool):
            true
        case (.optional(let inner), _):
            inner.describes(json)
        case (.integer(let cases, let minimum, let maximum, _), .number):
            if let value = json.int64Value {
                (cases?.contains(value) ?? true) && JSONSchema.integer(value, isAtLeast: minimum, atMost: maximum)
            } else {
                cases == nil && maximum == nil && json.uint64Value != nil
            }
        case (.number, .number):
            true
        case (.string(let cases, let format, _), .string(let value)):
            (cases?.contains(value) ?? true) && (format?.accepts(value) ?? true)
        case (.array(let element), .array(let values)), (.set(let element), .array(let values)):
            values.allSatisfy(element.describes)
        case (.dictionary(let element, let keys), .object(let pairs)):
            pairs.allSatisfy { pair in
                // An integer key is the text of a number.
                let key: JSONRepresentation = if case .integer = keys { .number(pair.key) } else { .string(pair.key) }
                return keys.describes(key) && element.describes(pair.value)
            }
        case (.object(let properties, _), .object(let pairs)):
            pairs.allSatisfy { pair in properties.contains { $0.key == pair.key } }
                && properties.allSatisfy { property in
                    guard let value = json[property.key] else { return property.value.isOptional }
                    return property.value.describes(value)
                }
        default:
            false
        }
    }
}
