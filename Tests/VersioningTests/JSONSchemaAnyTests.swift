import Foundation
import Testing
@testable import Versioning

/// A marker that reads nothing and only carries an annotation.
private struct Flag: Codable, JSONAnnotatable {
    static var annotations: Set<JSONAnnotation> { [.keyword("flag", values: ["Folder"])] }
    init() {}
    init(from decoder: any Decoder) throws {}
    func encode(to encoder: any Encoder) throws {}
}

private struct Holder: Codable {
    var name: String
    var flag: Flag?
}

/// A type that reads nothing.
private struct Anything: Decodable {
    init(from decoder: any Decoder) throws {}
}

/// `JSONSchema.any`, the empty schema, which accepts every value.
struct JSONSchemaAnyTests {
    @Test func aTypeThatReadsNothingRecordsAny() throws {
        #expect(try JSONSchema(for: Anything.self) == .any)
    }

    @Test func anAnnotatedMarkerRecordsOnlyItsAnnotations() throws {
        let schema = try JSONSchema(for: Holder.self)
        #expect(schema.description == #"{"type":"object","title":"Holder","properties":{"name":{"type":"string"},"flag":{"x-flag":"Folder"}},"required":["name"]}"#)
        #expect(try JSONDecoder().decode(JSONSchema.self, from: JSONEncoder().encode(schema)) == schema)
    }

    @Test func anyIsWrittenAsTheEmptySchema() throws {
        #expect(JSONSchema.any.description == "{}")
        #expect(JSONSchema(json: [:]) == .any)
        #expect(JSONSchema(json: ["x-flag": true]) == .annotated(.any, [.keyword("flag")]))
    }

    @Test func anyAcceptsEveryValueAndSchema() {
        for value: JSONRepresentation in [.null, true, 1, 1.5, "a", [1], ["a": 1]] {
            #expect(JSONSchema.any.contains(value), "\(value)")
        }
        for schema: JSONSchema in [.any, .null, .string(), .optional(.integer()), .object([(key: "a", value: .boolean)])] {
            #expect(JSONSchema.any.isSuperset(of: schema), "\(schema)")
        }
    }

    @Test func onlyAnyAcceptsAny() {
        #expect(!JSONSchema.string().isSuperset(of: .any))
        #expect(!JSONSchema.optional(.string()).isSuperset(of: .any))
        #expect(JSONSchema.optional(.any).isSuperset(of: .any))
        #expect(JSONSchema.any.isCompatible(with: .annotated(.any, [.deprecated])))
    }

    @Test func anyEqualsOnlyItself() {
        #expect(JSONSchema.any == .annotated(.any, [.deprecated]))
        #expect(JSONSchema.any.hashValue == JSONSchema.annotated(.any, [.deprecated]).hashValue)
        #expect(JSONSchema.any != .null)
        #expect(JSONSchema.any != .object([]))
    }
}
