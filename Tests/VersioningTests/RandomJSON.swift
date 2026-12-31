@testable import Versioning

/// A small seeded generator, so randomized tests repeat exactly.
struct SplitMix64: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

extension JSONRepresentation {
    static let randomKeys = ["a", "b", "c", "d", "0"]

    /// Small scalars repeat often, which exercises moves and pairing.
    static func random(depth: Int, using generator: inout SplitMix64) -> JSONRepresentation {
        switch Int.random(in: 0..<(depth > 0 ? 7 : 4), using: &generator) {
        case 0: return .null
        case 1: return .bool(Bool.random(using: &generator))
        case 2: return .number(String(Int.random(in: 0..<4, using: &generator)))
        case 3: return .string(["x", "y", "z"].randomElement(using: &generator)!)
        case 4, 5:
            let count = Int.random(in: 0..<5, using: &generator)
            return .array((0..<count).map { _ in random(depth: depth - 1, using: &generator) })
        default:
            let chosen = randomKeys.filter { _ in Bool.random(using: &generator) }.shuffled(using: &generator)
            return .object(chosen.map { (key: $0, value: random(depth: depth - 1, using: &generator)) })
        }
    }

    /// A few random edits somewhere in the value.
    func mutated(using generator: inout SplitMix64) -> JSONRepresentation {
        switch self {
        case .array(var elements):
            for _ in 0..<Int.random(in: 1...3, using: &generator) {
                switch Int.random(in: 0..<4, using: &generator) {
                case 0: elements.insert(.random(depth: 1, using: &generator), at: Int.random(in: 0...elements.count, using: &generator))
                case 1 where !elements.isEmpty: elements.remove(at: Int.random(in: 0..<elements.count, using: &generator))
                case 2 where !elements.isEmpty:
                    let index = Int.random(in: 0..<elements.count, using: &generator)
                    elements[index] = elements[index].mutated(using: &generator)
                case 3 where elements.count > 1: elements.swapAt(0, elements.count - 1)
                default: break
                }
            }
            return .array(elements)
        case .object(var pairs):
            if !pairs.isEmpty, Bool.random(using: &generator) {
                let index = Int.random(in: 0..<pairs.count, using: &generator)
                pairs[index].value = pairs[index].value.mutated(using: &generator)
            } else if let key = Self.randomKeys.first(where: { key in !pairs.contains { $0.key == key } }) {
                pairs.append((key: key, value: .random(depth: 1, using: &generator)))
            } else {
                pairs.removeFirst()
            }
            return .object(pairs)
        default:
            return .random(depth: 1, using: &generator)
        }
    }
}

/// Keys, texts and numbers that are easy to get wrong: what JSON Pointer and JSONPath escape, marks that join the
/// character before them, digits that read as an index, and numbers that a `Double` does not hold.
/// `JSONEncoder` itself rounds a number of more than 38 digits.
private let trickyTexts: [String] = [
    "", "a", "b", "0", "01", "-", "-1", "~", "/", "~1", "a/b", "~\u{301}", "/\u{301}x", "\u{301}", "é", "'", "\\", "\"", "\n", "\u{0}", "\u{7F}",
    "\u{2028}", "👩‍👩‍👧", "\r\n", "Index 0", "*", "٣", "op", "$anchor",
]
private let trickyNumbers: [String] = [
    "0", "-0", "1", "1.0", "1e0", "10E-1", "-1", "0.1", "1e2", "100", "9223372036854775808", "18446744073709551616", "1e300", "1.5e-7",
    "3.1415926535897932384626433832795028841",
]

extension JSONRepresentation {
    static func tricky(depth: Int, using generator: inout SplitMix64) -> JSONRepresentation {
        switch Int.random(in: 0..<(depth > 0 ? 8 : 4), using: &generator) {
        case 0: return .null
        case 1: return .bool(Bool.random(using: &generator))
        case 2: return .number(trickyNumbers.randomElement(using: &generator)!)
        case 3: return .string(trickyTexts.randomElement(using: &generator)!)
        case 4, 5:
            let count = Int.random(in: 0..<5, using: &generator)
            return .array((0..<count).map { _ in tricky(depth: depth - 1, using: &generator) })
        default:
            let keys = trickyTexts.shuffled(using: &generator).prefix(Int.random(in: 0..<5, using: &generator))
            return .object(keys.map { (key: $0, value: tricky(depth: depth - 1, using: &generator)) })
        }
    }

    /// This value with an element or a key added, removed, moved or edited somewhere inside it.
    func trickilyEdited(using generator: inout SplitMix64) -> JSONRepresentation {
        guard Int.random(in: 0..<6, using: &generator) > 0 else { return .tricky(depth: 2, using: &generator) }
        switch self {
        case .array(var elements):
            for _ in 0..<Int.random(in: 1...3, using: &generator) {
                let index = elements.indices.randomElement(using: &generator)
                switch (Int.random(in: 0..<4, using: &generator), index) {
                case (0, let index?): elements.remove(at: index)
                case (1, let index?): elements[index] = elements[index].trickilyEdited(using: &generator)
                case (2, _): elements.shuffle(using: &generator)
                default: elements.insert(.tricky(depth: 1, using: &generator), at: index ?? 0)
                }
            }
            return .array(elements)
        case .object(var pairs):
            let index = pairs.indices.randomElement(using: &generator)
            switch (Int.random(in: 0..<3, using: &generator), index) {
            case (0, let index?): pairs.remove(at: index)
            case (1, let index?): pairs[index].value = pairs[index].value.trickilyEdited(using: &generator)
            default:
                let key = trickyTexts.randomElement(using: &generator)!
                if !pairs.contains(where: { $0.key == key }) { pairs.append((key: key, value: .tricky(depth: 1, using: &generator))) }
            }
            return .object(pairs)
        default:
            return .tricky(depth: 1, using: &generator)
        }
    }
}
