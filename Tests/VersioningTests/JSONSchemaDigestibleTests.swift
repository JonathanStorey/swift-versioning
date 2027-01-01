import Foundation
import Testing
@testable import Versioning

@Suite struct JSONSchemaDigestibleTests {
    // Reference values from Python: `uuid.UUID(bytes=hashlib.sha256(text.encode()).digest()[:16])`.
    @Test func checksumIsOfTheCanonicalText() {
        #expect(JSONSchema.string().checksum(using: Digester(encoding: .bytes)).uuid.uuidString == "00404E68-6415-370F-1711-C4D7ACFA2905")
        #expect(#"{"type":"string"}"#.checksum(using: Digester(encoding: .bytes)) == JSONSchema.string().checksum(using: Digester(encoding: .bytes)))
        // The typed encoding, `hashlib.sha256(cbor2.dumps(text)).digest()[:16]`, also holds the text's length.
        #expect(#"{"type":"string"}"#.checksum() == JSONSchema.string().checksum())
    }

    // These values must never change. A failure here means every stored checksum
    // changed with it.
    @Test func checksumsAreStableAcrossReleases() {
        #expect(JSONSchema.string().checksum(using: Digester(encoding: .bytes)).uuid.uuidString == "00404E68-6415-370F-1711-C4D7ACFA2905")
        let object: JSONSchema = .object([
            (key: "b", value: .integer()),
            (key: "a", value: .optional(.string(cases: ["y", "x"]))),
        ])
        #expect(object.checksum(using: Digester(encoding: .bytes)).uuid.uuidString == "A4EC6FA7-8DC5-BDAE-D4B8-37B214B8F50F")
        #expect(JSONSchema.array(.optional(.number())).checksum(using: Digester(encoding: .bytes)).uuid.uuidString == "ABDEDBAC-6141-FBFF-A394-31F41115F6AC")
    }

    @Test func orderDoesNotChangeTheChecksum() {
        let first: JSONSchema = .object([(key: "a", value: .string(cases: ["x", "y", "z"])), (key: "b", value: .optional(.integer(cases: [3, 1, 2])))])
        let second: JSONSchema = .object([(key: "b", value: .optional(.integer(cases: [2, 3, 1]))), (key: "a", value: .string(cases: ["z", "x", "y"]))])
        #expect(first.checksum() == second.checksum())
    }

    @Test func canonicallyEquivalentKeysShareAChecksum() {
        let composed: JSONSchema = .object([(key: "caf\u{E9}", value: .string(cases: ["\u{E9}t\u{E9}"]))])
        let decomposed: JSONSchema = .object([(key: "cafe\u{301}", value: .string(cases: ["e\u{301}te\u{301}"]))])
        #expect(composed == decomposed)
        #expect(composed.checksum() == decomposed.checksum())
    }

    @Test func checksumsMatchEquality() {
        let schemas: [JSONSchema] = [
            .null, .boolean, .number(),
            .integer(), .integer(cases: []), .integer(cases: [1]), .integer(cases: [1, 2]),
            .string(), .string(cases: []), .string(cases: ["a"]), .string(cases: ["a", "b"]),
            .array(.string()), .array(.optional(.string())), .array(.array(.string())),
            .optional(.string()), .optional(.optional(.string())),
            .object([]),
            .object([(key: "a", value: .string())]),
            .object([(key: "a", value: .optional(.string()))]),
            .object([(key: "a", value: .optional(.optional(.string())))]),
            .object([(key: "b", value: .string())]),
            .object([(key: "a", value: .string()), (key: "b", value: .string())]),
            .object([(key: "b", value: .string()), (key: "a", value: .string())]),
            .object([(key: "a", value: .object([(key: "a", value: .string())]))]),
            .optional(.object([(key: "a", value: .string())])),
        ]
        for lhs in schemas {
            for rhs in schemas {
                #expect((lhs == rhs) == (lhs.checksum() == rhs.checksum()), "\(lhs) vs \(rhs)")
            }
        }
    }

    @Test func checksumTracksTheTypeItWasDerivedFrom() throws {
        struct Before: Decodable { var name: String }
        struct After: Decodable { var name: String; var nickname: String? }
        struct Renamed: Decodable { var title: String }
        let before = try JSONSchema(for: Before.self).checksum()
        #expect(try JSONSchema(for: Before.self).checksum() == before)
        #expect(try JSONSchema(for: After.self).checksum() != before)
        #expect(try JSONSchema(for: Renamed.self).checksum() != before)
    }
}
