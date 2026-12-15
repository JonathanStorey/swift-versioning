import Foundation

extension JSONRepresentation {
    /// The JSON value `json` holds, read from its UTF-8 bytes by hand.
    ///
    /// The tree is the one `JSONDecoder` builds through ``init(from:)``, number text included: `1.0` and `1e2` read
    /// as `1` and `100`, and a fraction `Double` would round keeps its exact text. Object keys keep the order they
    /// have in `json`. Any value may stand alone, such as `"text"` or `42`, and whitespace may surround it.
    ///
    /// A value is never read through `Decoder`, which tries each kind in turn and throws for every wrong guess, so
    /// this is the way to read stored or received JSON. The label keeps it apart from ``init(_:)``: `Data` is itself
    /// `Encodable`, so `JSONRepresentation(data)` encodes the bytes as a Base64 string.
    ///
    /// - Throws: `DecodingError.dataCorrupted` when `json` is not one JSON value in valid UTF-8, an object repeats a
    ///   key, or values nest deeper than 512, as `JSONDecoder` refuses.
    public init(parsing json: Data) throws(DecodingError) {
        let result: Result<JSONRepresentation, DecodingError> = json.withUnsafeBytes { raw in
            var parser = Parser(bytes: raw.bindMemory(to: UInt8.self))
            return Result { () throws(DecodingError) in try parser.document() }
        }
        self = try result.get()
    }

    /// The JSON value the text `json` holds, as ``init(parsing:)-(Data)`` reads its bytes.
    public init(parsing json: String) throws(DecodingError) {
        var json: String = json
        let result: Result<JSONRepresentation, DecodingError> = json.withUTF8 { bytes in
            var parser = Parser(bytes: bytes)
            return Result { () throws(DecodingError) in try parser.document() }
        }
        self = try result.get()
    }
}

/// Reads one JSON document from `bytes`, moving `index` past what it read.
///
/// Each value is told apart by its first byte. Open arrays and objects wait on the heap rather than on the call stack,
/// so a document nested 512 deep needs no more stack than a flat one, even on a secondary thread.
private struct Parser {
    let bytes: UnsafeBufferPointer<UInt8>
    var index: Int = 0

    init(bytes: UnsafeBufferPointer<UInt8>) {
        self.bytes = bytes
    }

    /// An array or object whose closing bracket is still ahead, with what it holds so far. An object also holds the
    /// key its next value goes under, and every key it has, so a repeated key throws.
    private struct Open {
        let isArray: Bool
        var elements: [JSONRepresentation] = []
        var pairs: JSONRepresentation.Object = []
        var key: String = ""
        var keys: Set<String> = []
    }

    /// The one value `bytes` hold, with nothing but whitespace around it.
    ///
    /// The innermost open container is `open`, changed in place, and the ones around it wait in `parents`. `depth`
    /// counts them all, so `open` means nothing at depth 0.
    mutating func document() throws(DecodingError) -> JSONRepresentation {
        var open: Open = Open(isArray: true)
        var parents: [Open] = []
        var depth: Int = 0
        while true {
            // Read a value. An opening bracket only starts one, unless it closes at once.
            skipWhitespace()
            guard index < bytes.count else { throw corrupted("Unexpected end of JSON") }
            var value: JSONRepresentation
            switch bytes[index] {
            case UInt8(ascii: "["), UInt8(ascii: "{"):
                guard depth < 512 else { throw corrupted("Too many nested arrays or objects") }
                let isArray: Bool = bytes[index] == UInt8(ascii: "[")
                index += 1
                skipWhitespace()
                if next(is: isArray ? "]" : "}") {
                    value = isArray ? .array([]) : .object([])
                } else {
                    if depth > 0 { parents.append(open) }
                    open = Open(isArray: isArray)
                    if !isArray {
                        open.key = try key()
                        open.keys.insert(open.key)
                    }
                    depth += 1
                    continue
                }
            case UInt8(ascii: "\""): value = .string(try string())
            case UInt8(ascii: "t"): value = try literal("true", .bool(true))
            case UInt8(ascii: "f"): value = try literal("false", .bool(false))
            case UInt8(ascii: "n"): value = try literal("null", .null)
            case UInt8(ascii: "-"), UInt8(ascii: "0")...UInt8(ascii: "9"): value = try number()
            default: throw corrupted("Unexpected character")
            }
            // Hand the value to the innermost open container, closing each one that ends with it.
            closing: while true {
                skipWhitespace()
                guard depth > 0 else {
                    guard index == bytes.count else { throw corrupted("Unexpected text after the JSON value") }
                    return value
                }
                if open.isArray {
                    open.elements.append(value)
                    if next(is: ",") { break closing }
                    guard next(is: "]") else { throw corrupted("Expected ',' or ']'") }
                    value = .array(open.elements)
                } else {
                    open.pairs.append((key: open.key, value: value))
                    if next(is: ",") {
                        skipWhitespace()
                        open.key = try key()
                        guard open.keys.insert(open.key).inserted else { throw corrupted("The key \"\(open.key)\" appears twice") }
                        break closing
                    }
                    guard next(is: "}") else { throw corrupted("Expected ',' or '}'") }
                    value = .object(open.pairs)
                }
                depth -= 1
                if depth > 0 { open = parents.removeLast() }
            }
        }
    }

    /// An object's key and the colon after it.
    private mutating func key() throws(DecodingError) -> String {
        guard index < bytes.count, bytes[index] == UInt8(ascii: "\"") else { throw corrupted("Expected a key") }
        let key: String = try string()
        skipWhitespace()
        guard next(is: ":") else { throw corrupted("Expected ':'") }
        return key
    }

    /// The string starting at the quote at `index`. Text without escapes is checked as UTF-8 and taken whole.
    private mutating func string() throws(DecodingError) -> String {
        index += 1
        let start: Int = index
        while index < bytes.count {
            let byte: UInt8 = bytes[index]
            if byte == UInt8(ascii: "\"") {
                guard let text = String(validating: bytes[start..<index], as: UTF8.self) else { throw corrupted("Invalid UTF-8") }
                index += 1
                return text
            }
            if byte == UInt8(ascii: "\\") { break }
            guard byte >= 0x20 else { throw corrupted("Unescaped control character in a string") }
            index += 1
        }
        // An escape: the rest is decoded scalar by scalar.
        var text: [UInt8] = Array(bytes[start..<index])
        while index < bytes.count {
            let byte: UInt8 = bytes[index]
            index += 1
            switch byte {
            case UInt8(ascii: "\""):
                guard let string = String(validating: text, as: UTF8.self) else { throw corrupted("Invalid UTF-8") }
                return string
            case UInt8(ascii: "\\"):
                guard index < bytes.count else { break }
                let escape: UInt8 = bytes[index]
                index += 1
                switch escape {
                case UInt8(ascii: "\""), UInt8(ascii: "\\"), UInt8(ascii: "/"): text.append(escape)
                case UInt8(ascii: "b"): text.append(0x08)
                case UInt8(ascii: "f"): text.append(0x0C)
                case UInt8(ascii: "n"): text.append(0x0A)
                case UInt8(ascii: "r"): text.append(0x0D)
                case UInt8(ascii: "t"): text.append(0x09)
                case UInt8(ascii: "u"):
                    var scalar: UInt32 = try hex()
                    // A high surrogate must be followed by a low one, which together name one scalar.
                    if (0xD800...0xDBFF).contains(scalar) {
                        guard next(is: "\\"), next(is: "u") else { throw corrupted("Unpaired surrogate") }
                        let low: UInt32 = try hex()
                        guard (0xDC00...0xDFFF).contains(low) else { throw corrupted("Unpaired surrogate") }
                        scalar = 0x10000 + ((scalar - 0xD800) << 10) + (low - 0xDC00)
                    }
                    guard let unicode = Unicode.Scalar(scalar) else { throw corrupted("Unpaired surrogate") }
                    text.append(contentsOf: Character(unicode).utf8)
                default:
                    throw corrupted("Invalid escape")
                }
            default:
                guard byte >= 0x20 else { throw corrupted("Unescaped control character in a string") }
                text.append(byte)
            }
        }
        throw corrupted("Unterminated string")
    }

    /// The four hex digits after `\u`.
    private mutating func hex() throws(DecodingError) -> UInt32 {
        guard index + 4 <= bytes.count else { throw corrupted("Invalid \\u escape") }
        var value: UInt32 = 0
        for byte in bytes[index..<index + 4] {
            let digit: UInt8
            switch byte {
            case UInt8(ascii: "0")...UInt8(ascii: "9"): digit = byte - UInt8(ascii: "0")
            case UInt8(ascii: "a")...UInt8(ascii: "f"): digit = byte - UInt8(ascii: "a") + 10
            case UInt8(ascii: "A")...UInt8(ascii: "F"): digit = byte - UInt8(ascii: "A") + 10
            default: throw corrupted("Invalid \\u escape")
            }
            value = value << 4 | UInt32(digit)
        }
        index += 4
        return value
    }

    /// The number at `index`, its text normalized as `JSONDecoder` reads it through ``JSONRepresentation/init(from:)``.
    ///
    /// Whole numbers that fit `Int64` or `UInt64` and fractions already written as `Double` writes them, which is
    /// everything `JSONEncoder` writes for integers, `Double`, `Float` and `Date`, are read here. Any other text, such as
    /// `1e2`, `2.50` or a fraction past `Double`'s precision, is read by `JSONDecoder` alone, so it keeps that reading.
    private mutating func number() throws(DecodingError) -> JSONRepresentation {
        let start: Int = index
        var isInteger: Bool = true
        if bytes[index] == UInt8(ascii: "-") { index += 1 }
        if index < bytes.count, bytes[index] == UInt8(ascii: "0") {
            index += 1
        } else if skipDigits() == 0 {
            throw corrupted("Invalid number")
        }
        if index < bytes.count, bytes[index] == UInt8(ascii: ".") {
            isInteger = false
            index += 1
            guard skipDigits() > 0 else { throw corrupted("Invalid number") }
        }
        if index < bytes.count, bytes[index] == UInt8(ascii: "e") || bytes[index] == UInt8(ascii: "E") {
            isInteger = false
            index += 1
            if index < bytes.count, bytes[index] == UInt8(ascii: "+") || bytes[index] == UInt8(ascii: "-") { index += 1 }
            guard skipDigits() > 0 else { throw corrupted("Invalid number") }
        }
        // ASCII by the grammar above.
        let text: String = String(decoding: bytes[start..<index], as: UTF8.self)
        if isInteger {
            if let value = Int64(text) { return .number(String(value)) }
            if let value = UInt64(text) { return .number(String(value)) }
        } else if let value = Double(text), value.isFinite, value.rounded(.towardZero) != value, value.jsonNumberText == text {
            return .number(text)
        }
        do {
            return try JSONDecoder().decode(JSONRepresentation.self, from: Data(text.utf8))
        } catch {
            throw corrupted("Invalid number")
        }
    }

    private mutating func literal(_ word: StaticString, _ value: JSONRepresentation) throws(DecodingError) -> JSONRepresentation {
        let count: Int = word.utf8CodeUnitCount
        guard index + count <= bytes.count,
              word.withUTF8Buffer({ word in bytes[index..<index + count].elementsEqual(word) })
        else { throw corrupted("Unexpected character") }
        index += count
        return value
    }

    /// Moves past `byte` and returns `true` when it is next.
    private mutating func next(is byte: Unicode.Scalar) -> Bool {
        guard index < bytes.count, bytes[index] == UInt8(ascii: byte) else { return false }
        index += 1
        return true
    }

    private mutating func skipWhitespace() {
        while index < bytes.count {
            switch bytes[index] {
            case UInt8(ascii: " "), UInt8(ascii: "\t"), UInt8(ascii: "\n"), UInt8(ascii: "\r"): index += 1
            default: return
            }
        }
    }

    private mutating func skipDigits() -> Int {
        let start: Int = index
        while index < bytes.count, (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(bytes[index]) { index += 1 }
        return index - start
    }

    private func corrupted(_ message: String) -> DecodingError {
        .dataCorrupted(.init(codingPath: [], debugDescription: "\(message) at byte \(index)."))
    }
}
