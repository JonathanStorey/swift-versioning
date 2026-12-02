import Foundation

/// Feeds values into a `Checksum`, the way `Hasher` feeds a hash value.
///
/// `combine` appends each value's encoding to a byte stream and `finalize()` hashes it, like
/// Python's `h = hashlib.sha256()`, `h.update(...)`, `h.digest()[:16]`. The encoding decides
/// which bytes a value contributes.
public struct Digester: Sendable {
    /// How values are turned into bytes.
    public enum Encoding: Sendable {
        /// Deterministic CBOR (RFC 8949 Section 4.2), one data item per `combine`.
        ///
        /// Every value carries its type and length, so `"5"` differs from `5` and
        /// `["ab", "c"]` from `["a", "bc"]`. Numbers are encoded by value, not width, so
        /// `Int32(5)` equals `Int(5)` and `Float(1.5)` equals `1.5`. In Python:
        /// `b"".join(cbor2.dumps(v, canonical=True, datetime_as_timestamp=True) for v in values)`.
        case typed
        /// Each value's plain bytes, appended without separators, so `"ab"` then `"c"` equals
        /// `"abc"`. Use it to match a checksum of raw bytes computed elsewhere, such as Python's
        /// `hashlib.sha256(s.encode()).digest()[:16]`.
        case bytes
    }

    /// How strings are turned into bytes. Text is always UTF-8.
    public enum StringDigestingStrategy: Sendable {
        /// The UTF-8 bytes exactly as given, like Python's `s.encode()`. Swift's `==` treats
        /// precomposed "é" and decomposed "e" + "◌́" as equal, but their checksums differ.
        case verbatim
        /// The UTF-8 bytes of the NFC form, like `unicodedata.normalize("NFC", s).encode()`, so
        /// strings that Swift's `==` treats as equal have equal checksums.
        case normalized
    }

    /// How dates are turned into bytes, named after `JSONEncoder.DateEncodingStrategy`.
    public enum DateDigestingStrategy: Sendable {
        /// Date's own representation, the `Double` seconds since 2001-01-01, so every
        /// distinct `Date` has a distinct checksum. The default. Typed: a CBOR float, like
        /// `cbor2.dumps(t)`. Bytes: `struct.pack(">d", t)`.
        case deferredToDate
        /// The `Double` seconds since 1970. Converting from 2001 can merge dates less than one
        /// `Double` step apart. Typed: CBOR tag 1 around a float, like
        /// `cbor2.dumps(cbor2.CBORTag(1, t))`. Bytes: `struct.pack(">d", t)`.
        case secondsSince1970
        /// Rounded to the nearest millisecond. Typed: as `.microsecondsSince1970`. Bytes: the
        /// milliseconds since 1970 as 8 big-endian bytes.
        case millisecondsSince1970
        /// Rounded to the nearest microsecond, the precision of Python's `datetime`. Use it when
        /// dates pass through Python as `datetime` values.
        ///
        /// Typed: CBOR tag 1 around the seconds since 1970, an integer when whole and otherwise
        /// a float, like `cbor2.dumps(dt, canonical=True, datetime_as_timestamp=True)` for a
        /// UTC-aware `dt`. Bytes: the microseconds since 1970 as 8 big-endian bytes, like
        /// `((dt - epoch) // timedelta(microseconds=1)).to_bytes(8, "big", signed=True)`.
        case microsecondsSince1970
        /// An RFC 3339 string in UTC, rounded to the nearest microsecond, with six fractional
        /// digits only when the fraction is not zero: `2026-10-26T15:00:00.250000Z`.
        ///
        /// Typed: CBOR tag 0 around the string, which is how `cbor2.dumps(dt, canonical=True)`
        /// encodes a UTC-aware `dt` by default. Bytes: the UTF-8 string, like
        /// `dt.isoformat().replace("+00:00", "Z").encode()`.
        case iso8601
        /// Digests each date with the closure.
        ///
        /// The closure must combine something derived from the date, such as a string or a
        /// number. Combining the date itself calls the closure again without end.
        case custom(@Sendable (Date, inout Digester) -> Void)
    }

    /// How values combined into this digester are turned into bytes.
    public let encoding: Encoding

    /// How strings combined into this digester are turned into bytes.
    public let stringDigestingStrategy: StringDigestingStrategy

    /// How dates combined into this digester are turned into bytes.
    public let dateDigestingStrategy: DateDigestingStrategy

    /// The hash of every byte combined so far.
    private var hash = SHA256Stream()

    /// The bytes combined so far, kept instead of hashed while ``encoded(_:)`` collects one value's encoding.
    private var collected: [UInt8]?

    /// Creates an empty digester.
    public init(
        encoding: Encoding = .typed,
        stringDigestingStrategy: StringDigestingStrategy = .verbatim,
        dateDigestingStrategy: DateDigestingStrategy = .deferredToDate
    ) {
        self.encoding = encoding
        self.stringDigestingStrategy = stringDigestingStrategy
        self.dateDigestingStrategy = dateDigestingStrategy
    }

    /// Adds `value` to the digester.
    public mutating func combine(_ value: some Digestible) {
        value.digest(into: &self)
    }

    /// Appends a byte string: a CBOR byte string when typed, like Python's `cbor2.dumps(b)`, or
    /// the bytes themselves, like `h.update(b)`.
    mutating func appendByteString(_ bytes: some Collection<UInt8>) {
        if encoding == .typed {
            appendHead(.byteString, UInt64(bytes.count))
        }
        append(bytes)
    }

    /// Returns the checksum of everything combined so far.
    public consuming func finalize() -> Checksum {
        Checksum(sha256: hash.finalize())
    }

    /// The bytes `value` contributes on its own, with this digester's settings.
    func encoded(_ value: some Digestible) -> [UInt8] {
        var digester = self
        digester.collected = []
        digester.combine(value)
        return digester.collected ?? []
    }

    /// Appends bytes exactly as given, whatever the encoding.
    mutating func append(_ bytes: some Sequence<UInt8>) {
        if collected != nil {
            collected?.append(contentsOf: bytes)
        } else if bytes.withContiguousStorageIfAvailable({ hash.update(UnsafeRawBufferPointer($0)) }) == nil {
            Array(bytes).withUnsafeBytes { hash.update($0) }
        }
    }
}
