import Foundation
import Testing
@testable import Versioning

// MARK: - Fixtures

private enum Shape: Codable, Hashable, CaseIterable {
    case circle(radius: Double)
    case point(Int, Int)
    case none
    static var allCases: [Shape] { [.circle(radius: 0), .point(0, 0), .none] }
}

/// A later version that adds a case.
private enum GrownShape: Codable, Hashable, CaseIterable {
    case circle(radius: Double)
    case point(Int, Int)
    case none
    case square(side: Double)
    static var allCases: [GrownShape] { [.circle(radius: 0), .point(0, 0), .none, .square(side: 0)] }
}

/// An enum without payloads, which `JSONEncoder` still writes as `{"up": {}}`.
private enum Direction: Codable, CaseIterable {
    case up, down
}

/// Cases renamed with `CodingKeys`.
private enum Renamed: Codable, CaseIterable {
    case first(value: Int)
    case second
    static var allCases: [Renamed] { [.first(value: 0), .second] }

    private enum CodingKeys: String, CodingKey {
        case first = "one"
        case second = "two"
    }
}

/// A case holding the enum itself.
private indirect enum Expression: Codable, CaseIterable {
    case number(Int)
    case sum(Expression, Expression)
    static var allCases: [Expression] { [.number(0), .sum(.number(0), .number(0))] }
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
    var shapes: [Shape]
    var range: ClosedRange<Int>
    var marks: [Labeled]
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

// MARK: - Cases

@Suite struct JSONSchemaCasesTests {
    private let shape: JSONSchema = .cases([
        (key: "circle", value: .object([(key: "radius", value: .number())])),
        (key: "point", value: .object([(key: "_0", value: .integer()), (key: "_1", value: .integer())])),
        (key: "none", value: .object([])),
    ], title: "Shape")

    @Test func recordsEachCaseAndItsPayload() throws {
        #expect(try JSONSchema(for: Shape.self) == shape)
        #expect(try JSONSchema(for: Direction.self) == .cases([(key: "up", value: .object([])), (key: "down", value: .object([]))]))
        #expect(try JSONSchema(for: Renamed.self) == .cases([(key: "one", value: .object([(key: "value", value: .integer())])), (key: "two", value: .object([]))]))
    }

    @Test func aCaseHoldingTheEnumRecordsAReference() throws {
        let expression = try JSONSchema(for: Expression.self)
        #expect(expression == .cases([
            (key: "number", value: .object([(key: "_0", value: .integer())])),
            (key: "sum", value: .object([(key: "_0", value: .reference("Expression")), (key: "_1", value: .reference("Expression"))])),
        ]))
        #expect(expression.contains(["sum": ["_0": ["number": ["_0": 1]], "_1": ["number": ["_0": 2]]]]))
        #expect(!expression.contains(["sum": ["_0": ["number": ["_0": 1]], "_1": ["number": ["_0": "2"]]]]))
        #expect(expression.json["$anchor"] == "Expression")
    }

    @Test func containsAgreesWithJSONDecoder() throws {
        try agrees(Shape.self, on: [
            #"{"circle":{"radius":2}}"#, #"{"point":{"_0":1,"_1":2}}"#, #"{"none":{}}"#,
            #"{"circle":{"radius":"x"}}"#, #"{"point":{"_0":1}}"#, #"{}"#, #"{"triangle":{}}"#, #""circle""#,
            #"{"circle":{"radius":1},"none":{}}"#, #"{"circle":{"radius":1},"extra":1}"#, #"{"none":null}"#,
        ])
        try agrees(Renamed.self, on: [#"{"one":{"value":1}}"#, #"{"first":{"value":1}}"#, #"{"two":{}}"#])
    }

    @Test func addingACaseKeepsOldDataReadable() throws {
        let old = try JSONSchema(for: Shape.self), new = try JSONSchema(for: GrownShape.self)
        #expect(new.isSuperset(of: old))
        #expect(!old.isSuperset(of: new), "An old reader cannot read a square.")
        #expect(!old.isCompatible(with: new))
        #expect(!JSONSchema.cases([(key: "circle", value: .object([(key: "radius", value: .integer())]))]).isSuperset(of: old))
        #expect(!old.isSuperset(of: .object([(key: "circle", value: .object([(key: "radius", value: .number())]))])))
    }

    @Test func writesOneAlternativePerCase() {
        let schema: JSONSchema = .cases([(key: "b", value: .object([])), (key: "a", value: .object([(key: "x", value: .integer())]))], title: "E")
        #expect(schema.description == #"{"title":"E","oneOf":[{"type":"object","properties":{"a":{"type":"object","properties":{"x":{"type":"integer"}},"required":["x"]},"b":false},"required":["a"]},{"type":"object","properties":{"a":false,"b":{"type":"object","properties":{}}},"required":["b"]}]}"#)
    }

    @Test func roundTripsThroughJSON() throws {
        for schema in [shape, try JSONSchema(for: Expression.self), .optional(shape)] {
            #expect(JSONSchema(document: schema.json) == schema)
            #expect(try JSONDecoder().decode(JSONSchema.self, from: JSONEncoder().encode(schema)) == schema)
        }
    }

    @Test func differentCasesConflictAndTheSameCaseMergesItsPayload() throws {
        let schema = try JSONSchema(for: Shape.self)
        var conflicts: [JSONRepresentation.Path] = []
        let point: JSONRepresentation = ["point": ["_0": 1, "_1": 2]]
        let merged = (["point": ["_0": 5, "_1": 2]] as JSONRepresentation)
            .merging(["point": ["_0": 1, "_1": 7]], base: point, under: schema, at: [], conflicts: &conflicts)
        #expect(conflicts.isEmpty)
        #expect(merged.isEquivalent(to: ["point": ["_0": 5, "_1": 7]]))

        _ = (["circle": ["radius": 1]] as JSONRepresentation).merging(["none": [:]], base: point, under: schema, at: [], conflicts: &conflicts)
        #expect(conflicts == [[]])
    }

    @Test func aChangedCaseIsARemovalAndAnInsertion() throws {
        let schema = try JSONSchema(for: Shape.self)
        #expect(!(["none": [:]] as JSONRepresentation).isEquivalent(to: ["circle": ["radius": 1]], under: schema))
        #expect((["none": [:], "extra": 1] as JSONRepresentation).isEquivalent(to: ["none": [:]], under: schema))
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

    @Test func positionsMergeAndCompareInPlace() throws {
        let schema: JSONSchema = .tuple([.number(), .string()])
        var conflicts: [JSONRepresentation.Path] = []
        let merged = ([2, "a"] as JSONRepresentation).merging([1, "b"], base: [1, "a"], under: schema, at: [], conflicts: &conflicts)
        #expect(conflicts.isEmpty)
        #expect(merged.isEquivalent(to: [2, "b"]))
        #expect(([1, "a", true] as JSONRepresentation).isEquivalent(to: [1.0, "a"], under: schema), "Only the positions the type reads count.")
    }
}
