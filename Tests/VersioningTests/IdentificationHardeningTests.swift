import Foundation
import Testing
@testable import Versioning

/// Large inputs, slices, files and copies for checksums, and clock trouble for timestamps.
@Suite struct ChecksumHardeningTests {
    /// 1,000,003 bytes that never repeat on a block boundary.
    private let pattern = Data((0..<1_000_003).map { UInt8($0 * 31 % 251) })
    private let plain = Digester(encoding: .bytes)

    // Reference values: hashlib.sha256(data).digest()[:16], and the same with the CBOR head 0x5A + 4-byte length.

    @Test func fiftyMegabytes() {
        let data = Data(repeating: 0xAB, count: 50_000_000)
        #expect(data.checksum(using: plain).description == "78ecd2ce521c28045b2d8079830151fd")
        #expect(data.checksum().description == "51e9870432b26a53e8941871b242f4a5")
    }

    @Test func aMegabyteThatCrossesEveryBlockOffset() {
        #expect(pattern.checksum(using: plain).description == "9ad03bf4a3f21a97a2e51de9114cb7e9")
        #expect(pattern.checksum().description == "72bdc6148315c409b2594cd843ac736c")
        #expect(Array(pattern).checksum() == pattern.checksum(), "[UInt8] is a byte string, the same as Data.")
    }

    @Test func piecesCombinePlainlyAsTheWhole() {
        var digester = plain
        var offset = pattern.startIndex
        for size in [1, 63, 64, 65, 4_096, 100_000] + Array(repeating: 200_000, count: 5) {
            let end = min(offset + size, pattern.endIndex)
            digester.combine(pattern[offset..<end])
            offset = end
        }
        digester.combine(pattern[offset...])
        #expect(digester.finalize() == pattern.checksum(using: plain))
    }

    @Test func aSliceIsItsBytes() {
        let slice = pattern[1_000..<70_000]
        #expect(slice.startIndex == 1_000)
        #expect(slice.checksum() == Data(slice).checksum())
        #expect(slice.checksum(using: plain) == Data(slice).checksum(using: plain))
    }

    @Test func aMappedFileIsItsBytes() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try pattern.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let mapped = try Data(contentsOf: url, options: .alwaysMapped)
        #expect(mapped.checksum(using: plain).description == "9ad03bf4a3f21a97a2e51de9114cb7e9")
    }

    @Test func aCopyContinuesIndependently() {
        var first = Digester()
        first.combine("shared")
        var second = first
        second.combine("more")
        let continued = second.finalize()
        #expect(first.finalize() == "shared".checksum())
        var both = Digester()
        both.combine("shared")
        both.combine("more")
        #expect(continued == both.finalize())
        #expect(continued != "shared".checksum())
    }

    @Test func aDictionaryDoesNotDisturbWhatCameBefore() {
        var digester = Digester()
        digester.combine(pattern)
        digester.combine(["b": 1, "a": 2])
        // The map written by hand: its head, then each key and value in canonical order.
        var expected = Digester()
        expected.combine(pattern)
        expected.appendHead(.map, 2)
        expected.combine("a")
        expected.combine(2)
        expected.combine("b")
        expected.combine(1)
        #expect(digester.finalize() == expected.finalize())
    }

    @Test func emptyValuesStillDiffer() {
        #expect(Data().checksum(using: plain).description == "e3b0c44298fc1c149afbf4c8996fb924")
        #expect(Data().checksum() != "".checksum(), "A byte string and a text string differ when typed.")
        #expect(Data().checksum(using: plain) == "".checksum(using: plain), "Plain bytes carry no type.")
        #expect([Int]().checksum() != [String: Int]().checksum())
    }

    @Test func checksumsSurviveHexInEitherCase() throws {
        for checksum in [Checksum(rawValue: 0), Checksum(rawValue: .max), pattern.checksum()] {
            let data = try JSONEncoder().encode(checksum)
            #expect(try JSONDecoder().decode(Checksum.self, from: data) == checksum)
            #expect(checksum.description.count == 32)
        }
        for invalid in ["", "0", String(repeating: "0", count: 31), String(repeating: "0", count: 33), "0x" + String(repeating: "0", count: 30)] {
            #expect(throws: DecodingError.self) { try JSONDecoder().decode(Checksum.self, from: Data("\"\(invalid)\"".utf8)) }
        }
    }
}

@Suite struct TimestampHardeningTests {
    private let tick = 0x1p-23

    @Test func repeatsAfterAStepBackwardStayInOrder() throws {
        let generator = TimestampGenerator()
        _ = try generator.next(sampleDate)
        let earlier = sampleDate.addingTimeInterval(-1)
        let ids = try (0..<1_000).map { _ in try generator.next(earlier) }
        #expect(ids == ids.sorted { $0.uuidString < $1.uuidString }, "Repeats of an earlier date advance from one another.")
        #expect(Date(ids[0]) == earlier)
        #expect(Date(ids[999]) == earlier.addingTimeInterval(999 * tick))
    }

    @Test func anEarlierRunThatCatchesUpJumpsPastTheLatest() throws {
        let generator = TimestampGenerator()
        let latest = try generator.next(sampleDate)
        let earlier = sampleDate.addingTimeInterval(-tick)
        let first = try generator.next(earlier)
        let second = try generator.next(earlier)
        #expect(Date(first) == earlier)
        #expect(Date(second) == sampleDate.addingTimeInterval(tick), "It would land on the latest UUID's timestamp, so it moves past it.")
        #expect(latest.uuidString < second.uuidString)
    }

    @Test func interleavedEarlierDatesNeverReorderTheLatestRun() throws {
        let generator = TimestampGenerator()
        var latest: [UUID] = []
        for index in 0..<10_000 {
            latest.append(try generator.next(sampleDate))
            _ = try generator.next(sampleDate.addingTimeInterval(-Double(index % 7 + 1)))
        }
        #expect(latest == latest.sorted { $0.uuidString < $1.uuidString })
        #expect(Set(latest.map { Date($0) }).count == latest.count, "Every UUID in the run has its own timestamp.")
    }

    @Test func aRunCrossesMillisecondsInOrder() throws {
        let generator = TimestampGenerator()
        // About 8,389 ticks fit in a millisecond, so this run spans three of them.
        let ids = try (0..<20_000).map { _ in try generator.next(sampleDate) }
        #expect(ids == ids.sorted { $0.uuidString < $1.uuidString })
        let dates = ids.compactMap { Date($0) }
        #expect(dates.count == ids.count)
        #expect(dates.last == sampleDate.addingTimeInterval(19_999 * tick))
    }

    @Test func concurrentCallsWithMixedDatesStayUnique() async throws {
        let generator = TimestampGenerator()
        let ids = try await withThrowingTaskGroup(of: [UUID].self) { group in
            for task in 0..<8 {
                group.addTask {
                    try (0..<5_000).map { index in
                        try generator.next(index % 3 == 0 ? sampleDate.addingTimeInterval(-Double(task)) : sampleDate)
                    }
                }
            }
            return try await group.reduce(into: []) { $0 += $1 }
        }
        #expect(Set(ids).count == ids.count)
    }

    @Test func outOfRangeDatesThrowWithoutDisturbingTheRun() throws {
        let generator = TimestampGenerator()
        let first = try generator.next(sampleDate)
        #expect(throws: UUID.TimestampError.outOfRange) { try generator.next(Date(timeIntervalSince1970: -1)) }
        #expect(throws: UUID.TimestampError.outOfRange) { try generator.next(Date(timeIntervalSinceReferenceDate: 1e16)) }
        #expect(throws: UUID.TimestampError.outOfRange) { try generator.next(Date(timeIntervalSinceReferenceDate: .infinity)) }
        let second = try generator.next(sampleDate)
        #expect(Date(second) == sampleDate.addingTimeInterval(tick))
        #expect(first.uuidString < second.uuidString)
    }

    @Test func timestampErrorsAreHashableAndSendable() {
        let errors: Set<UUID.TimestampError> = [.outOfRange, .notLosslesslyRepresentable, .outOfRange]
        #expect(errors.count == 2)
    }
}
