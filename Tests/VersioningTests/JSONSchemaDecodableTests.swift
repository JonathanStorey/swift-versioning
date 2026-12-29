import Foundation
import Testing
@testable import Versioning

// MARK: - Fixtures

private struct Person: Codable {
    var name: String
    var age: Int
    var nickname: String?
    var scores: [Double]
}

private struct Address: Codable {
    var city: String
    var zip: String?
}

private struct Company: Codable {
    var name: String
    var headquarters: Address
    var offices: [Address]
    var parent: Address?
    var tags: [String?]
    var grid: [[Int]]
    var flags: Set<Bool>
}

private struct Renamed: Codable {
    var firstName: String
    var isActive: Bool

    enum CodingKeys: String, CodingKey {
        case firstName = "first_name"
        case isActive = "active"
    }
}

private enum Color: String, Codable, CaseIterable {
    case red, green
}

private enum Priority: Int, Codable, CaseIterable {
    case low = 1, high = 2
}

private enum Mood: String, Codable {
    case happy
}

private struct Palette: Codable {
    var primary: Color
    var accent: Color?
    var priority: Priority
}

private struct Stamped: Codable {
    var created: Date
    var link: URL
    var payload: Data
    var amount: Decimal
    var id: UUID
}

private struct HandWritten: Decodable {
    var x: Int
    var label: String

    enum CodingKeys: String, CodingKey { case point, label }
    enum PointKeys: String, CodingKey { case x }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let point = try container.nestedContainer(keyedBy: PointKeys.self, forKey: .point)
        x = try point.decode(Int.self, forKey: .x)
        label = try container.decode(String.self, forKey: .label)
    }
}

private struct Tree: Codable {
    var value: Int
    var children: [Tree]
}

private final class LinkedNode: Codable {
    var value = 0
    var next: LinkedNode?
}

private final class Loop: Codable {
    var next: Loop
}

private struct WithDictionary: Codable {
    var counts: [String: Int]
}

private enum Weekday: String, Codable, CodingKeyRepresentable { case monday, tuesday }

private enum Planet: String, Codable, CodingKeyRepresentable, CaseIterable { case mercury, venus }

private enum Level: Int, Codable, CodingKeyRepresentable, CaseIterable { case low = 1, high = 2 }

private struct WithMood: Codable {
    var mood: Mood
}

private struct Pair: Decodable {
    var first: Int
    var second: Int

    init(from decoder: any Decoder) throws {
        var container = try decoder.unkeyedContainer()
        first = try container.decode(Int.self)
        second = try container.decode(Int.self)
    }
}

// MARK: - Tests

@Suite struct JSONSchemaDecodableTests {
    @Test func scalarsAndCollections() throws {
        #expect(try JSONSchema(for: String.self) == .string())
        #expect(try JSONSchema(for: Bool.self) == .boolean)
        #expect(try JSONSchema(for: Int.self) == .integer())
        #expect(try JSONSchema(for: UInt8.self) == .integer(minimum: 0, maximum: 255))
        #expect(try JSONSchema(for: Double.self) == .number())
        #expect(try JSONSchema(for: Float.self) == .number(format: .float))
        #expect(try JSONSchema(for: Int?.self) == .optional(.integer()))
        #expect(try JSONSchema(for: [String].self) == .array(.string()))
        #expect(try JSONSchema(for: [Int?].self) == .array(.optional(.integer())))
        #expect(try JSONSchema(for: [[Bool]].self) == .array(.array(.boolean)))
    }

    @Test func flatStruct() throws {
        let expected: JSONSchema = .object([
            (key: "name", value: .string()),
            (key: "age", value: .integer()),
            (key: "nickname", value: .optional(.string())),
            (key: "scores", value: .array(.number())),
        ])
        #expect(try JSONSchema(for: Person.self) == expected)
    }

    @Test func propertiesFollowDeclarationOrder() throws {
        guard case .object(let properties, _) = try JSONSchema(for: Person.self) else {
            Issue.record("Expected an object")
            return
        }
        #expect(properties.map(\.key) == ["name", "age", "nickname", "scores"])
    }

    @Test func nestedStructsArraysAndOptionals() throws {
        let address: JSONSchema = .object([(key: "city", value: .string()), (key: "zip", value: .optional(.string()))])
        let expected: JSONSchema = .object([
            (key: "name", value: .string()),
            (key: "headquarters", value: address),
            (key: "offices", value: .array(address)),
            (key: "parent", value: .optional(address)),
            (key: "tags", value: .array(.optional(.string()))),
            (key: "grid", value: .array(.array(.integer()))),
            (key: "flags", value: .set(.boolean)),
        ])
        #expect(try JSONSchema(for: Company.self) == expected)
    }

    @Test func customCodingKeysAreUsed() throws {
        let expected: JSONSchema = .object([(key: "first_name", value: .string()), (key: "active", value: .boolean)])
        #expect(try JSONSchema(for: Renamed.self) == expected)
    }

    @Test func caseIterableRawValueEnums() throws {
        #expect(try JSONSchema(for: Color.self) == .string(cases: ["red", "green"]))
        #expect(try JSONSchema(for: Priority.self) == .integer(cases: [1, 2]))
        let expected: JSONSchema = .object([
            (key: "primary", value: .string(cases: ["red", "green"])),
            (key: "accent", value: .optional(.string(cases: ["red", "green"]))),
            (key: "priority", value: .integer(cases: [1, 2])),
        ])
        #expect(try JSONSchema(for: Palette.self) == expected)
    }

    @Test func foundationTypesMatchJSONEncoderDefaults() throws {
        let expected: JSONSchema = .object([
            (key: "created", value: .number(format: .date)),
            (key: "link", value: .string(format: .uriReference)),
            (key: "payload", value: .string(format: .base64)),
            (key: "amount", value: .number(format: .decimal)),
            (key: "id", value: .string(format: .uuid)),
        ])
        #expect(try JSONSchema(for: Stamped.self) == expected)
    }

    @Test func handWrittenNestedContainers() throws {
        let expected: JSONSchema = .object([
            (key: "point", value: .object([(key: "x", value: .integer())])),
            (key: "label", value: .string()),
        ])
        #expect(try JSONSchema(for: HandWritten.self) == expected)
    }

    @Test func schemaKeysMatchJSONEncoderOutput() throws {
        let person = Person(name: "Ada", age: 36, nickname: "A", scores: [9.5])
        let encoded = try JSONDecoder().decode(JSONRepresentation.self, from: JSONEncoder().encode(person))
        guard case .object(let object) = encoded, case .object(let properties, _) = try JSONSchema(for: Person.self) else {
            Issue.record("Expected objects")
            return
        }
        #expect(Set(object.map(\.key)) == Set(properties.map(\.key)))
    }

    @Test func recursiveTypesReferenceThemselves() throws {
        let tree = try JSONSchema(for: Tree.self)
        #expect(tree == .object([(key: "value", value: .integer()), (key: "children", value: .array(.reference("Tree")))]))
        let list = try JSONSchema(for: LinkedNode.self)
        #expect(list == .object([(key: "value", value: .integer()), (key: "next", value: .optional(.reference("LinkedNode")))]))
    }

    @Test func aTypeThatHoldsItselfDirectlyThrows() {
        #expect(throws: DecodingError.self) { try JSONSchema(for: Loop.self) }
    }

    @Test func stringKeyedDictionariesRecordTheirValues() throws {
        #expect(try JSONSchema(for: [String: Int].self) == .dictionary(.integer()))
        #expect(try JSONSchema(for: WithDictionary.self) == .object([(key: "counts", value: .dictionary(.integer()))]))
        #expect(try JSONSchema(for: [String: [String: Bool?]].self) == .dictionary(.dictionary(.optional(.boolean))))
    }

    @Test func dictionariesKeyedByCodingKeysRecordTheirKeysAndValues() throws {
        #expect(try JSONSchema(for: [String: Int].self) == .dictionary(.integer(), keys: .string()))
        #expect(try JSONSchema(for: [Int: String].self) == .dictionary(.string(), keys: .integer()))
        #expect(try JSONSchema(for: [Weekday: Int].self) == .dictionary(.integer(), keys: .string()))
        #expect(try JSONSchema(for: [Planet: Int].self) == .dictionary(.integer(), keys: .string(cases: ["mercury", "venus"])))
        #expect(try JSONSchema(for: [Level: Bool].self) == .dictionary(.boolean, keys: .integer(cases: [1, 2])))
        #expect(try JSONSchema(for: [Int: String].self) != JSONSchema(for: [String: String].self))
    }

    @Test func dictionaryKeysKeepTheirEnumTitle() throws {
        guard case .dictionary(_, let keys) = try JSONSchema(for: [Planet: Int].self) else { Issue.record("Not a dictionary"); return }
        #expect(keys.title == "Planet")
    }

    @Test func containsAgreesWithJSONDecoderOnDictionaryKeys() throws {
        let texts = [#"{"1":"a","-2":"b"}"#, #"{"+3":"a"}"#, #"{"abc":"a"}"#, #"{"1.5":"a"}"#, #"{" 1":"a"}"#, #"{"":"a"}"#,
                     #"{"mercury":"a"}"#, #"{"pluto":"a"}"#, #"{"2":"a"}"#, #"{"3":"a"}"#]
        func agrees<Key: Codable & Hashable>(_ type: [Key: String].Type) throws {
            let schema = try JSONSchema(for: type)
            for text in texts {
                let decodes = (try? JSONDecoder().decode(type, from: Data(text.utf8))) != nil
                let json = try JSONDecoder().decode(JSONRepresentation.self, from: Data(text.utf8))
                #expect(schema.contains(json) == decodes, "\(type) \(text)")
            }
        }
        try agrees([String: String].self)
        try agrees([Int: String].self)
        try agrees([Planet: String].self)
        try agrees([Level: String].self)
    }

    @Test func dictionariesWrittenAsArraysRecordKeyValuePairs() throws {
        // `JSONEncoder` writes these keys and values in turn in one flat array.
        #expect(try JSONSchema(for: [UUID: String].self) == .keyValuePairs(.string(), keys: .string(format: .uuid)))
        #expect(try JSONSchema(for: [UUID: [Int]].self) == .keyValuePairs(.array(.integer()), keys: .string(format: .uuid)))
    }

    @Test func rawValueEnumsWithoutCaseIterableThrow() {
        #expect(throws: DecodingError.self) { try JSONSchema(for: WithMood.self) }
    }

    @Test func positionalArraysRecordATuple() throws {
        #expect(try JSONSchema(for: Pair.self) == .tuple([.integer(), .integer()]))
    }
}

@Suite struct JSONSchemaTitleTests {
    enum Priority: String, Codable, CaseIterable { case low, high }
    enum Level: Int, Codable, CaseIterable { case one = 1, two }
    struct Address: Codable { var city: String }
    struct Contact: Codable {
        var name: String
        var priority: Priority
        var level: Level?
        var home: Address?
        var tags: [String]
    }

    @Test func namedTypesRecordTheirTitles() throws {
        let schema = try JSONSchema(for: Contact.self)
        #expect(schema.title == "Contact")
        guard case .object(let properties, _) = schema else { Issue.record("Not an object"); return }
        let byName = Dictionary(uniqueKeysWithValues: properties.map { ($0.key, $0.value) })
        #expect(byName["name"]?.title == nil, "A plain String has no name of its own.")
        #expect(byName["priority"]?.title == "Priority")
        #expect(byName["tags"]?.title == nil)
        guard case .optional(let level)? = byName["level"], case .optional(let home)? = byName["home"] else {
            Issue.record("Not optional"); return
        }
        #expect(level.title == "Level")
        #expect(home.title == "Address", "An Optional keeps the name of what it wraps.")
    }

    @Test func titlesAreWrittenAndReadBack() throws {
        let schema = try JSONSchema(for: Contact.self)
        let text = schema.description
        #expect(text.contains(#""title":"Contact""#))
        #expect(text.contains(#""title":"Priority""#))
        let read = try #require(JSONSchema(document: schema.json))
        #expect(read.title == "Contact")
        #expect(read.description == text)
    }

    @Test func titlesNeverChangeIdentity() throws {
        let titled = try JSONSchema(for: Contact.self)
        let untitled = titled.untitled
        #expect(untitled.title == nil)
        #expect(titled == untitled)
        #expect(titled.hashValue == untitled.hashValue)
        #expect(titled.id == untitled.id)
        #expect(JSONSchema.object([], title: "A") == .object([], title: "B"))
        #expect(JSONSchema.string(cases: ["a"], title: "A").isSuperset(of: .string(cases: ["a"], title: "B")))
    }
}

@Suite struct JSONSchemaReferenceTests {
    struct Node: Codable {
        var name: String
        var children: [Node]
        var parent: [String: Node]?
    }

    @Test func aReferenceIsWrittenAgainstAnAnchor() throws {
        let schema = try JSONSchema(for: Node.self)
        let text = schema.description
        #expect(text.contains(#""$anchor":"Node""#))
        #expect(text.contains(##""$ref":"#Node""##))
        let read = try #require(JSONSchema(document: schema.json))
        #expect(read == schema)
        #expect(read.description == text)
    }

    @Test func containsFollowsReferences() throws {
        let schema = try JSONSchema(for: Node.self)
        #expect(schema.contains(["name": "a", "children": [["name": "b", "children": []]]]))
        #expect(!schema.contains(["name": "a", "children": [["name": 1, "children": []]]]), "A child is checked as a Node.")
        #expect(!JSONSchema.reference("Missing").contains(["name": "a"]))
    }

    @Test func compatibilityFollowsReferences() throws {
        let schema = try JSONSchema(for: Node.self)
        #expect(schema.isCompatible(with: schema))
        let loose = JSONSchema.object([(key: "name", value: .string()), (key: "children", value: .array(.reference("Node")))], title: "Node")
        #expect(loose.isSuperset(of: schema), "It ignores the optional parent.")
        let strict = JSONSchema.object([(key: "name", value: .string(cases: ["a"])), (key: "children", value: .array(.reference("Node")))], title: "Node")
        #expect(!strict.isSuperset(of: schema), "A child's name may be any string.")
    }

    @Test func anOptionalKeyHoldingItselfIsAReference() throws {
        guard case .object(let properties, _) = try JSONSchema(for: Node.self),
              let parent = properties.first(where: { $0.key == "parent" })?.value else {
            Issue.record("Not an object"); return
        }
        #expect(parent == .optional(.dictionary(.reference("Node"))))
    }

    private struct Bookmark: Codable, Equatable {
        var link: URLComponents
        var alternatives: [URLComponents] = []
        var other: URLComponents?
    }

    /// Decoding `URLComponents` from placeholders would trap, as an empty scheme is not a valid one.
    @Test func urlComponentsAreAnObject() throws {
        let link = try #require(URLComponents(string: "https://user:word@example.com:8080/a/b?c=d#e"))
        let schema = try JSONSchema(for: Bookmark.self)
        guard case .object(let properties, _) = schema, case .object(let fields, title: "URLComponents")? = properties.first(where: { $0.key == "link" })?.value else {
            Issue.record("Not an object"); return
        }
        // Every field it can write, and what it writes fits.
        guard case .object(let written) = try JSONRepresentation(link) else { Issue.record("Not an object"); return }
        #expect(Set(fields.map(\.key)) == Set(written.map(\.key)))
        for value in [Bookmark(link: link, alternatives: [link], other: link), Bookmark(link: URLComponents())] {
            #expect(schema.contains(try JSONRepresentation(value)))
        }
        #expect(!schema.contains(["link": ["path": "", "port": "80"], "alternatives": []]))

        let recorded = try JSONSchema.placeholder(for: Bookmark.self)
        #expect(recorded.scalars[.string(recorded.value.link.path)]?.description == "$.link.path")
        #expect(recorded.scalars[.string(try #require(recorded.value.link.host))]?.description == "$.link.host")
        #expect(recorded.scalars[try JSONRepresentation(#require(recorded.value.link.port))]?.description == "$.link.port")
        #expect(recorded.scalars[.string(try #require(recorded.value.other).path)]?.description == "$.other.path")
    }
}
