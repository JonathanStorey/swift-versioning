import Foundation
import Testing
@testable import Versioning

// MARK: - Fixtures

/// An enum with associated values, whose synthesized `init(from:)` reads its keys at runtime.
private enum Shape: Codable, Hashable, JSONDefaultable {
    case circle(radius: Double)
    case square(side: Double)
    static var defaultValue: Shape { .circle(radius: 1) }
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

/// A counter inside an enum's associated value, which a recorder that fails partway may have found.
private struct Count: Codable, Hashable, Mergeable {
    var value: Int
    func merging(with theirs: Count, from base: Count) throws(MergeConflict) -> Count {
        Count(value: value + theirs.value - base.value)
    }
}

private enum Tally: Codable, Hashable, JSONDefaultable {
    case counted(Count)
    static var defaultValue: Tally { .counted(Count(value: 0)) }
}

private struct Drawing: Codable, Hashable {
    var title: String
    var shape: Shape
    var outline: Shape?
    var history: [Shape]
    var mood: Mood
    var name: Name
    var tally: Tally
}

// MARK: - Tests

@Suite struct JSONSchemaDefaultableTests {
    @Test func anEnumWithAssociatedValuesIsAnyValue() throws {
        #expect(try JSONSchema(for: Shape.self) == .any)
    }

    @Test func anEnumWithAssociatedValuesAndNoDefaultThrowsNamingTheFix() {
        do {
            _ = try JSONSchema(for: Unrecordable.self)
            Issue.record("Expected an error")
        } catch DecodingError.dataCorrupted(let context) {
            #expect(context.debugDescription.contains("reads its keys at runtime"))
            #expect(context.debugDescription.contains("JSONDefaultable"))
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    @Test func aRawValueEnumWithADefaultKeepsItsRawType() throws {
        #expect(try JSONSchema(for: Mood.self) == .string())
    }

    @Test func aValidatingTypeWithADefaultKeepsItsRawType() throws {
        #expect(try JSONSchema(for: Name.self) == .string())
    }

    @Test func propertiesAroundThemAreRecorded() throws {
        let schema = try JSONSchema(for: Drawing.self)
        #expect(schema == .object([
            (key: "title", value: .string()),
            (key: "shape", value: .any),
            (key: "outline", value: .optional(.any)),
            (key: "history", value: .array(.any)),
            (key: "mood", value: .string()),
            (key: "name", value: .string()),
            (key: "tally", value: .any),
        ], title: "Drawing"))
    }

    @Test func keyPathsAroundThemStillFindTheirPaths() throws {
        _ = try JSONSchema.placeholder(for: Drawing.self)
        #expect(JSONRepresentation.Path(keyPath: \Drawing.title) == ["title"])
        #expect(JSONRepresentation.Path(keyPath: \Drawing.name) == ["name"])
    }

    @Test func whatWasFoundInsideAnAnyValueIsForgotten() throws {
        let recorded = try JSONSchema.recording(Drawing.self)
        #expect(recorded.mergeables.isEmpty)
    }

    @Test func valuesOfAnAnyPropertyMergeWhole() throws {
        let base = try JSONRepresentation(Drawing(title: "A", shape: .circle(radius: 1), outline: nil, history: [], mood: .calm, name: Name(value: "N"), tally: .defaultValue))
        var ours = try base.decode(Drawing.self), theirs = ours
        ours.title = "B"
        theirs.shape = .square(side: 2)
        let merged: JSONRepresentation = try DefaultMerge<JSONRepresentation>(for: Drawing.self).merge(base: base, ours: JSONRepresentation(ours), theirs: JSONRepresentation(theirs))
        let drawing: Drawing = try merged.decode(Drawing.self)
        #expect(drawing.title == "B")
        #expect(drawing.shape == Shape.square(side: 2))
    }
}
