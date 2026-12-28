// SPDX-License-Identifier: MIT OR Apache-2.0
//
// Predicates of models as Core Data's, for the store to evaluate. What has no counterpart there is
// an error, as on macOS.

import CoreData
import Foundation

/// What a part of a predicate stands for.
private indirect enum Term {
    /// A place: a model, or a property of it, under a variable (or the object asked about, with none).
    case path(String, any PersistentModel.Type)
    case property(String)
    case expression(NSExpression)
    case predicate(NSPredicate)
    case value(Any?)
    case range(Term, Term, isClosed: Bool)
    /// How two strings compare, which is only known against an order.
    case comparison(NSExpression, NSExpression, NSComparisonPredicate.Options)
}

private protocol Convertible {
    func term(_ converter: _PredicateConverter) throws -> Term
}

final class _PredicateConverter {
    let store: DefaultStore
    fileprivate var variables: [PredicateExpressions.VariableID: Term] = [:]
    private var count = 0

    init(_ store: DefaultStore) { self.store = store }

    static func unsupported(_ what: String) -> SwiftDataError { SwiftDataError(.unsupportedPredicate, "Unsupported Predicate: \(what)") }

    func convert<T: PersistentModel>(_ predicate: Predicate<T>) throws -> NSPredicate {
        variables[predicate.variable.key] = .path("", T.self)
        return try self.predicate(predicate.expression)
    }

    /// The key of a property, by way of the models that it goes through.
    static func key(_ path: AnyKeyPath, in type: any PersistentModel.Type) -> String? {
        if let name = _ModelTypes.name(of: path, in: type) { return name }
        let parts = "\(path)".split(separator: ".").dropFirst().map { $0.replacingOccurrences(of: "?", with: "").replacingOccurrences(of: "!", with: "") }.filter { !$0.isEmpty }
        guard let first = parts.first else { return nil }
        var now: any PersistentModel.Type = type, isInside = false
        for (index, part) in parts.enumerated() where !isInside {
            let schema = _TypeSchema.of(now)
            guard schema.names.contains(part) else { return nil }
            if let relationship = schema.relationshipsByName[part] {
                if index < parts.count - 1 { guard let next = _relatedModel(relationship.valueType) else { return nil }; now = next.model }
            } else {
                isInside = true
            }
        }
        return parts.isEmpty || first.isEmpty ? nil : parts.joined(separator: ".")
    }

    // MARK: Parts

    fileprivate func term<E: PredicateExpression>(_ expression: E) throws -> Term {
        guard let convertible = expression as? any Convertible else {
            let name = String(reflecting: E.self).split(separator: "<").first.map(String.init) ?? "\(E.self)"
            throw Self.unsupported("The '\(name)' operator is not supported")
        }
        return try convertible.term(self)
    }

    fileprivate func predicate<E: PredicateExpression>(_ expression: E) throws -> NSPredicate { predicate(try term(expression)) }

    private func predicate(_ term: Term) -> NSPredicate {
        switch term {
        case .predicate(let predicate): return predicate
        case .value(let value): return NSPredicate(value: value as? Bool ?? false)
        case .expression(let expression) where expression.expressionType == .conditional:
            // (which of two conditions holds)
            return NSComparisonPredicate(leftExpression: expression, rightExpression: NSExpression(forConstantValue: true), modifier: .direct, type: .equalTo)
        default: return NSComparisonPredicate(leftExpression: self.expression(term), rightExpression: NSExpression(forConstantValue: true), modifier: .direct, type: .equalTo)
        }
    }

    fileprivate func expression<E: PredicateExpression>(_ expression: E) throws -> NSExpression { self.expression(try term(expression)) }

    fileprivate func expression(_ term: Term) -> NSExpression {
        switch term {
        case .path(let path, _), .property(let path): return place(path)
        case .expression(let expression): return expression
        case .predicate(let predicate): return NSExpression(forConditional: predicate, trueExpression: NSExpression(forConstantValue: true), falseExpression: NSExpression(forConstantValue: false))
        case .value(let value): return NSExpression(forConstantValue: constant(value))
        case .range(let low, let high, _): return NSExpression(forAggregate: [expression(low), expression(high)])
        case .comparison(let a, _, _): return a
        }
    }

    private func place(_ path: String) -> NSExpression {
        if path.isEmpty { return NSExpression.expressionForEvaluatedObject() }
        guard path.hasPrefix("$") else { return NSExpression(forKeyPath: path) }
        // a variable's: "$v" or "$v.name"
        let parts = path.dropFirst().split(separator: ".", maxSplits: 1).map(String.init), variable = NSExpression(forVariable: parts[0])
        return parts.count == 1 ? variable : NSExpression(format: "$\(parts[0]).\(parts[1])")
    }

    /// A value as the store has it: a model or identifier as its object, an enum as its raw value.
    fileprivate func constant(_ value: Any?) -> Any? {
        guard let value = _flat(value) else { return nil }
        if let id = value as? PersistentIdentifier { return store.objectID(id) ?? NSNull() }
        if let model = value as? any PersistentModel { return constant(model.persistentModelID) }
        if let raw = value as? any RawRepresentable, !(value is NSObject) { return constant(raw.rawValue) }
        if value is any StringProtocol { return "\(value)" }
        if _attributeType(type(of: value)) != nil { return value as AnyObject }
        if let sequence = value as? any Sequence { return sequence.map { constant($0) ?? NSNull() } as NSArray }
        return value as AnyObject
    }

    fileprivate func compare(_ left: Term, _ type: NSComparisonPredicate.Operator, _ right: Term, _ options: NSComparisonPredicate.Options = []) -> NSPredicate {
        // conditions that are compared with true and false are themselves, or not
        for (a, b) in [(left, right), (right, left)] {
            if case .predicate(let predicate) = a, case .value(let value) = b, let flag = value as? Bool, type == .equalTo || type == .notEqualTo {
                return flag == (type == .equalTo) ? predicate : NSCompoundPredicate(notPredicateWithSubpredicate: predicate)
            }
            if case .comparison(let first, let second, let options) = a, case .value(let value) = b, let order = value as? ComparisonResult {
                let relation: NSComparisonPredicate.Operator = order == .orderedSame ? .equalTo : order == .orderedAscending ? .lessThan : .greaterThan
                let result = NSComparisonPredicate(leftExpression: first, rightExpression: second, modifier: .direct, type: relation, options: options)
                return type == .notEqualTo ? NSCompoundPredicate(notPredicateWithSubpredicate: result) : result
            }
        }
        return NSComparisonPredicate(leftExpression: expression(left), rightExpression: expression(right), modifier: .direct, type: type, options: options)
    }

    fileprivate func function(_ name: String, _ terms: Term...) -> Term { .expression(NSExpression(forFunction: name, arguments: terms.map(expression(_:)))) }

    /// A condition on the elements of a collection, each of them a variable's.
    fileprivate func each<S: PredicateExpression, V, E: PredicateExpression>(_ sequence: S, _ variable: PredicateExpressions.Variable<V>, _ test: E, isNegated: Bool = false) throws -> NSExpression {
        guard case .path(let path, let type) = try term(sequence) else { throw Self.unsupported("Only relationships can be asked about their elements") }
        count += 1
        let name = "v\(count)"
        variables[variable.key] = .path("$" + name, type)
        let condition = try predicate(test)
        return NSExpression(forSubquery: place(path), usingIteratorVariable: name,
                            predicate: isNegated ? NSCompoundPredicate(notPredicateWithSubpredicate: condition) : condition)
    }

    fileprivate func count(_ collection: NSExpression) -> NSExpression {
        NSExpression(forFunction: collection, selectorName: "valueForKeyPath:", arguments: [NSExpression(forConstantValue: "@count")])
    }

    fileprivate func isAny(_ collection: NSExpression, _ type: NSComparisonPredicate.Operator) -> Term {
        .predicate(NSComparisonPredicate(leftExpression: count(collection), rightExpression: NSExpression(forConstantValue: 0), modifier: .direct, type: type))
    }

    fileprivate func isNothing(_ term: Term, _ isNot: Bool = false) -> NSPredicate {
        NSComparisonPredicate(leftExpression: expression(term), rightExpression: NSExpression(forConstantValue: nil), modifier: .direct, type: isNot ? .notEqualTo : .equalTo)
    }
}

// MARK: - Expressions

extension PredicateExpressions.Variable: Convertible {
    fileprivate func term(_ converter: _PredicateConverter) throws -> Term {
        guard let term = converter.variables[key] else { throw _PredicateConverter.unsupported("A variable isn't known") }
        return term
    }
}

extension PredicateExpressions.Value: Convertible {
    fileprivate func term(_ converter: _PredicateConverter) throws -> Term { .value(value) }
}

extension PredicateExpressions.NilLiteral: Convertible {
    fileprivate func term(_ converter: _PredicateConverter) throws -> Term { .value(nil) }
}

extension PredicateExpressions.KeyPath: Convertible {
    fileprivate func term(_ converter: _PredicateConverter) throws -> Term {
        let root = try converter.term(root), path: AnyKeyPath = keyPath
        let text = "\(path)".split(separator: ".", maxSplits: 1).last.map(String.init) ?? ""
        func joined(_ base: String, _ name: String) -> String { base.isEmpty ? name : base + "." + name }
        switch root {
        case .path(let base, let type):
            if Output.self == PersistentIdentifier.self { return .path(base, type) }
            // (of a relationship to many: how many)
            if Root.Output.self is any Collection.Type {
                if text == "count" { return .expression(NSExpression(format: "\(base).@count")) }
                if text == "isEmpty" { return .predicate(NSPredicate(format: "\(base).@count == 0")) }
                throw SwiftDataError(.unsupportedKeyPath)
            }
            guard let key = _PredicateConverter.key(path, in: type) else { throw SwiftDataError(.unsupportedKeyPath) }
            if let related = _relatedModel(Output.self) { return .path(joined(base, key), related.model) }
            return .property(joined(base, key))
        case .property(let base):
            if Root.Output.self == String.self {
                if text == "count" { return converter.function("length:", root) }
                if text == "isEmpty" { return .predicate(converter.compare(root, .equalTo, .value(""))) }
            }
            // (what a stored value works out is only known in memory)
            if text != "rawValue", _attributeType(Root.Output.self) != nil { throw SwiftDataError(.unsupportedKeyPath) }
            if text == "rawValue" { return .property(joined(base, base.split(separator: ".").last.map(String.init) ?? base)) }
            return .property(joined(base, text))
        case .value(let value):
            guard let value = _flat(value) as? Root.Output, let path = path as? Swift.KeyPath<Root.Output, Output> else { return .value(nil) }
            return .value(value[keyPath: path])
        case .expression(let filtered) where filtered.expressionType == .subquery && text == "count":
            return .expression(converter.count(filtered))
        case .expression(let filtered) where filtered.expressionType == .subquery && text == "isEmpty":
            return converter.isAny(filtered, .equalTo)
        default:
            throw SwiftDataError(.unsupportedKeyPath)
        }
    }
}

extension PredicateExpressions.Equal: Convertible {
    fileprivate func term(_ converter: _PredicateConverter) throws -> Term { .predicate(converter.compare(try converter.term(lhs), .equalTo, try converter.term(rhs))) }
}

extension PredicateExpressions.NotEqual: Convertible {
    fileprivate func term(_ converter: _PredicateConverter) throws -> Term { .predicate(converter.compare(try converter.term(lhs), .notEqualTo, try converter.term(rhs))) }
}

extension PredicateExpressions.Comparison: Convertible {
    fileprivate func term(_ converter: _PredicateConverter) throws -> Term {
        let type: NSComparisonPredicate.Operator
        switch op {
        case .lessThan: type = .lessThan
        case .lessThanOrEqual: type = .lessThanOrEqualTo
        case .greaterThan: type = .greaterThan
        case .greaterThanOrEqual: type = .greaterThanOrEqualTo
        @unknown default: throw _PredicateConverter.unsupported("The comparison \(op) is not supported")
        }
        return .predicate(converter.compare(try converter.term(lhs), type, try converter.term(rhs)))
    }
}

extension PredicateExpressions.Conjunction: Convertible {
    fileprivate func term(_ converter: _PredicateConverter) throws -> Term {
        .predicate(NSCompoundPredicate(andPredicateWithSubpredicates: [try converter.predicate(lhs), try converter.predicate(rhs)]))
    }
}

extension PredicateExpressions.Disjunction: Convertible {
    fileprivate func term(_ converter: _PredicateConverter) throws -> Term {
        .predicate(NSCompoundPredicate(orPredicateWithSubpredicates: [try converter.predicate(lhs), try converter.predicate(rhs)]))
    }
}

extension PredicateExpressions.Negation: Convertible {
    fileprivate func term(_ converter: _PredicateConverter) throws -> Term { .predicate(NSCompoundPredicate(notPredicateWithSubpredicate: try converter.predicate(wrapped))) }
}

extension PredicateExpressions.Arithmetic: Convertible {
    fileprivate func term(_ converter: _PredicateConverter) throws -> Term {
        let name: String
        switch op {
        case .add: name = "add:to:"
        case .subtract: name = "from:subtract:"
        case .multiply: name = "multiply:by:"
        @unknown default: throw _PredicateConverter.unsupported("The operator \(op) is not supported")
        }
        return converter.function(name, try converter.term(lhs), try converter.term(rhs))
    }
}

extension PredicateExpressions.FloatDivision: Convertible {
    fileprivate func term(_ converter: _PredicateConverter) throws -> Term { converter.function("divide:by:", try converter.term(lhs), try converter.term(rhs)) }
}

extension PredicateExpressions.IntRemainder: Convertible {
    fileprivate func term(_ converter: _PredicateConverter) throws -> Term { converter.function("modulus:by:", try converter.term(lhs), try converter.term(rhs)) }
}

extension PredicateExpressions.UnaryMinus: Convertible {
    fileprivate func term(_ converter: _PredicateConverter) throws -> Term { converter.function("from:subtract:", .value(0), try converter.term(wrapped)) }
}

extension PredicateExpressions.NilCoalesce: Convertible {
    fileprivate func term(_ converter: _PredicateConverter) throws -> Term {
        let first = try converter.term(lhs), second = try converter.term(rhs)
        // (a condition of something that isn't there is no more true than false)
        if case .predicate(let condition) = first {
            guard case .value(let value) = second, value as? Bool == true else { return first }
            return .predicate(condition)
        }
        return .expression(NSExpression(forConditional: converter.isNothing(first, true), trueExpression: converter.expression(first), falseExpression: converter.expression(second)))
    }
}

extension PredicateExpressions.OptionalFlatMap: Convertible {
    fileprivate func term(_ converter: _PredicateConverter) throws -> Term {
        let inner = try converter.term(wrapped)
        converter.variables[variable.key] = inner
        let result = try converter.term(transform)
        if case .predicate(let condition) = result {
            return .predicate(NSCompoundPredicate(andPredicateWithSubpredicates: [converter.isNothing(inner, true), condition]))
        }
        return result
    }
}

extension PredicateExpressions.ForcedUnwrap: Convertible {
    fileprivate func term(_ converter: _PredicateConverter) throws -> Term { try converter.term(inner) }
}

extension PredicateExpressions.Conditional: Convertible {
    fileprivate func term(_ converter: _PredicateConverter) throws -> Term {
        let test = try converter.predicate(test)
        guard Output.self == Bool.self else {
            return .expression(NSExpression(forConditional: test, trueExpression: try converter.expression(trueBranch), falseExpression: try converter.expression(falseBranch)))
        }
        let isTrue = NSCompoundPredicate(andPredicateWithSubpredicates: [test, try converter.predicate(trueBranch)])
        let isFalse = NSCompoundPredicate(andPredicateWithSubpredicates: [NSCompoundPredicate(notPredicateWithSubpredicate: test), try converter.predicate(falseBranch)])
        return .predicate(NSCompoundPredicate(orPredicateWithSubpredicates: [isTrue, isFalse]))
    }
}

extension PredicateExpressions.Range: Convertible {
    fileprivate func term(_ converter: _PredicateConverter) throws -> Term { .range(try converter.term(lower), try converter.term(upper), isClosed: false) }
}

extension PredicateExpressions.ClosedRange: Convertible {
    fileprivate func term(_ converter: _PredicateConverter) throws -> Term { .range(try converter.term(lower), try converter.term(upper), isClosed: true) }
}

private protocol Bounds { var bounds: (Any, Any, Bool) { get } }
extension Range: Bounds { fileprivate var bounds: (Any, Any, Bool) { (lowerBound, upperBound, false) } }
extension ClosedRange: Bounds { fileprivate var bounds: (Any, Any, Bool) { (lowerBound, upperBound, true) } }

extension PredicateExpressions.RangeExpressionContains: Convertible {
    fileprivate func term(_ converter: _PredicateConverter) throws -> Term {
        var range = try converter.term(range)
        if case .value(let value) = range, let bounds = (value as? any Bounds)?.bounds { range = .range(.value(bounds.0), .value(bounds.1), isClosed: bounds.2) }
        guard case .range(let low, let high, let isClosed) = range else { throw _PredicateConverter.unsupported("The range \(RangeExpression.self) is not supported") }
        let element = try converter.term(element)
        return .predicate(NSCompoundPredicate(andPredicateWithSubpredicates: [
            converter.compare(element, .greaterThanOrEqualTo, low), converter.compare(element, isClosed ? .lessThanOrEqualTo : .lessThan, high)
        ]))
    }
}

extension PredicateExpressions.SequenceContains: Convertible {
    fileprivate func term(_ converter: _PredicateConverter) throws -> Term {
        let all = try converter.term(sequence), element = try converter.term(element)
        if case .path(let path, _) = all { // a model among those that one is related to
            return .predicate(NSPredicate(format: "ANY \(path) == %@", argumentArray: [converter.expression(element).constantValue ?? NSNull()]))
        }
        if case .value = all { return .predicate(converter.compare(element, .in, all)) }
        guard LHS.Output.self is any StringProtocol.Type else { throw _PredicateConverter.unsupported("Only strings and relationships can be asked what they contain") }
        return .predicate(converter.compare(all, .contains, element))
    }
}

extension PredicateExpressions.SequenceContainsWhere: Convertible {
    fileprivate func term(_ converter: _PredicateConverter) throws -> Term { converter.isAny(try converter.each(sequence, variable, test), .notEqualTo) }
}

extension PredicateExpressions.SequenceAllSatisfy: Convertible {
    fileprivate func term(_ converter: _PredicateConverter) throws -> Term { converter.isAny(try converter.each(sequence, variable, test, isNegated: true), .equalTo) }
}

extension PredicateExpressions.Filter: Convertible {
    fileprivate func term(_ converter: _PredicateConverter) throws -> Term { .expression(try converter.each(sequence, variable, filter)) }
}

extension PredicateExpressions.CollectionContainsCollection: Convertible {
    fileprivate func term(_ converter: _PredicateConverter) throws -> Term { .predicate(converter.compare(try converter.term(base), .contains, try converter.term(other))) }
}

extension PredicateExpressions.SequenceStartsWith: Convertible {
    fileprivate func term(_ converter: _PredicateConverter) throws -> Term { .predicate(converter.compare(try converter.term(base), .beginsWith, try converter.term(prefix))) }
}

extension PredicateExpressions.StringLocalizedStandardContains: Convertible {
    fileprivate func term(_ converter: _PredicateConverter) throws -> Term {
        // (the option is Core Data's "l", with case and accents aside)
        .predicate(converter.compare(try converter.term(root), .contains, try converter.term(other), [.caseInsensitive, .diacriticInsensitive]))
    }
}

extension PredicateExpressions.StringCaseInsensitiveCompare: Convertible {
    fileprivate func term(_ converter: _PredicateConverter) throws -> Term { .comparison(try converter.expression(root), try converter.expression(other), .caseInsensitive) }
}

extension PredicateExpressions.StringLocalizedCompare: Convertible {
    fileprivate func term(_ converter: _PredicateConverter) throws -> Term { .comparison(try converter.expression(root), try converter.expression(other), []) }
}

extension PredicateExpressions.StringContainsRegex: Convertible {
    fileprivate func term(_ converter: _PredicateConverter) throws -> Term {
        guard case .value(let value) = try converter.term(regex), let regex = value as? PredicateExpressions.PredicateRegex else { throw _PredicateConverter.unsupported("The regular expression isn't known") }
        return .predicate(converter.compare(try converter.term(subject), .matches, .value("(?s).*(?:\(regex.stringRepresentation)).*")))
    }
}

extension PredicateExpressions.TypeCheck: Convertible {
    fileprivate func term(_ converter: _PredicateConverter) throws -> Term {
        guard case .path(let path, _) = try converter.term(input), let type = Desired.self as? any PersistentModel.Type else { throw _PredicateConverter.unsupported("The '\(Desired.self)' type can't be asked for") }
        guard let entity = converter.store.model.entitiesByName[_entityName(type)] else { return .value(false) }
        func names(_ entity: NSEntityDescription) -> [NSEntityDescription] { [entity] + entity.subentities.flatMap(names) }
        return .predicate(NSPredicate(format: "\(path.isEmpty ? "" : path + ".")entity IN %@", argumentArray: [names(entity)]))
    }
}
