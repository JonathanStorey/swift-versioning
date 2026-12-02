import Foundation
import Testing
@testable import Versioning

/// The streaming SHA-256 behind every checksum, against the FIPS 180-4 examples.
@Suite struct SHA256Tests {
    private func hex(_ bytes: [UInt8]) -> String {
        bytes.map { String(format: "%02x", $0) }.joined()
    }

    private func digest(_ bytes: [UInt8], chunk: Int) -> [UInt8] {
        var stream = SHA256Stream()
        var offset = 0
        while offset < bytes.count {
            let end = min(offset + chunk, bytes.count)
            bytes[offset..<end].withUnsafeBytes { stream.update($0) }
            offset = end
        }
        return stream.finalize()
    }

    @Test(arguments: [
        ("", "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"),
        ("abc", "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"),
        ("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq", "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1"),
    ])
    func matchesTheStandardExamples(_ text: String, _ expected: String) {
        #expect(hex(digest(Array(text.utf8), chunk: .max)) == expected)
    }

    @Test func aMillionBytes() {
        #expect(hex(digest(Array(repeating: UInt8(ascii: "a"), count: 1_000_000), chunk: 4_096)) == "cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0")
    }

    @Test(arguments: [1, 7, 55, 56, 63, 64, 65, 200])
    func anyChunkingGivesTheSameDigest(chunk: Int) {
        let bytes = (0..<768).map { UInt8(truncatingIfNeeded: $0) }
        #expect(hex(digest(bytes, chunk: chunk)) == "f3a25aa93aa2fbba28d79260535bbd6a5eb0fc1c24a8b0f04e12b484c1dfe363")
    }

    @Test func aFileChecksumIsItsPlainSHA256() {
        let bytes = Data("abc".utf8)
        #expect(bytes.checksum(using: Digester(encoding: .bytes)).description == "ba7816bf8f01cfea414140de5dae2223")
        #expect(bytes.checksum() != bytes.checksum(using: Digester(encoding: .bytes)), "The typed encoding adds a CBOR head.")
    }
}
