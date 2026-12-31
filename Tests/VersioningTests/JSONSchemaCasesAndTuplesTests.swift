import Foundation
import Testing
@testable import Versioning

// MARK: - Fixtures

/// An enum with associated values, listing its cases, which is still not recorded.
private enum Shape: Codable, Hashable, CaseIterable {
    case circle(radius: Double)
    case point(Int, Int)
    case none
    static var allCases: [Shape] { [.circle(radius: 0), .point(0, 0), .none] }
}

/// A raw-value enum that `Dictionary` cannot use as an object key, since it is not `CodingKeyRepresentable`.
private enum Role: String, Codable, CaseIterable {
    case owner, viewer
}

/// Read by position, with a different type at each.
private struct Labeled: Codable, Equatable {
    var value: Double
    var label: String

    init(value: Double, label: String) {
        (self.value, self.label) = (value, label)
    }

    init(from decoder: any Decoder) throws {
        var container = try decoder.unkeyedContainer()
        value = try container.decode(Double.self)
        label = try container.decode(String.self)
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.unkeyedContainer()
        try container.encode(value)
        try container.encode(label)
    }
}

private struct Canvas: Codable {
    var range: ClosedRange<Int>
    var marks: [Labeled]
    var owners: [UUID: String]
}

/// Whether `schema.contains` agrees with `JSONDecoder` on each JSON text.
private func agrees<T: Decodable>(_ type: T.Type, on texts: [String]) throws {
    let schema = try JSONSchema(for: type)
    for text in texts {
        let decodes = (try? JSONDecoder().decode(type, from: Data(text.utf8))) != nil
        let json = try JSONDecoder().decode(JSONRepresentation.self, from: Data(text.utf8))
        #expect(schema.contains(json) == decodes, "\(type) \(text)")
    }
}

// MARK: - Enums with associated values

@Suite struct JSONSchemaAssociatedValueTests {
    @Test func throwEvenWhenTheyListTheirCases() {
        #expect(throws: DecodingError.self) { try JSONSchema(for: Shape.self) }
        #expect(throws: DecodingError.self) { try JSONSchema(for: [Shape].self) }
    }
}

// MARK: - Tuples

@Suite struct JSONSchemaTupleTests {
    @Test func recordsEachPosition() throws {
        #expect(try JSONSchema(for: ClosedRange<Int>.self) == .tuple([.integer(), .integer()]))
        #expect(try JSONSchema(for: Range<Double>.self) == .tuple([.number(), .number()]))
        #expect(try JSONSchema(for: Labeled.self) == .tuple([.number(), .string()]))
        #expect(try JSONSchema(for: [Labeled].self) == .array(.tuple([.number(), .string()])))
        #expect(try JSONSchema(for: [Int].self) == .array(.integer()), "An array checks isAtEnd, so it keeps one element type.")
    }

    @Test func containsAgreesWithJSONDecoder() throws {
        try agrees(Labeled.self, on: [#"[1.5,"a"]"#, #"[1.5,"a",true]"#, #"[1.5]"#, #"["a",1.5]"#, #"[]"#, #"{"value":1}"#])
        try agrees(ClosedRange<Int>.self, on: [#"[1,2]"#, #"[1]"#, #"[1,"2"]"#, #"[1,2.5]"#])
    }

    @Test func aShorterTupleReadsALongerOne() {
        let pair: JSONSchema = .tuple([.integer(), .string()]), triple: JSONSchema = .tuple([.integer(), .string(), .boolean])
        #expect(pair.isSuperset(of: triple))
        #expect(!triple.isSuperset(of: pair))
        #expect(JSONSchema.array(.number()).isSuperset(of: .tuple([.integer(), .number()])))
        #expect(!JSONSchema.array(.integer()).isSuperset(of: pair))
        #expect(!pair.isSuperset(of: .array(.integer())), "An array may be too short.")
    }

    @Test func writesPrefixItems() throws {
        #expect(JSONSchema.tuple([.integer(), .string()]).description == #"{"type":"array","prefixItems":[{"type":"integer"},{"type":"string"}],"minItems":2}"#)
        let schema = try JSONSchema(for: Canvas.self)
        #expect(JSONSchema(document: schema.json) == schema)
    }

    @Test func aTupleMergesAsOneValue() throws {
        // A range's bounds belong together: one side's lower bound with the other's upper bound is a range neither
        // wrote, here one that does not even decode.
        let schema = try JSONSchema(for: ClosedRange<Int>.self)
        var conflicts: [JSONRepresentation.Path] = []
        let merged = ([5, 10] as JSONRepresentation).merging([0, 3], base: [0, 10], under: schema, conflicts: &conflicts)
        #expect(conflicts == [[]])
        #expect(merged == [5, 10], "A conflict keeps ours.")
        // Only one side changed it, so that side wins whole.
        conflicts = []
        #expect(([0, 10] as JSONRepresentation).merging([0, 3], base: [0, 10], under: schema, conflicts: &conflicts) == [0, 3])
        #expect(conflicts.isEmpty)
    }

    @Test func positionsCompareInPlace() {
        let schema: JSONSchema = .tuple([.number(), .string()])
        #expect(([1, "a", true] as JSONRepresentation).isEquivalent(to: [1.0, "a"], under: schema), "Only the positions the type reads count.")
    }
}

// MARK: - Key-value pairs

@Suite struct JSONSchemaKeyValuePairsTests {
    private let ids: [String] = ["E621E1F8-C36C-495A-93FC-0C247A3E6E5F", "0F5B6A52-8C1D-4E36-9C3B-5B1C2D7E8F90", "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE"]

    @Test func recordsKeysThatAreNotCodingKeys() throws {
        #expect(try JSONSchema(for: [UUID: Int].self) == .keyValuePairs(.integer(), keys: .string(format: .uuid)))
        #expect(try JSONSchema(for: [Role: Bool].self) == .keyValuePairs(.boolean, keys: .string(cases: ["owner", "viewer"])))
        #expect(try JSONSchema(for: [ClosedRange<Int>: String].self) == .keyValuePairs(.string(), keys: .tuple([.integer(), .integer()])))
        #expect(try JSONSchema(for: [String: Int].self) == .dictionary(.integer()), "A String key is still an object key.")
    }

    @Test func containsAgreesWithJSONDecoder() throws {
        try agrees([UUID: Int].self, on: [
            #"[]"#, "[\"\(ids[0])\",1]", "[\"\(ids[0])\",1,\"\(ids[1])\",2]", "[\"\(ids[0])\",1,\"\(ids[0])\",2]",
            "[\"\(ids[0])\"]", "[\"\(ids[0])\",\"x\"]", #"["nope",1]"#, #"{"a":1}"#, #"[1,1]"#,
        ])
        try agrees([Role: Bool].self, on: [#"["owner",true,"viewer",false]"#, #"["admin",true]"#, #"["owner"]"#])
    }

    @Test func roundTripsThroughJSON() throws {
        for schema in [try JSONSchema(for: [UUID: Int].self), try JSONSchema(for: Canvas.self), .optional(.keyValuePairs(.null, keys: .string()))] {
            #expect(JSONSchema(document: schema.json) == schema)
            #expect(try JSONDecoder().decode(JSONSchema.self, from: JSONEncoder().encode(schema)) == schema)
        }
        #expect(JSONSchema.keyValuePairs(.integer(), keys: .string()).description == #"{"type":"array","prefixItems":[{"type":"string"},{"type":"integer"}],"items":{"anyOf":[{"type":"string"},{"type":"integer"}]}}"#)
    }

    @Test func aKeyChangesItsSchemaAndId() throws {
        let uuidKeys = try JSONSchema(for: [UUID: Int].self), stringKeys = try JSONSchema(for: [String: Int].self)
        #expect(uuidKeys != stringKeys)
        #expect(uuidKeys.checksum() != stringKeys.checksum())
        #expect(!uuidKeys.isSuperset(of: stringKeys) && !stringKeys.isSuperset(of: uuidKeys))
        #expect(JSONSchema.keyValuePairs(.number(), keys: .string()).isSuperset(of: .keyValuePairs(.integer(), keys: .string(format: .uuid))))
        #expect(!JSONSchema.keyValuePairs(.integer(), keys: .string()).isSuperset(of: .keyValuePairs(.number(), keys: .string())))
    }

    @Test func entriesEquateInAnyOrder() throws {
        let schema = try JSONSchema(for: [UUID: Int].self)
        let lhs: JSONRepresentation = [.string(ids[0]), 1, .string(ids[1]), 2]
        #expect(lhs.isEquivalent(to: [.string(ids[1]), 2, .string(ids[0]), 1], under: schema))
        #expect(!lhs.isEquivalent(to: [.string(ids[1]), 2, .string(ids[0]), 3], under: schema))
        // A repeated key is read as its last value, as `Dictionary` reads it.
        #expect(lhs.isEquivalent(to: [.string(ids[0]), 9, .string(ids[1]), 2, .string(ids[0]), 1], under: schema))
    }

    @Test func mergesEntryByEntry() throws {
        let schema = try JSONSchema(for: [UUID: Int].self)
        let base: JSONRepresentation = [.string(ids[0]), 1, .string(ids[1]), 2]
        // Ours changes the first value and theirs the second, in another order, and adds an entry.
        let ours: JSONRepresentation = [.string(ids[0]), 10, .string(ids[1]), 2]
        let theirs: JSONRepresentation = [.string(ids[1]), 20, .string(ids[0]), 1, .string(ids[2]), 3]
        var conflicts: [JSONRepresentation.Path] = []
        let merged = ours.merging(theirs, base: base, under: schema, conflicts: &conflicts)
        #expect(conflicts.isEmpty)
        #expect(merged == [.string(ids[0]), 10, .string(ids[1]), 20, .string(ids[2]), 3])
        let decoded: [UUID: Int] = try merged.decode([UUID: Int].self)
        #expect(decoded == [UUID(uuidString: ids[0])!: 10, UUID(uuidString: ids[1])!: 20, UUID(uuidString: ids[2])!: 3])

        // Both change the same value: the conflict is at that value's index, and ours is kept.
        let other: JSONRepresentation = [.string(ids[0]), 99, .string(ids[1]), 2]
        let conflicted = ours.merging(other, base: base, under: schema, conflicts: &conflicts)
        #expect(conflicts == [[.index(1)]])
        #expect(conflicted == ours)
    }

    @Test func aRemovedEntryStaysRemoved() throws {
        let schema = try JSONSchema(for: [UUID: Int].self)
        let base: JSONRepresentation = [.string(ids[0]), 1, .string(ids[1]), 2]
        var conflicts: [JSONRepresentation.Path] = []
        let merged = ([.string(ids[1]), 2] as JSONRepresentation).merging([.string(ids[0]), 1, .string(ids[1]), 5], base: base, under: schema, conflicts: &conflicts)
        #expect(conflicts.isEmpty)
        #expect(merged == [.string(ids[1]), 5])
    }
}

private extension JSONRepresentation {
    func merging(_ theirs: JSONRepresentation, base: JSONRepresentation?, under schema: JSONSchema, conflicts: inout [Path]) -> JSONRepresentation {
        let result = JSONMerge(schema: schema).merged(self, theirs, base: base, favoring: nil)
        conflicts = result.conflicts
        return result.merged
    }

    func isEquivalent(to other: JSONRepresentation, under schema: JSONSchema) -> Bool {
        canonical(under: schema, ignoringUndeclared: true) == other.canonical(under: schema, ignoringUndeclared: true)
    }
}
