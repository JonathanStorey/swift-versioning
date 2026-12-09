import Foundation
import Testing
@testable import Versioning

// MARK: - Fixtures

/// An enum with associated values that lists its cases, so its default is never needed.
private enum Shape: Codable, Hashable, CaseIterable, JSONDefaultable {
    case circle(radius: Double)
    case square(side: Double)
    static var allCases: [Shape] { [.circle(radius: 0), .square(side: 0)] }
    static var defaultValue: Shape { .circle(radius: 1) }
}

/// An enum with associated values whose default cannot stand in for its cases.
private enum Unlisted: Codable, Hashable, JSONDefaultable {
    case circle(radius: Double)
    static var defaultValue: Unlisted { .circle(radius: 1) }
}

private enum Unrecordable: Codable {
    case circle(radius: Double)
}

/// A raw-value enum whose placeholder, `""`, is not a case, and which does not list its cases.
private enum Mood: String, Codable, JSONDefaultable {
    case calm, cheerful
    static var defaultValue: Mood { .calm }
}

/// A type that rejects the placeholder `""`.
private struct Name: Codable, Hashable, JSONDefaultable {
    var value: String
    static var defaultValue: Name { Name(value: "Unnamed") }

    init(value: String) { self.value = value }

    init(from decoder: any Decoder) throws {
        value = try decoder.singleValueContainer().decode(String.self)
        guard !value.isEmpty else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "A name is never empty."))
        }
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(value)
    }
}

/// A struct that reads its keys at runtime, which only its default can stand in for.
private struct Tags: Codable, Hashable, JSONDefaultable {
    var values: [String: String]
    static var defaultValue: Tags { Tags(values: [:]) }

    init(values: [String: String]) { self.values = values }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: JSONRepresentation.Path.Segment.self)
        var values: [String: String] = [:]
        for key in container.allKeys { values[key.stringValue] = try container.decode(String.self, forKey: key) }
        self.values = values
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: JSONRepresentation.Path.Segment.self)
        for (key, value) in values { try container.encode(value, forKey: .key(key)) }
    }
}

/// A counter inside an enum's associated value.
private struct Count: Codable, Hashable, Mergeable {
    var value: Int
    func merging(with theirs: Count, from base: Count) throws(MergeConflict) -> Count {
        Count(value: value + theirs.value - base.value)
    }
}

private enum Tally: Codable, Hashable, CaseIterable {
    case counted(Count)
    static var allCases: [Tally] { [.counted(Count(value: 0))] }
}

private struct Drawing: Codable, Hashable {
    var title: String
    var shape: Shape
    var outline: Shape?
    var history: [Shape]
    var name: Name
    var tally: Tally
}

// MARK: - Tests

@Suite struct JSONSchemaDefaultableTests {
    private let shape: JSONSchema = .cases([
        (key: "circle", value: .object([(key: "radius", value: .number())])),
        (key: "square", value: .object([(key: "side", value: .number())])),
    ], title: "Shape")

    @Test func aListedEnumWithAssociatedValuesRecordsItsCases() throws {
        #expect(try JSONSchema(for: Shape.self) == shape)
        #expect(try JSONSchema(for: Shape.self).title == "Shape")
    }

    @Test func anUnlistedEnumThrowsNamingTheFixEvenWithADefault() {
        for type in [Unlisted.self, Unrecordable.self] as [any Decodable.Type] {
            do {
                _ = try JSONSchema(for: type)
                Issue.record("Expected an error for \(type)")
            } catch DecodingError.dataCorrupted(let context) {
                #expect(context.debugDescription.contains("CaseIterable"), "\(type)")
            } catch {
                Issue.record("Unexpected error: \(error)")
            }
        }
    }

    @Test func anUnlistedRawValueEnumThrowsEvenWithADefault() {
        #expect(throws: DecodingError.self) { try JSONSchema(for: Mood.self) }
    }

    @Test func aValidatingTypeWithADefaultKeepsItsRawType() throws {
        #expect(try JSONSchema(for: Name.self) == .string())
    }

    @Test func aStructReadingItsKeysAtRuntimeWithADefaultIsAnyValue() throws {
        #expect(try JSONSchema(for: Tags.self) == .any)
    }

    @Test func propertiesAroundThemAreRecorded() throws {
        let schema = try JSONSchema(for: Drawing.self)
        #expect(schema == .object([
            (key: "title", value: .string()),
            (key: "shape", value: shape),
            (key: "outline", value: .optional(shape)),
            (key: "history", value: .array(shape)),
            (key: "name", value: .string()),
            (key: "tally", value: .cases([(key: "counted", value: .object([(key: "_0", value: .object([(key: "value", value: .integer())]))]))])),
        ], title: "Drawing"))
    }

    @Test func keyPathsAroundThemStillFindTheirPaths() throws {
        _ = try JSONSchema.placeholder(for: Drawing.self)
        #expect(JSONRepresentation.Path(keyPath: \Drawing.title) == ["title"])
        #expect(JSONRepresentation.Path(keyPath: \Drawing.name) == ["name"])
    }

    @Test func aMergeableInsideACaseIsFound() throws {
        let recorded = try JSONSchema.recording(Drawing.self)
        #expect(recorded.mergeables.keys.contains(["tally", "counted", "_0"]))
    }

    @Test func casesMergeTheirPayloadsAndConflictWhenTheCaseChanges() throws {
        let base = try JSONRepresentation(Drawing(title: "A", shape: .circle(radius: 1), outline: nil, history: [], name: Name(value: "N"), tally: .counted(Count(value: 0))))
        var ours = try base.decode(Drawing.self), theirs = ours
        ours.title = "B"
        theirs.shape = .square(side: 2)
        let merged: JSONRepresentation = try DefaultMerge<JSONRepresentation>(for: Drawing.self).merge(base: base, ours: JSONRepresentation(ours), theirs: JSONRepresentation(theirs))
        let drawing: Drawing = try merged.decode(Drawing.self)
        #expect(drawing.title == "B")
        #expect(drawing.shape == Shape.square(side: 2))
    }
}
