public import Foundation

/// A condition on a JSON value, made of comparisons between a property's
/// path and a constant, such as `@.name == "A" && @.rank > 2`.
///
/// Translate a Foundation `Predicate` with ``init(_:)``, then walk its cases
/// to run the same condition in a query language, such as SQLite's JSON
/// functions. The filter only describes the comparisons. How values compare
/// is up to the language that runs it. Its `description` reads like an
/// RFC 9535 filter.
public indirect enum JSONFilter: Hashable, Sendable {
    /// The value at `path` compared with `value`. A missing value reads as `null`.
    case comparison(JSONRepresentation.Path, Operator, JSONRepresentation)
    /// Both conditions.
    case and(JSONFilter, JSONFilter)
    /// Either condition.
    case or(JSONFilter, JSONFilter)
    /// The opposite condition.
    case not(JSONFilter)
    /// Always `true` or always `false`.
    case constant(Bool)

    /// How a comparison relates the value at its path to its constant.
    public enum Operator: String, Hashable, Sendable {
        case equal = "=="
        case notEqual = "!="
        case less = "<"
        case lessOrEqual = "<="
        case greater = ">"
        case greaterOrEqual = ">="
    }
}

extension JSONFilter {
    /// `predicate` as a filter on `Root`'s JSON, or `nil` when it uses
    /// anything other than `==`, `!=`, `<`, `<=`, `>`, `>=`, `&&`, `||`, `!`,
    /// stored properties, constants and a constant list's `contains`, or
    /// compares two properties. A stored `Bool` on its own reads as `== true`,
    /// and `ids.contains($0.id)` as an `||` of `==`, `false` when `ids` is empty.
    /// A computed property gives `nil` unless it returns a stored value
    /// unchanged, so the filter is never a different condition.
    ///
    /// ```swift
    /// JSONFilter(#Predicate<Note> { $0.title == "A" && $0.rank > 2 })   // (@.name == "A" && @.rank > 2)
    /// ```
    ///
    /// Each key path becomes a path with `JSONRepresentation.Path(keyPath:)`,
    /// so custom `CodingKeys` are respected.
    public init?<Root: Decodable>(_ predicate: Predicate<Root>) {
        guard let filter = (predicate.expression as? any FilterExpression)?.filter(for: Root.self) else { return nil }
        self = filter
    }
}

extension JSONFilter: CustomStringConvertible {
    public var description: String {
        switch self {
        case let .comparison(path, op, constant): "@" + path.description.dropFirst() + " \(op.rawValue) \(constant)"
        case let .and(lhs, rhs): "(\(lhs) && \(rhs))"
        case let .or(lhs, rhs): "(\(lhs) || \(rhs))"
        case let .not(filter):
            if case .comparison = filter { "!(\(filter))" } else { "!\(filter)" }
        case let .constant(result): result ? "true" : "false"
        }
    }
}

private extension JSONFilter.Operator {
    /// The operator with its sides swapped, so `1 < x` reads as `x > 1`.
    var swapped: Self {
        switch self {
        case .less: .greater
        case .lessOrEqual: .greaterOrEqual
        case .greater: .less
        case .greaterOrEqual: .lessOrEqual
        case .equal, .notEqual: self
        }
    }
}

// MARK: - Predicate expressions

/// A part of a Foundation predicate that this file can read.
private protocol FilterExpression {
    /// The key path from the predicate's input to the value this reads, or `nil`.
    var inputKeyPath: AnyKeyPath? { get }
    /// This value as JSON when it is a constant, or `nil`.
    var constant: JSONRepresentation? { get }
    /// This condition as a filter on the input's JSON, or `nil`.
    func filter<Input: Decodable>(for input: Input.Type) -> JSONFilter?
}

extension FilterExpression {
    var inputKeyPath: AnyKeyPath? { nil }
    var constant: JSONRepresentation? { nil }
    func filter<Input: Decodable>(for input: Input.Type) -> JSONFilter? { nil }
}

private extension JSONFilter {
    /// A comparison between a stored property and a constant, in either order.
    static func comparing<Input: Decodable>(_ lhs: Any, _ op: Operator, _ rhs: Any, in input: Input.Type) -> JSONFilter? {
        guard let lhs = lhs as? any FilterExpression, let rhs = rhs as? any FilterExpression else { return nil }
        if let path = lhs.path(in: input), let constant = rhs.constant { return .comparison(path, op, constant) }
        if let path = rhs.path(in: input), let constant = lhs.constant { return .comparison(path, op.swapped, constant) }
        return nil
    }
}

private extension FilterExpression {
    /// The path in the input's JSON of the value this reads, or `nil`.
    func path<Input: Decodable>(in input: Input.Type) -> JSONRepresentation.Path? {
        guard let keyPath = inputKeyPath as? PartialKeyPath<Input> else { return nil }
        return JSONRepresentation.Path(keyPath: keyPath)
    }
}

extension PredicateExpressions.Variable: FilterExpression {
    var inputKeyPath: AnyKeyPath? { \Output.self }
}

extension PredicateExpressions.KeyPath: FilterExpression {
    var inputKeyPath: AnyKeyPath? {
        (root as? any FilterExpression)?.inputKeyPath?.appending(path: keyPath)
    }

    /// A stored `Bool` read on its own, such as `$0.isPinned`, as `== true`.
    func filter<Input: Decodable>(for input: Input.Type) -> JSONFilter? {
        guard Output.self == Bool.self, let path = path(in: input) else { return nil }
        return .comparison(path, .equal, .bool(true))
    }
}

extension PredicateExpressions.Value: FilterExpression {
    var constant: JSONRepresentation? {
        if let condition = value as? Bool { return .bool(condition) }
        // A cast unwraps an optional, so `nil` would fail to cast to `Encodable`.
        let mirror = Mirror(reflecting: value)
        if mirror.displayStyle == .optional, mirror.children.isEmpty { return .null }
        guard let value = value as? any Encodable else { return nil }
        return try? JSONRepresentation(value)
    }

    func filter<Input: Decodable>(for input: Input.Type) -> JSONFilter? {
        (value as? Bool).map(JSONFilter.constant)
    }
}

extension PredicateExpressions.NilLiteral: FilterExpression {
    var constant: JSONRepresentation? { .null }
}

extension PredicateExpressions.Equal: FilterExpression {
    func filter<Input: Decodable>(for input: Input.Type) -> JSONFilter? {
        .comparing(lhs, .equal, rhs, in: input)
    }
}

extension PredicateExpressions.NotEqual: FilterExpression {
    func filter<Input: Decodable>(for input: Input.Type) -> JSONFilter? {
        .comparing(lhs, .notEqual, rhs, in: input)
    }
}

extension PredicateExpressions.Comparison: FilterExpression {
    func filter<Input: Decodable>(for input: Input.Type) -> JSONFilter? {
        let op: JSONFilter.Operator
        switch self.op {
        case .lessThan: op = .less
        case .lessThanOrEqual: op = .lessOrEqual
        case .greaterThan: op = .greater
        case .greaterThanOrEqual: op = .greaterOrEqual
        @unknown default: return nil
        }
        return .comparing(lhs, op, rhs, in: input)
    }
}

extension PredicateExpressions.Conjunction: FilterExpression {
    func filter<Input: Decodable>(for input: Input.Type) -> JSONFilter? {
        guard let lhs = (lhs as? any FilterExpression)?.filter(for: input),
              let rhs = (rhs as? any FilterExpression)?.filter(for: input) else { return nil }
        return .and(lhs, rhs)
    }
}

extension PredicateExpressions.Disjunction: FilterExpression {
    func filter<Input: Decodable>(for input: Input.Type) -> JSONFilter? {
        guard let lhs = (lhs as? any FilterExpression)?.filter(for: input),
              let rhs = (rhs as? any FilterExpression)?.filter(for: input) else { return nil }
        return .or(lhs, rhs)
    }
}

extension PredicateExpressions.Negation: FilterExpression {
    func filter<Input: Decodable>(for input: Input.Type) -> JSONFilter? {
        (wrapped as? any FilterExpression)?.filter(for: input).map(JSONFilter.not)
    }
}

extension PredicateExpressions.SequenceContains: FilterExpression {
    /// A constant list holding a stored property, such as `ids.contains($0.id)`.
    func filter<Input: Decodable>(for input: Input.Type) -> JSONFilter? {
        guard case .array(let constants)? = (sequence as? any FilterExpression)?.constant,
              let path = (element as? any FilterExpression)?.path(in: input) else { return nil }
        guard let first = constants.first else { return .constant(false) }
        return constants.dropFirst().reduce(JSONFilter.comparison(path, .equal, first)) { JSONFilter.or($0, .comparison(path, .equal, $1)) }
    }
}
