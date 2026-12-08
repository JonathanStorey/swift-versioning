public import Foundation

/// A condition on a JSON value, made of comparisons between a property's
/// path and a constant, such as `@.name == "A" && @.rank > 2`, and tests of a
/// string with one of Swift's `String` methods, such as `contains(@.name, "A")`.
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
    /// Some element of the list at the path meets the filter, whose paths
    /// start at that element, so `$` is the element itself.
    case contains(JSONRepresentation.Path, JSONFilter)
    /// Always `true` or always `false`.
    case constant(Bool)
    /// The string at the path tested against a constant one with a `String`
    /// method, as `$0.title.contains("A")` tests it. Any other value, or none,
    /// fails.
    case string(JSONRepresentation.Path, StringMethod, String)

    /// How a comparison relates the value at its path to its constant.
    public enum Operator: String, Hashable, Sendable {
        case equal = "=="
        case notEqual = "!="
        case less = "<"
        case lessOrEqual = "<="
        case greater = ">"
        case greaterOrEqual = ">="
    }

    /// The Swift `String` method a ``string(_:_:_:)`` filter tests with, named
    /// as an RFC 9535 function, such as `starts_with`.
    ///
    /// A language that runs the filter must call the method itself, as Swift
    /// compares characters in its own way: `"cafe\u{301}"` holds the single
    /// character `"é"`, so it starts with `"caf"` but does not contain `"e"`.
    public enum StringMethod: String, CaseIterable, Hashable, Sendable {
        /// `contains(_:)`, which `Collection` declares for any characters, so
        /// every string contains the empty string.
        case contains
        /// `starts(with:)`.
        case startsWith = "starts_with"
        /// `localizedStandardContains(_:)`, which ignores case and diacritics as
        /// the Finder's search does, and never matches the empty string. Only
        /// Apple platforms translate it from a predicate.
        case localizedStandardContains = "localized_standard_contains"
    }
}

extension JSONFilter {
    /// `predicate` as a filter on `Root`'s JSON, or `nil` when it uses
    /// anything other than `==`, `!=`, `<`, `<=`, `>`, `>=`, `&&`, `||`, `!`,
    /// stored properties, optional chaining, constants, `contains` and the
    /// `String` methods of ``StringMethod``, or compares two properties. A
    /// stored `Bool` on its own reads as `== true`,
    /// and `ids.contains($0.id)` as an `||` of `==`, `false` when `ids` is empty.
    /// A stored list's `contains(_:)` and `contains(where:)` read as
    /// ``contains(_:_:)``, whose condition may read only the element. A stored
    /// `String`'s `contains(_:)`, `starts(with:)` and
    /// `localizedStandardContains(_:)` with a constant read as
    /// ``string(_:_:_:)``. A computed property gives `nil` unless it returns a stored value
    /// unchanged, so the filter is never a different condition.
    ///
    /// ```swift
    /// JSONFilter(#Predicate<Note> { $0.title == "A" && $0.rank > 2 })      // (@.name == "A" && @.rank > 2)
    /// JSONFilter(#Predicate<Note> { $0.stops.contains { $0.isOpen } })     // @.stops[?@.isOpen == true]
    /// JSONFilter(#Predicate<Note> { $0.address?.city == "Austin" })        // @.address.city == "Austin"
    /// JSONFilter(#Predicate<Note> { $0.title.starts(with: "A") })          // starts_with(@.name, "A")
    /// ```
    ///
    /// Each key path becomes a path with `JSONRepresentation.Path(keyPath:)`,
    /// so custom `CodingKeys` are respected.
    public init?<Root: Decodable>(_ predicate: Predicate<Root>) {
        let variables: [PredicateExpressions.VariableID: AnyKeyPath] = [predicate.variable.key: \Root.self]
        guard let filter = (predicate.expression as? any FilterExpression)?.filter(for: Root.self, in: variables) else { return nil }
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
        case let .contains(path, filter): "@" + path.description.dropFirst() + "[?\(filter)]"
        case let .string(path, method, text): "\(method.rawValue)(@\(path.description.dropFirst()), \(JSONRepresentation.string(text)))"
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
///
/// `variables` holds the key path from the predicate's input to each variable's value: `\Root.self` for the
/// predicate's own, and `\Root.stops[0]` for the element a `contains(where:)` on `stops` tests.
private protocol FilterExpression {
    /// The key path from the predicate's input to the value this reads, or `nil`.
    func keyPath(in variables: [PredicateExpressions.VariableID: AnyKeyPath]) -> AnyKeyPath?
    /// This value as JSON when it is a constant, or `nil`.
    var constant: JSONRepresentation? { get }
    /// This condition as a filter on the input's JSON, or `nil`.
    func filter<Input: Decodable>(for input: Input.Type, in variables: [PredicateExpressions.VariableID: AnyKeyPath]) -> JSONFilter?
}

extension FilterExpression {
    func keyPath(in variables: [PredicateExpressions.VariableID: AnyKeyPath]) -> AnyKeyPath? { nil }
    var constant: JSONRepresentation? { nil }
    func filter<Input: Decodable>(for input: Input.Type, in variables: [PredicateExpressions.VariableID: AnyKeyPath]) -> JSONFilter? { nil }
}

private extension FilterExpression {
    /// The path in the input's JSON of the value this reads, or `nil`.
    func path<Input: Decodable>(for input: Input.Type, in variables: [PredicateExpressions.VariableID: AnyKeyPath]) -> JSONRepresentation.Path? {
        guard let keyPath = keyPath(in: variables) as? PartialKeyPath<Input> else { return nil }
        return JSONRepresentation.Path(keyPath: keyPath)
    }
}

private extension JSONFilter {
    /// A comparison between a stored property and a constant, in either order.
    static func comparing<Input: Decodable>(_ lhs: Any, _ op: Operator, _ rhs: Any, for input: Input.Type, in variables: [PredicateExpressions.VariableID: AnyKeyPath]) -> JSONFilter? {
        guard let lhs = lhs as? any FilterExpression, let rhs = rhs as? any FilterExpression else { return nil }
        if let path = lhs.path(for: input, in: variables), let constant = rhs.constant { return .comparison(path, op, constant) }
        if let path = rhs.path(for: input, in: variables), let constant = lhs.constant { return .comparison(path, op.swapped, constant) }
        return nil
    }

    /// A stored `String` tested with `method` against a constant `String`, such as `$0.title.contains("A")`.
    static func string<Input: Decodable>(_ string: Any, _ method: StringMethod, _ other: Any, for input: Input.Type, in variables: [PredicateExpressions.VariableID: AnyKeyPath]) -> JSONFilter? {
        guard let path = (string as? any FilterExpression)?.path(for: input, in: variables),
              case .string(let text)? = (other as? any FilterExpression)?.constant else { return nil }
        return .string(path, method, text)
    }

    /// This filter with every path made relative to `prefix`, or `nil` when one lies outside it, as a condition on a
    /// list's element that also reads the value holding the list does.
    func relative(to prefix: JSONRepresentation.Path) -> JSONFilter? {
        switch self {
        case let .comparison(path, op, constant):
            guard path.starts(with: prefix) else { return nil }
            return .comparison(JSONRepresentation.Path(path.dropFirst(prefix.count)), op, constant)
        case let .contains(path, filter):
            guard path.starts(with: prefix) else { return nil }
            return .contains(JSONRepresentation.Path(path.dropFirst(prefix.count)), filter)
        case let .and(lhs, rhs):
            guard let lhs = lhs.relative(to: prefix), let rhs = rhs.relative(to: prefix) else { return nil }
            return .and(lhs, rhs)
        case let .or(lhs, rhs):
            guard let lhs = lhs.relative(to: prefix), let rhs = rhs.relative(to: prefix) else { return nil }
            return .or(lhs, rhs)
        case let .string(path, method, text):
            guard path.starts(with: prefix) else { return nil }
            return .string(JSONRepresentation.Path(path.dropFirst(prefix.count)), method, text)
        case let .not(filter):
            return filter.relative(to: prefix).map(JSONFilter.not)
        case .constant:
            return self
        }
    }
}

private extension Optional {
    /// The value `keyPath` reads on the wrapped value, or `nil` when there is none, so a key path can chain through an
    /// optional as `?.` does when the next key path is only known at runtime.
    subscript(chaining keyPath: PartialKeyPath<Wrapped>) -> Any? {
        map { $0[keyPath: keyPath] }
    }
}

extension PredicateExpressions.Variable: FilterExpression {
    func keyPath(in variables: [PredicateExpressions.VariableID: AnyKeyPath]) -> AnyKeyPath? { variables[key] }
}

extension PredicateExpressions.KeyPath: FilterExpression {
    func keyPath(in variables: [PredicateExpressions.VariableID: AnyKeyPath]) -> AnyKeyPath? {
        (root as? any FilterExpression)?.keyPath(in: variables)?.appending(path: keyPath)
    }

    /// A stored `Bool` read on its own, such as `$0.isPinned`, as `== true`.
    func filter<Input: Decodable>(for input: Input.Type, in variables: [PredicateExpressions.VariableID: AnyKeyPath]) -> JSONFilter? {
        guard Output.self == Bool.self, let path = path(for: input, in: variables) else { return nil }
        return .comparison(path, .equal, .bool(true))
    }
}

extension PredicateExpressions.OptionalFlatMap: FilterExpression {
    /// Optional chaining, such as `$0.address?.city`: the key path to `address`, then to `city` when there is one.
    func keyPath(in variables: [PredicateExpressions.VariableID: AnyKeyPath]) -> AnyKeyPath? {
        guard let wrapped: AnyKeyPath = (wrapped as? any FilterExpression)?.keyPath(in: variables),
              let transform = (transform as? any FilterExpression)?.keyPath(in: [variable.key: \Wrapped.self]) as? PartialKeyPath<Wrapped>
        else { return nil }
        return wrapped.appending(path: \Optional<Wrapped>.[chaining: transform])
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

    func filter<Input: Decodable>(for input: Input.Type, in variables: [PredicateExpressions.VariableID: AnyKeyPath]) -> JSONFilter? {
        (value as? Bool).map(JSONFilter.constant)
    }
}

extension PredicateExpressions.NilLiteral: FilterExpression {
    var constant: JSONRepresentation? { .null }
}

extension PredicateExpressions.Equal: FilterExpression {
    func filter<Input: Decodable>(for input: Input.Type, in variables: [PredicateExpressions.VariableID: AnyKeyPath]) -> JSONFilter? {
        .comparing(lhs, .equal, rhs, for: input, in: variables)
    }
}

extension PredicateExpressions.NotEqual: FilterExpression {
    func filter<Input: Decodable>(for input: Input.Type, in variables: [PredicateExpressions.VariableID: AnyKeyPath]) -> JSONFilter? {
        .comparing(lhs, .notEqual, rhs, for: input, in: variables)
    }
}

extension PredicateExpressions.Comparison: FilterExpression {
    func filter<Input: Decodable>(for input: Input.Type, in variables: [PredicateExpressions.VariableID: AnyKeyPath]) -> JSONFilter? {
        let op: JSONFilter.Operator
        switch self.op {
        case .lessThan: op = .less
        case .lessThanOrEqual: op = .lessOrEqual
        case .greaterThan: op = .greater
        case .greaterThanOrEqual: op = .greaterOrEqual
        @unknown default: return nil
        }
        return .comparing(lhs, op, rhs, for: input, in: variables)
    }
}

extension PredicateExpressions.Conjunction: FilterExpression {
    func filter<Input: Decodable>(for input: Input.Type, in variables: [PredicateExpressions.VariableID: AnyKeyPath]) -> JSONFilter? {
        guard let lhs = (lhs as? any FilterExpression)?.filter(for: input, in: variables),
              let rhs = (rhs as? any FilterExpression)?.filter(for: input, in: variables) else { return nil }
        return .and(lhs, rhs)
    }
}

extension PredicateExpressions.Disjunction: FilterExpression {
    func filter<Input: Decodable>(for input: Input.Type, in variables: [PredicateExpressions.VariableID: AnyKeyPath]) -> JSONFilter? {
        guard let lhs = (lhs as? any FilterExpression)?.filter(for: input, in: variables),
              let rhs = (rhs as? any FilterExpression)?.filter(for: input, in: variables) else { return nil }
        return .or(lhs, rhs)
    }
}

extension PredicateExpressions.Negation: FilterExpression {
    func filter<Input: Decodable>(for input: Input.Type, in variables: [PredicateExpressions.VariableID: AnyKeyPath]) -> JSONFilter? {
        (wrapped as? any FilterExpression)?.filter(for: input, in: variables).map(JSONFilter.not)
    }
}

extension PredicateExpressions.SequenceContains: FilterExpression {
    /// A constant list holding a stored property, such as `ids.contains($0.id)`, as an `||` of `==`, or a stored list
    /// holding a constant, such as `$0.labels.contains("A")`.
    func filter<Input: Decodable>(for input: Input.Type, in variables: [PredicateExpressions.VariableID: AnyKeyPath]) -> JSONFilter? {
        let sequence = sequence as? any FilterExpression, element = element as? any FilterExpression
        if case .array(let constants)? = sequence?.constant, let path = element?.path(for: input, in: variables) {
            guard let first = constants.first else { return .constant(false) }
            return constants.dropFirst().reduce(JSONFilter.comparison(path, .equal, first)) { JSONFilter.or($0, .comparison(path, .equal, $1)) }
        }
        if let path = sequence?.path(for: input, in: variables), let constant = element?.constant {
            return .contains(path, .comparison([], .equal, constant))
        }
        return nil
    }
}

extension PredicateExpressions.SequenceContainsWhere: FilterExpression {
    /// A stored list with an element that meets a condition, such as `$0.stops.contains { $0.isOpen }`. The condition
    /// reads the first element of the input's placeholder, so its paths start at `stops[0]` and are made relative to it.
    ///
    /// The list is any `RandomAccessCollection` that encodes as a JSON array in its own order, such as an `Array` or a
    /// collection wrapping one. A `Set` has no order to read the first element by, so it has no filter.
    func filter<Input: Decodable>(for input: Input.Type, in variables: [PredicateExpressions.VariableID: AnyKeyPath]) -> JSONFilter? {
        /// The key path to a non-empty collection's first element, as a placeholder always holds one.
        func firstElement<List: RandomAccessCollection>(of list: List.Type) -> AnyKeyPath { \List.first! }
        guard let list = LHS.Output.self as? any RandomAccessCollection.Type,
              let sequence = sequence as? any FilterExpression,
              let path = sequence.path(for: input, in: variables),
              let first: AnyKeyPath = sequence.keyPath(in: variables)?.appending(path: firstElement(of: list)),
              let test = (test as? any FilterExpression)?.filter(for: input, in: variables.merging([variable.key: first]) { $1 }),
              let condition = test.relative(to: path + [.index(0)])
        else { return nil }
        return .contains(path, condition)
    }
}

extension PredicateExpressions.CollectionContainsCollection: FilterExpression {
    /// A stored `String` holding a constant one, such as `$0.title.contains("A")`. Any other collection, such as an
    /// array holding a run of elements, has no filter.
    func filter<Input: Decodable>(for input: Input.Type, in variables: [PredicateExpressions.VariableID: AnyKeyPath]) -> JSONFilter? {
        guard Base.Output.self == String.self, Other.Output.self == String.self else { return nil }
        return .string(base, .contains, other, for: input, in: variables)
    }
}

extension PredicateExpressions.SequenceStartsWith: FilterExpression {
    /// A stored `String` starting with a constant one, such as `$0.title.starts(with: "A")`.
    func filter<Input: Decodable>(for input: Input.Type, in variables: [PredicateExpressions.VariableID: AnyKeyPath]) -> JSONFilter? {
        guard Base.Output.self == String.self, Prefix.Output.self == String.self else { return nil }
        return .string(base, .startsWith, prefix, for: input, in: variables)
    }
}

#if canImport(Darwin)
// Only Apple's Foundation has the expression, so only there can a predicate call the method.
extension PredicateExpressions.StringLocalizedStandardContains: FilterExpression {
    /// A stored `String` holding a constant one, ignoring case and diacritics, such as
    /// `$0.title.localizedStandardContains("a")`.
    func filter<Input: Decodable>(for input: Input.Type, in variables: [PredicateExpressions.VariableID: AnyKeyPath]) -> JSONFilter? {
        guard Root.Output.self == String.self, Other.Output.self == String.self else { return nil }
        return .string(root, .localizedStandardContains, other, for: input, in: variables)
    }
}
#endif
