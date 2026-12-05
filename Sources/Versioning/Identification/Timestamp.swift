import Foundation

/// A moment stored as a time-ordered version 7 UUID, which keeps its `Date`
/// exactly.
///
/// ```swift
/// struct Edit: Codable {
///     var timestamp = Timestamp()
/// }
/// ```
///
/// Timestamps made in one process keep their creation order, even when the
/// clock repeats a reading or steps backward, so sorting them sorts by when
/// they were made. A timestamp encodes as its UUID's text, and decoding
/// rejects any UUID that is not one.
public struct Timestamp: RawRepresentable, Hashable, Comparable, Codable, Sendable {
    /// Why a date cannot be stored.
    public enum Error: Swift.Error, Hashable, Sendable {
        /// The date is before 1970 or after the 48-bit millisecond field runs out (year 10889).
        case outOfRange
        /// The date has precision finer than 2⁻²³ seconds, which only happens before 2018.
        case notLosslesslyRepresentable
    }

    /// The version 7 UUID that stores the moment.
    public let rawValue: UUID

    /// The timestamp `rawValue` holds, or `nil` when it is not a version 7
    /// UUID whose bits name a valid moment.
    public init?(rawValue: UUID) {
        guard Date(rawValue) != nil else { return nil }
        self.rawValue = rawValue
    }

    /// The current moment. A clock reading that cannot be stored exactly,
    /// before 2018 or before 1970, stores the nearest moment that can.
    public init() {
        rawValue = .timestamp
    }

    /// `date`, stored exactly. Repeating a date, or one inside the previous
    /// timestamp, advances it by one step of `Date`'s own precision (about
    /// 119 ns from 2018 to 2035) to keep creation order.
    public init(_ date: Date) throws(Error) {
        rawValue = try .timestamp(date)
    }

    /// The moment this timestamp stores.
    public var date: Date {
        Date(rawValue)!  // `init?(rawValue:)` checked it.
    }

    /// Whether `lhs` was made first. A UUID's bytes start with its time, so
    /// this compares them in order.
    public static func < (lhs: Timestamp, rhs: Timestamp) -> Bool {
        withUnsafeBytes(of: lhs.rawValue.uuid) { lhs in
            withUnsafeBytes(of: rhs.rawValue.uuid) { rhs in
                lhs.lexicographicallyPrecedes(rhs)
            }
        }
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        let uuid = try container.decode(UUID.self)
        guard let timestamp = Timestamp(rawValue: uuid) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "\(uuid) is not a version 7 UUID that holds a timestamp.")
        }
        self = timestamp
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

/// A timestamp's schema says it holds a version 7 UUID, which `format: uuid`
/// alone does not: `{"type": "string", "format": "uuid", "x-uuid-version": "7"}`.
extension Timestamp: JSONAnnotatable {
    public static var annotations: Set<JSONAnnotation> { [.keyword("uuid-version", values: ["7"])] }
}
