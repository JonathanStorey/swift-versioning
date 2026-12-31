#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Foundation
import Testing
@testable import Versioning

/// Every Foundation and standard library type a model is likely to hold has a schema, which contains its value, and
/// encodes as `JSONEncoder` writes it. One that rejects the recorder's placeholder cannot be stored, and one that traps
/// on it takes the app with it, as `URLComponents` once did.
@Suite struct FoundationTypeTests {
    private func holds<T: Codable>(_ value: T, _ comment: Comment? = nil) throws {
        let schema = try JSONSchema(for: T.self)
        let json = try JSONRepresentation(value)
        #expect(schema.contains(json), "\(T.self) \(json)")
        #expect(try JSONRepresentation(parsing: JSONEncoder().encode([value])).isEquivalent(to: [json]) || value is any SetAlgebra, "\(T.self) \(json)")
        let read = try JSONDecoder().decode(JSONSchema.self, from: JSONEncoder().encode(schema))
        #expect(read == schema && read.checksum() == schema.checksum(), "\(T.self)")
        #expect(throws: Never.self, "\(T.self)") { try JSONSchema.placeholder(for: T.self) }
    }

    @Test func datesAndPlaces() throws {
        try holds(Date.now)
        try holds(DateComponents(year: 2026, month: 12))
        try holds(DateInterval(start: .distantPast, duration: 5))
        try holds(TimeZone(identifier: "America/Toronto")!)
        try holds(Locale(identifier: "en_CA"))
        try holds(Duration.seconds(1.5))
    }

    @Test func texts() throws {
        try holds(URL(string: "https://example.com/a?b=c")!)
        try holds(URLComponents(string: "https://example.com/a?b=c")!)
        try holds(UUID())
        try holds(Data([0, 255]))
        try holds(CharacterSet(charactersIn: "ab"))
        try holds(PersonNameComponents(givenName: "Ada"))
        try holds("A character".first.map(String.init)!)
    }

    @Test func numbers() throws {
        try holds(Decimal.greatestFiniteMagnitude)
        try holds(Double.leastNonzeroMagnitude)
        try holds(Double.greatestFiniteMagnitude)
        try holds(Float.greatestFiniteMagnitude)
        try holds(Float(0.1))
        try holds(UInt64.max)
        try holds(Int64.min)
        try holds(Measurement(value: 1, unit: UnitLength.meters))
        try holds(CGPoint(x: 1, y: 2))
        try holds(CGRect(x: 1, y: 2, width: 3, height: 4))
    }

    @Test func collections() throws {
        try holds(1..<3)
        try holds(1...3)
        try holds(1...)
        try holds(...3)
        try holds(ContiguousArray([1]))
        try holds(IndexPath(indexes: [1, 2]))
        try holds(IndexSet([1, 2]))
        try holds([1: [2: 3]])
        try holds([UUID(): ["a": Set([1])]])
        try holds([Int?.none, 1])
    }

    @Test func thePackagesOwn() throws {
        try holds("text".checksum())
        try holds(Timestamp())
        try holds(["a", 0, "b"] as JSONRepresentation.Path)
    }
}
