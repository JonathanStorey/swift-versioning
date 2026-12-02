import Foundation
import Synchronization

extension UUID {
    public enum TimestampError: Error, Hashable, Sendable {
        /// The date is before 1970 or after the 48-bit millisecond field runs out (year 10889).
        case outOfRange
        /// The date has precision finer than 2⁻²³ seconds, which only happens before 2018.
        case notLosslesslyRepresentable
    }

    /// Creates a time-ordered UUID v7 that stores `date` exactly.
    ///
    /// The 122 payload bits are laid out as:
    /// - 48 bits: Unix milliseconds since 1970, as RFC 9562 requires.
    /// - 14 bits: the index of the `Date`'s exact 2⁻²³ s tick within that millisecond.
    /// - 60 bits: random.
    ///
    /// UUIDs keep their creation order: when a date would repeat or fall inside the previous
    /// UUID's timestamp, it advances by one step of `Date`'s own precision (2⁻²³ s, about
    /// 119 ns, for dates from 2018 to 2035). Otherwise `Date(_:)` returns the identical
    /// `Date` for any date from 2018 onward.
    public static func timestamp(_ date: Date = .now) throws(TimestampError) -> UUID {
        try TimestampGenerator.shared.next(date)
    }

    /// A time-ordered UUID v7 for the current moment.
    ///
    /// Same layout and ordering as `timestamp(_:)`, without throwing. If the system clock
    /// reads a date that cannot be stored exactly (before 2018, or before 1970), the UUID
    /// stores the nearest representable date instead.
    public static var timestamp: UUID {
        let now = Date.now
        if let id = try? TimestampGenerator.shared.next(now) {
            return id
        }
        // A representable date in range cannot fail.
        return try! TimestampGenerator.shared.next(representableDate(near: now))
    }

    /// The nearest date at or before `date` that `timestamp(_:)` stores exactly, clamped to
    /// the 48-bit millisecond range.
    static func representableDate(near date: Date) -> Date {
        let earliest = -Double(referenceOffsetSeconds)
        let latest = Double(maxMilliseconds) / 1000 - Double(referenceOffsetSeconds) - 1
        let interval = min(max(date.timeIntervalSinceReferenceDate, earliest), latest)
        return Date(timeIntervalSinceReferenceDate: (interval * 0x1p23).rounded(.down) * 0x1p-23)
    }
}

// MARK: - Generator

/// Remembers recent timestamps so that UUIDs keep their creation order.
///
/// A date at or after a remembered input but not after the timestamp stored for it is a tie:
/// it is stored as that stored date advanced by one step of `Date`'s precision. Two runs are
/// remembered: the latest timestamp ever stored, and the most recent call.
///
/// A date before the latest input (a clock step backward, or an earlier explicit date) is
/// stored at its true time, and repeats of it advance from one another. The latest run is
/// kept, so a later date, or an earlier run that catches up, still advances past every UUID
/// made before it.
final class TimestampGenerator: Sendable {
    static let shared = TimestampGenerator()

    private struct Run: Sendable {
        /// The timestamp of the date that was passed in.
        var input: UInt64
        /// The date that was stored, which is later than the input after a tie.
        var stored: Double
        var timestamp: UInt64

        /// Whether `timestamp` falls inside this run, from its input through its stored timestamp.
        func contains(_ timestamp: UInt64) -> Bool {
            timestamp >= input && timestamp <= self.timestamp
        }

        /// The date and timestamp one step past this run's stored date.
        func advanced() throws(UUID.TimestampError) -> (stored: Double, timestamp: UInt64) {
            // One step is the spacing of `Double` values, but never finer than one tick.
            let stored = stored + max(stored.ulp, 0x1p-23)
            return (stored, try UUID.timestampField(for: Date(timeIntervalSinceReferenceDate: stored)))
        }
    }

    private struct Runs: Sendable {
        var latest: Run?
        var recent: Run?
    }

    private let runs = Mutex(Runs())

    func next(_ date: Date = .now) throws(UUID.TimestampError) -> UUID {
        let input = try UUID.timestampField(for: date)
        let timestamp = try runs.withLock { (runs) throws(UUID.TimestampError) -> UInt64 in
            var next = (stored: date.timeIntervalSinceReferenceDate, timestamp: input)
            if let recent = runs.recent, recent.contains(next.timestamp) {
                next = try recent.advanced()
            }
            if let latest = runs.latest, latest.contains(next.timestamp) {
                next = try latest.advanced()
            }
            let run = Run(input: input, stored: next.stored, timestamp: next.timestamp)
            runs.recent = run
            if runs.latest.map({ run.timestamp > $0.timestamp }) ?? true {
                runs.latest = run
            }
            return run.timestamp
        }
        return UUID(timestamp: timestamp)
    }
}

// MARK: - Layout

extension UUID {
    /// Seconds between 1970-01-01 and 2001-01-01, the `Date` reference date.
    static let referenceOffsetSeconds: Int64 = 978_307_200
    static let maxMilliseconds: UInt64 = 1 << 48 - 1

    /// One tick is 2⁻²³ seconds, the spacing of `Double` values for dates between 2018 and 2035.
    static let ticksPerSecondShift = 23
    static let referenceOffsetTicks = Int128(referenceOffsetSeconds) << ticksPerSecondShift

    static let millisecondBits = 48
    static let tickIndexBits = 14
    static let timestampBits = millisecondBits + tickIndexBits
    /// Bits of a UUID that are neither version nor variant.
    static let payloadBits = 122

    /// A value with the low `bits` bits set.
    static func mask(_ bits: Int) -> UInt128 {
        (1 << bits) - 1
    }

    /// The first tick at or after the start of the given Unix millisecond.
    static func firstTick(ofMillisecond milliseconds: Int128) -> Int128 {
        ((milliseconds << ticksPerSecondShift) + 999) / 1000
    }

    /// The 62-bit timestamp for `date`: Unix milliseconds, then the tick index within that millisecond.
    static func timestampField(for date: Date) throws(TimestampError) -> UInt64 {
        // Work from the reference date in integers. `timeIntervalSince1970` adds the offset
        // in floating point and loses the lowest bit for current dates.
        let interval = date.timeIntervalSinceReferenceDate
        guard interval.isFinite else { throw .outOfRange }
        guard let referenceTicks = Int128(exactly: interval * 0x1p23) else {
            throw .notLosslesslyRepresentable
        }

        let unixTicks = referenceTicks + referenceOffsetTicks
        guard unixTicks >= 0 else { throw .outOfRange }
        let milliseconds = (unixTicks * 1000) >> ticksPerSecondShift
        guard milliseconds <= Int128(maxMilliseconds) else { throw .outOfRange }

        // At most ⌈2²³ / 1000⌉ = 8389 ticks fall in one millisecond, which fits in 14 bits.
        let tickIndex = unixTicks - firstTick(ofMillisecond: milliseconds)
        return UInt64(milliseconds) << tickIndexBits | UInt64(tickIndex)
    }

    /// The 122 payload bits with the version and variant removed.
    var payload: UInt128? {
        let value = withUnsafeBytes(of: uuid) { $0.reduce(UInt128(0)) { $0 << 8 | UInt128($1) } }
        let version: UInt128 = value >> 76 & 0xF
        let variant: UInt128 = value >> 62 & 0b11
        guard version == 7, variant == 0b10 else { return nil }

        let high: UInt128 = value >> 80
        let middle: UInt128 = value >> 64 & 0xFFF
        let low: UInt128 = value & Self.mask(62)
        return high << 74 | middle << 62 | low
    }

    /// Lays out the payload as timestamp and random bits, and inserts the version and variant.
    init(timestamp: UInt64) {
        var generator = SystemRandomNumberGenerator()
        let randomBits = Self.payloadBits - Self.timestampBits
        let random = UInt128(generator.next() as UInt64) & Self.mask(randomBits)
        let payload: UInt128 = UInt128(timestamp) << randomBits | random

        let high: UInt128 = payload >> 74
        let middle: UInt128 = payload >> 62 & 0xFFF
        let low: UInt128 = payload & Self.mask(62)
        let value: UInt128 = high << 80 | 0x7 << 76 | middle << 64 | 0b10 << 62 | low
        let byte = { (index: Int) in UInt8(truncatingIfNeeded: value >> (120 - 8 * index)) }
        self.init(uuid: (
            byte(0), byte(1), byte(2), byte(3), byte(4), byte(5), byte(6), byte(7),
            byte(8), byte(9), byte(10), byte(11), byte(12), byte(13), byte(14), byte(15)
        ))
    }
}
