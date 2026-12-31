import Foundation
import Testing
@testable import Versioning

@Suite struct JSONParsingTests {
    /// The tree `JSONDecoder` builds through `init(from:)`, the reading `init(parsing:)` must match.
    private func decoded(_ text: String) throws -> JSONRepresentation {
        try JSONDecoder().decode(JSONRepresentation.self, from: Data(text.utf8))
    }

    @Test func randomDocumentsMatchTheDecoderTree() throws {
        var generator: SplitMix64 = SplitMix64(seed: 7)
        for _ in 0..<500 {
            let value: JSONRepresentation = .random(depth: 4, using: &generator)
            let text: String = value.description
            let parsed: JSONRepresentation = try JSONRepresentation(parsing: text)
            let expected: JSONRepresentation = try decoded(text)
            let fromData: JSONRepresentation = try JSONRepresentation(parsing: Data(text.utf8))
            #expect(parsed == value)
            #expect(parsed == expected)
            #expect(fromData == parsed)
        }
    }

    @Test func numbersReadAsTheDecoderReadsThem() throws {
        let texts: [String] = [
            "0", "-0", "1", "-1", "1.0", "-2.50", "1e2", "1E+2", "1.5e-7", "2e-1", "0.1", "0.30000000000000004",
            "3.141592653589793", "2.0000000000000000001", "1e300", "123456789012345678901234567890",
            "9223372036854775807", "9223372036854775808", "-9223372036854775808", "-9223372036854775809",
            "18446744073709551615", "18446744073709551616", "786804000.123", "5e-324",
        ]
        for text in texts {
            let parsed: JSONRepresentation = try JSONRepresentation(parsing: text)
            let expected: JSONRepresentation = try decoded(text)
            let parsedArray: JSONRepresentation = try JSONRepresentation(parsing: "[\(text)]")
            let expectedArray: JSONRepresentation = try decoded("[\(text)]")
            #expect(parsed == expected, "\(text)")
            #expect(parsedArray == expectedArray, "[\(text)]")
        }
        #expect(try JSONRepresentation(parsing: "1.0") == .number("1"))
        #expect(try JSONRepresentation(parsing: "1e2") == .number("100"))
        #expect(try JSONRepresentation(parsing: "-0") == .number("0"))
        #expect(try JSONRepresentation(parsing: "2.0000000000000000001") == .number("2.0000000000000000001"))
    }

    @Test func encodedSwiftValuesReadAsTheirTree() throws {
        struct Sample: Codable {
            var date: Date = Date(timeIntervalSinceReferenceDate: 786_804_000.125)
            var id: UUID = UUID(uuidString: "6F9619FF-8B86-D011-B42D-00C04FC964FF")!
            var url: URL = URL(string: "https://example.com/a/b?c=d")!
            var double: Double = 0.1
            var float: Float = 0.1
            var decimal: Decimal = Decimal(string: "12.345")!
            var big: UInt64 = .max
            var small: Int64 = .min
            var text: String = "Tab\t \"quoted\" \\ /slash é 😀 \u{1}"
            var nothing: Int? = nil
        }
        let data: Data = try JSONEncoder().encode(Sample())
        let parsed: JSONRepresentation = try JSONRepresentation(parsing: data)
        let decoded: JSONRepresentation = try JSONDecoder().decode(JSONRepresentation.self, from: data)
        let built: JSONRepresentation = try JSONRepresentation(Sample())
        #expect(parsed == decoded)
        #expect(parsed == built)
    }

    @Test func escapesAndSurrogates() throws {
        #expect(try JSONRepresentation(parsing: #""a\"b\\c\/d\b\f\n\r\t""#) == .string("a\"b\\c/d\u{8}\u{C}\n\r\t"))
        #expect(try JSONRepresentation(parsing: #""éé""#) == .string("éé"))
        #expect(try JSONRepresentation(parsing: #""😀 after""#) == .string("😀 after"))
        #expect(try JSONRepresentation(parsing: "\"plain é 😀\"") == .string("plain é 😀"))
        #expect(try JSONRepresentation(parsing: #""\u0000""#) == .string("\u{0}"))
    }

    @Test func objectKeysKeepDocumentOrder() throws {
        let parsed: JSONRepresentation = try JSONRepresentation(parsing: #" { "b" : 1 , "a" : [ ] , "c" : { } } "#)
        guard case .object(let pairs) = parsed else { Issue.record("Not an object"); return }
        #expect(pairs.map(\.key) == ["b", "a", "c"])
    }

    @Test func standaloneValuesAndWhitespace() throws {
        #expect(try JSONRepresentation(parsing: " \n\t\rnull ") == .null)
        #expect(try JSONRepresentation(parsing: "true") == .bool(true))
        #expect(try JSONRepresentation(parsing: "false") == .bool(false))
        #expect(try JSONRepresentation(parsing: #""text""#) == .string("text"))
        #expect(try JSONRepresentation(parsing: "42") == .number("42"))
    }

    @Test(arguments: [
        "", " ", "nul", "truex", "[1,]", "[1 2]", "{\"a\":1,}", "{\"a\" 1}", "{a:1}", "{\"a\":1} x", "01", "+1", ".5",
        "1.", "1e", "-", "--1", "1e400", "-1e400", "\"open", "\"\u{1}\"", #""\x""#, #""\u12""#, #""\ud83d""#, #""\ude00""#, #""\ud83dx""#,
        "{\"a\":1,\"a\":2}", "[1]]", "NaN", "Infinity",
    ])
    func invalidDocumentsThrow(text: String) {
        #expect(throws: DecodingError.self) { try JSONRepresentation(parsing: text) }
    }

    @Test func invalidUTF8Throws() {
        #expect(throws: DecodingError.self) { try JSONRepresentation(parsing: Data([0x22, 0xFF, 0x22])) }
        #expect(throws: DecodingError.self) { try JSONRepresentation(parsing: Data([0x22, 0x5C, 0x6E, 0xC3, 0x22])) }
    }

    /// Text one or two bytes from a document reads as `JSONDecoder` reads it, or not at all. Foundation also takes a
    /// comma before a closing bracket, a zero byte after a number and a repeated key, which RFC 8259 or the package does
    /// not.
    @Test func brokenDocumentsReadAsTheDecoderReadsThem() {
        var generator = SplitMix64(seed: 9)
        let documents = [#"{"a":[1,-0.5e+3,true,false,null,"x\u00e9\n\ud83d\ude00"],"b":{"c":""}}"#, " 12 ", #""\/\b""#, "[1e400,0.0,10]", "[\"é😀\"]"]
        let bytes: [UInt8] = Array("{}[]\",:\\u0123456789eE+-.tfn /*\n\t\u{1F}a".utf8) + [0x80, 0xFF, 0xC0, 0xED, 0xA0]
        for round in 0..<10000 {
            var text = Array(documents[round % documents.count].utf8)
            for _ in 0...Int.random(in: 0...1, using: &generator) {
                let index = text.indices.randomElement(using: &generator)!
                switch Int.random(in: 0..<3, using: &generator) {
                case 0: text[index] = bytes.randomElement(using: &generator)!
                case 1: text.insert(bytes.randomElement(using: &generator)!, at: index)
                default: text.remove(at: index)
                }
            }
            let parsed = try? JSONRepresentation(parsing: Data(text))
            let decoded = try? JSONDecoder().decode(JSONRepresentation.self, from: Data(text))
            let readable = String(decoding: text, as: UTF8.self)
            if let parsed {
                #expect(parsed == decoded, "\(readable)")
            } else if decoded != nil {
                #expect(readable.contains(/,\s*[\]}]/) || readable.matches(of: /"[ab]"\s*:/).count > 1, "\(readable)")
            }
        }
    }

    @Test func nestingStopsAt512() throws {
        let allowed: String = String(repeating: "[", count: 512) + String(repeating: "]", count: 512)
        #expect(throws: Never.self) { try JSONRepresentation(parsing: allowed) }
        let deeper: String = String(repeating: "[", count: 513) + String(repeating: "]", count: 513)
        #expect(throws: DecodingError.self) { try JSONRepresentation(parsing: deeper) }
        // Open containers wait on the heap, so a full-depth document parses on a test thread's small stack.
        let mixed: String = String(repeating: #"{"a":["#, count: 256) + "1" + String(repeating: "]}", count: 256)
        #expect(throws: Never.self) { try JSONRepresentation(parsing: mixed) }
    }

    @Test func nestedContainersCloseInOrder() throws {
        let parsed: JSONRepresentation = try JSONRepresentation(parsing: #"[{"a":[1,{"b":[]}],"c":{}},[[2]],3]"#)
        #expect(parsed == [["a": [1, ["b": []]], "c": [:]], [[2]], 3])
    }
}
