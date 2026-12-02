import Foundation
import Testing
@testable import Versioning

// Wrappers that add their annotation to the schema and leave the JSON as it is.

@propertyWrapper private struct Deprecated<Value: Codable>: Codable, JSONAnnotatable {
    static var annotations: Set<JSONAnnotation> { [.deprecated] }
    var wrappedValue: Value

    init(wrappedValue: Value) { self.wrappedValue = wrappedValue }
    init(from decoder: any Decoder) throws { wrappedValue = try decoder.singleValueContainer().decode(Value.self) }
    func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(wrappedValue)
    }
}

@propertyWrapper private struct Documented<Value: Codable>: Codable, JSONAnnotatable {
    static var annotations: Set<JSONAnnotation> { [.description("A name."), .keyword("indexed")] }
    var wrappedValue: Value

    init(wrappedValue: Value) { self.wrappedValue = wrappedValue }
    init(from decoder: any Decoder) throws { wrappedValue = try decoder.singleValueContainer().decode(Value.self) }
    func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(wrappedValue)
    }
}

@propertyWrapper private struct Redocumented<Value: Codable>: Codable, JSONAnnotatable {
    static var annotations: Set<JSONAnnotation> { [.description("Another name.")] }
    var wrappedValue: Value

    init(wrappedValue: Value) { self.wrappedValue = wrappedValue }
    init(from decoder: any Decoder) throws { wrappedValue = try decoder.singleValueContainer().decode(Value.self) }
    func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(wrappedValue)
    }
}

private struct Profile: Codable {
    @Deprecated var nickname: String
    @Documented @Deprecated var name: String
    @Deprecated var note: String?
    var age: Int
}

@propertyWrapper private struct Twice<Value: Codable>: Codable, JSONAnnotatable {
    static var annotations: Set<JSONAnnotation> { [.description("One."), .description("Two.")] }
    var wrappedValue: Value

    init(wrappedValue: Value) { self.wrappedValue = wrappedValue }
    init(from decoder: any Decoder) throws { wrappedValue = try decoder.singleValueContainer().decode(Value.self) }
    func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(wrappedValue)
    }
}

private struct SelfClash: Codable {
    @Twice var name: String
}

private struct Clash: Codable {
    @Documented @Redocumented var name: String
}

@Suite struct JSONAnnotationTests {
    func properties() throws -> [String: JSONSchema] {
        guard case .object(let properties, _) = try JSONSchema(for: Profile.self) else { throw CancellationError() }
        return Dictionary(uniqueKeysWithValues: properties.map { ($0.key, $0.value) })
    }

    @Test func wrappersRecordTheirAnnotations() throws {
        let properties = try properties()
        #expect(properties["nickname"]?.annotations == [.deprecated])
        #expect(properties["name"]?.annotations == [.deprecated, .description("A name."), .keyword("indexed")], "Stacked wrappers add up.")
        #expect(properties["note"]?.annotations == [.deprecated])
        #expect(properties["note"]?.isOptional == true, "An annotation sits outside the optional.")
        #expect(properties["age"]?.annotations == [])
    }

    @Test func annotationsAreWrittenAsKeywordsAndReadBack() throws {
        let schema = try JSONSchema(for: Profile.self)
        let text = schema.description
        #expect(text.contains(#""nickname":{"type":"string","deprecated":true}"#))
        #expect(text.contains(#""name":{"type":"string","deprecated":true,"description":"A name.","x-indexed":true}"#))
        #expect(text.contains(#""note":{"type":"string","deprecated":true}"#))
        #expect(text.contains(#""required":["age","name","nickname"]"#), "An optional annotated property is not required.")

        let read = try #require(JSONSchema(document: schema.json))
        #expect(read.description == text)
        guard case .object(let properties, _) = read else { Issue.record("Not an object"); return }
        #expect(properties.first { $0.key == "name" }?.value.annotations == [.deprecated, .description("A name."), .keyword("indexed")])
    }

    @Test func eachKeywordIsSpelledAsTheStandardDoes() {
        let schema = JSONSchema.annotated(.boolean, [.comment("c"), .readOnly, .writeOnly, .keyword("k", value: "v")])
        #expect(schema.description == #"{"type":"boolean","$comment":"c","readOnly":true,"writeOnly":true,"x-k":"v"}"#)
        let optional = JSONSchema.annotated(.optional(.boolean), [.deprecated])
        #expect(optional.description == #"{"anyOf":[{"type":"boolean"},{"type":"null"}],"deprecated":true}"#)
        #expect(JSONSchema(json: optional.body).map(\.annotations) == [.deprecated])
    }

    @Test func annotationsNeverChangeIdentity() throws {
        let annotated = try JSONSchema(for: Profile.self)
        let plain = annotated.unannotated
        #expect(annotated == plain)
        #expect(annotated.hashValue == plain.hashValue)
        #expect(annotated.id == plain.id)
        #expect(annotated.isCompatible(with: plain))
        #expect(annotated.contains(["nickname": "a", "name": "b", "age": 1]))
        #expect(!annotated.contains(["nickname": "a", "name": 2, "age": 1]))
    }

    @Test func twoValuesForOneKeywordThrow() {
        #expect(throws: DecodingError.self) { try JSONSchema(for: Clash.self) }
        #expect(throws: DecodingError.self, "One wrapper can conflict with itself.") { try JSONSchema(for: SelfClash.self) }
    }
}
