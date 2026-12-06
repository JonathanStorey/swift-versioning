import Foundation
import Testing
@testable import Versioning

private struct Edit: Codable {
    var name: String
    var timestamp: Timestamp
}

/// `Timestamp` wraps a time-ordered version 7 UUID.
struct TimestampTests {
    @Test func storesADateExactly() throws {
        // A date no other test uses: tests run in parallel, and the shared generator advances a date it has just stored.
        let date = Date(timeIntervalSinceReferenceDate: 784_000_000.123_456_789)
        let timestamp = try Timestamp(date)
        #expect(timestamp.date == date)
        #expect(Timestamp(rawValue: timestamp.rawValue) == timestamp)
    }

    @Test func nowIsCurrent() {
        let before = Date.now
        let timestamp = Timestamp()
        #expect(before <= timestamp.date && timestamp.date <= Date.now.addingTimeInterval(0.001))
    }

    @Test func rejectsOtherUUIDs() throws {
        #expect(Timestamp(rawValue: UUID()) == nil)
        #expect(Timestamp(rawValue: try #require(UUID(uuidString: "0190A1B2-C3D4-7FFF-B000-000000000000"))) == nil)
        #expect(throws: Timestamp.Error.outOfRange) { try Timestamp(Date(timeIntervalSince1970: -1)) }
    }

    @Test func sortsByCreation() throws {
        let timestamps = (0..<1_000).map { _ in Timestamp() }
        #expect(timestamps == timestamps.sorted())
        #expect(try Timestamp(sampleDate.addingTimeInterval(-60)) < Timestamp(sampleDate))
    }

    @Test func codesAsUUIDText() throws {
        let timestamp = Timestamp()
        let data = try JSONEncoder().encode([timestamp])
        #expect(String(decoding: data, as: UTF8.self) == "[\"\(timestamp.rawValue.uuidString)\"]")
        #expect(try JSONDecoder().decode([Timestamp].self, from: data) == [timestamp])
        let other = Data("[\"\(UUID().uuidString)\"]".utf8)
        #expect(throws: DecodingError.self) { try JSONDecoder().decode([Timestamp].self, from: other) }
    }

    @Test func recordsAsAUUIDString() throws {
        #expect(try JSONSchema(for: Edit.self) == .object([(key: "name", value: .string()), (key: "timestamp", value: .string(format: .uuid))]))
        #expect(JSONRepresentation.Path(keyPath: \Edit.timestamp)?.description == "$.timestamp")
        #expect(JSONRepresentation.Path(keyPath: \Edit.name)?.description == "$.name")
        #expect(try JSONSchema(for: Edit.self).description.contains(#""timestamp":{"type":"string","format":"uuid","x-uuid-version":"7"}"#))
        #expect(try JSONSchema(for: UUID.self).description == #"{"type":"string","format":"uuid"}"#)
    }
}
