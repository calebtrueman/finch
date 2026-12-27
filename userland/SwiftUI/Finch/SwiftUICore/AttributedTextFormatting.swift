// SPDX-License-Identifier: MIT OR Apache-2.0
//
// Which attributes a text editor's text may have, and with which values: a definition names a
// scope of attributes and constraints on their values. TextEditor (Finch/SwiftUI/TextEditor.swift)
// shows its text as the definition in the environment has it, and edits it so.

public import Foundation

@available(OpenSwiftUI_v7_0, *)
public enum AttributedTextFormatting: Sendable {}

@available(OpenSwiftUI_v7_0, *)
public protocol AttributedTextFormattingDefinition<Scope> {
    associatedtype Body: AttributedTextFormattingDefinition
    associatedtype Scope: AttributeScope where Self.Scope == Self.Body.Scope

    @AttributedTextFormatting.DefinitionBuilder<Self.Scope> var body: Self.Body { get }

    static func _makeDefinition(_ inputs: AttributedTextFormatting._Inputs<Self>) -> AttributedTextFormatting._Outputs<Self>
}

/// A constraint: what it makes of the value of its attribute, seeing those of a scope.
@available(OpenSwiftUI_v7_0, *)
struct _FinchTextConstraint: @unchecked Sendable {
    /// Constrains the first container, by what the second has of the scope.
    var apply: (inout AttributeContainer, inout AttributeContainer) -> Void
}

@available(OpenSwiftUI_v7_0, *)
extension AttributedTextFormatting {
    public struct _Inputs<Definition>: @unchecked Sendable {
        var definition: Definition
    }

    public struct _Outputs<Definition>: Sendable {
        /// In the order they are applied.
        var constraints: [_FinchTextConstraint]
    }
}

@available(OpenSwiftUI_v7_0, *)
extension AttributedTextFormattingDefinition {
    public static func _makeDefinition(_ inputs: AttributedTextFormatting._Inputs<Self>) -> AttributedTextFormatting._Outputs<Self> {
        .init(constraints: inputs.definition.body.finchConstraints)
    }

    var finchConstraints: [_FinchTextConstraint] { Self._makeDefinition(.init(definition: self)).constraints }

    /// Removes the attributes outside the scope, and constrains the values of the others.
    public func constrain(_ string: inout AttributedString) {
        string = AttributedString(string, including: Scope.self)
        AttributedTextFormatting.apply(finchConstraints, in: Scope.self, to: &string)
    }

    public func constrain(_ container: inout AttributeContainer) {
        container = AttributedTextFormatting.limited(container, to: Scope.self)
        var scoped = container
        for constraint in finchConstraints { constraint.apply(&container, &scoped) }
    }

    public typealias ValueConstraint = AttributedTextFormatting.ValueConstraint
}

@available(OpenSwiftUI_v7_0, *)
extension AttributedTextFormatting {
    static func limited<S>(_ container: AttributeContainer, to scope: S.Type) -> AttributeContainer where S: AttributeScope {
        AttributedString(AttributedString("x", attributes: container), including: scope).runs.first?.attributes ?? .init()
    }

    /// Constrains the values of a string's attributes, leaving those outside the scope.
    static func apply<S>(_ constraints: [_FinchTextConstraint], in scope: S.Type, to string: inout AttributedString) where S: AttributeScope {
        guard !constraints.isEmpty else { return }
        for (range, attributes) in string.runs.map({ ($0.range, $0.attributes) }) {
            var result = attributes, scoped = limited(attributes, to: scope)
            for constraint in constraints { constraint.apply(&result, &scoped) }
            if result != attributes { string[range].setAttributes(result) }
        }
    }
}

// MARK: - Definitions made of others

@available(OpenSwiftUI_v7_0, *)
extension AttributedTextFormatting {
    @resultBuilder
    public struct DefinitionBuilder<Scope>: Sendable {
        @_alwaysEmitIntoClient
        public static func buildExpression<D>(_ definition: D) -> D where Scope == D.Scope, D: AttributedTextFormattingDefinition {
            definition
        }

        @_alwaysEmitIntoClient
        public static func buildBlock<D>(_ definition: D) -> D where D: AttributedTextFormattingDefinition {
            definition
        }

        @_alwaysEmitIntoClient
        public static func buildBlock<S>() -> EmptyDefinition<S> where S: AttributeScope {
            .init()
        }

        @_alwaysEmitIntoClient
        public static func buildBlock<F, each D>(_ first: F, _ definition: repeat each D) -> TupleDefinition<F.Scope, F, repeat each D>
            where F: AttributedTextFormattingDefinition, repeat each D: AttributedTextFormattingDefinition {
            .init(definition: first, repeat each definition)
        }

        @_alwaysEmitIntoClient
        public static func buildLimitedAvailability<D>(_ definition: D) -> AnyDefinition<Scope>
            where Scope == D.Scope, D: AttributedTextFormattingDefinition {
            .init(definition)
        }

        @_alwaysEmitIntoClient
        public static func buildIf<D>(_ definition: D?) -> D? where Scope == D.Scope, D: AttributedTextFormattingDefinition {
            definition
        }

        @_alwaysEmitIntoClient
        public static func buildEither<T, F>(first: T) -> _ConditionalContent<T, F>
            where Scope == T.Scope, T: AttributedTextFormattingDefinition, F: AttributedTextFormattingDefinition, T.Scope == F.Scope {
            .init(storage: .trueContent(first))
        }

        @_alwaysEmitIntoClient
        public static func buildEither<T, F>(second: F) -> _ConditionalContent<T, F>
            where Scope == T.Scope, T: AttributedTextFormattingDefinition, F: AttributedTextFormattingDefinition, T.Scope == F.Scope {
            .init(storage: .falseContent(second))
        }
    }

    /// Any value of the scope's attributes.
    public struct EmptyDefinition<Scope>: AttributedTextFormattingDefinition, Sendable where Scope: AttributeScope {
        public init() {}

        public static func _makeDefinition(_ inputs: _Inputs<EmptyDefinition<Scope>>) -> _Outputs<EmptyDefinition<Scope>> {
            .init(constraints: [])
        }

        public var body: EmptyDefinition<Scope> { self }
        public typealias Body = EmptyDefinition<Scope>
    }

    public struct AnyDefinition<Scope>: AttributedTextFormattingDefinition, Sendable where Scope: AttributeScope {
        private let constraints: [_FinchTextConstraint]

        public init<D>(_ definition: D) where Scope == D.Scope, D: AttributedTextFormattingDefinition {
            constraints = definition.finchConstraints
        }

        public static func _makeDefinition(_ inputs: _Inputs<AnyDefinition<Scope>>) -> _Outputs<AnyDefinition<Scope>> {
            .init(constraints: inputs.definition.constraints)
        }

        public var body: AnyDefinition<Scope> { self }
        public typealias Body = AnyDefinition<Scope>
    }

    public struct TupleDefinition<Scope, each Definition>: AttributedTextFormattingDefinition, @unchecked Sendable
        where Scope: AttributeScope, repeat each Definition: AttributedTextFormattingDefinition {
        private let definition: (repeat each Definition)

        public init(definition: repeat each Definition) { self.definition = (repeat each definition) }

        public static func _makeDefinition(_ inputs: _Inputs<TupleDefinition<Scope, repeat each Definition>>)
            -> _Outputs<TupleDefinition<Scope, repeat each Definition>> {
            var constraints: [_FinchTextConstraint] = []
            repeat constraints += (each inputs.definition.definition).finchConstraints
            return .init(constraints: constraints)
        }

        public var body: TupleDefinition<Scope, repeat each Definition> { self }
        public typealias Body = TupleDefinition<Scope, repeat each Definition>
    }
}

@available(OpenSwiftUI_v7_0, *)
extension Optional: AttributedTextFormattingDefinition where Wrapped: AttributedTextFormattingDefinition {
    @AttributedTextFormatting.DefinitionBuilder<Wrapped.Scope>
    public var body: some AttributedTextFormattingDefinition<Wrapped.Scope> {
        switch self {
        case let definition?: definition
        case nil: AttributedTextFormatting.EmptyDefinition<Wrapped.Scope>()
        }
    }

    public typealias Scope = Wrapped.Scope
}

@available(OpenSwiftUI_v7_0, *)
extension _ConditionalContent: AttributedTextFormattingDefinition
    where TrueContent: AttributedTextFormattingDefinition, FalseContent: AttributedTextFormattingDefinition,
    TrueContent.Scope == FalseContent.Scope {
    public typealias Scope = TrueContent.Scope

    @usableFromInline
    init(storage: _ConditionalContent<TrueContent, FalseContent>.Storage) { self.storage = storage }

    public static func _makeDefinition(_ inputs: AttributedTextFormatting._Inputs<_ConditionalContent<TrueContent, FalseContent>>)
        -> AttributedTextFormatting._Outputs<_ConditionalContent<TrueContent, FalseContent>> {
        switch inputs.definition.storage {
        case let .trueContent(content): .init(constraints: content.finchConstraints)
        case let .falseContent(content): .init(constraints: content.finchConstraints)
        }
    }

    public var body: _ConditionalContent<TrueContent, FalseContent> { self }
    public typealias Body = _ConditionalContent<TrueContent, FalseContent>
}

// MARK: - Constraints

@available(OpenSwiftUI_v7_0, *)
public protocol AttributedTextValueConstraint: Hashable, Sendable, AttributedTextFormattingDefinition {
    associatedtype AttributeKey: AttributedStringKey where Self.AttributeKey.Value: Sendable

    func constrain(_ container: inout Self.Attributes)
}

@available(OpenSwiftUI_v7_0, *)
extension AttributedTextValueConstraint {
    public typealias Attributes = AttributedTextFormatting.AttributeContainerProxy<Self.Scope, Self.AttributeKey>

    public var body: Self { self }

    public static func _makeDefinition(_ inputs: AttributedTextFormatting._Inputs<Self>) -> AttributedTextFormatting._Outputs<Self> {
        let constraint = inputs.definition
        return .init(constraints: [_FinchTextConstraint { result, scoped in
            var proxy = Attributes(container: scoped)
            constraint.constrain(&proxy)
            scoped = proxy.container
            result[AttributeKey.self] = scoped[AttributeKey.self]
        }])
    }
}

@available(OpenSwiftUI_v7_0, *)
extension AttributedTextFormatting {
    /// Some values of an attribute (nil: none), and the one others become.
    public struct ValueConstraint<Scope, AttributeKey>: AttributedTextValueConstraint
        where Scope: AttributeScope, AttributeKey: AttributedStringKey, AttributeKey.Value: Sendable {
        private let allowed: Set<AttributeKey.Value?>
        private let defaultValue: AttributeKey.Value?

        public init(for keyPath: KeyPath<Scope, AttributeKey>, values allowedValues: Set<AttributeKey.Value?>,
                    default defaultValue: AttributeKey.Value?) {
            allowed = allowedValues
            self.defaultValue = defaultValue
        }

        public init(for attribute: AttributeKey.Type, values allowedValues: Set<AttributeKey.Value?>, default defaultValue: AttributeKey.Value?) {
            allowed = allowedValues
            self.defaultValue = defaultValue
        }

        public func constrain(_ container: inout ValueConstraint<Scope, AttributeKey>.Attributes) {
            if !allowed.contains(container[AttributeKey.self]) { container[AttributeKey.self] = defaultValue }
        }

        public static func == (a: ValueConstraint<Scope, AttributeKey>, b: ValueConstraint<Scope, AttributeKey>) -> Bool {
            a.allowed == b.allowed && a.defaultValue == b.defaultValue
        }

        public typealias Body = ValueConstraint<Scope, AttributeKey>

        public func hash(into hasher: inout Hasher) {
            hasher.combine(allowed)
            hasher.combine(defaultValue)
        }
    }

    /// The attributes a constraint sees: those of its scope, of which it may change its own.
    @dynamicMemberLookup
    public struct AttributeContainerProxy<Scope, Attribute>: Sendable
        where Scope: AttributeScope, Attribute: AttributedStringKey, Attribute.Value: Sendable {
        var container: AttributeContainer

        public subscript<K>(key: K.Type) -> K.Value? where K: AttributedStringKey, K.Value: Sendable {
            mutating get { container[K.self] }
        }

        public subscript<K>(dynamicMember keyPath: KeyPath<AttributeDynamicLookup, K>) -> K.Value? where K: AttributedStringKey, K.Value: Sendable {
            mutating get { container[K.self] }
        }

        public subscript<K>(dynamicMember keyPath: KeyPath<Scope, K>) -> K.Value? where K: AttributedStringKey, K.Value: Sendable {
            mutating get { container[K.self] }
        }

        public subscript(key: Attribute.Type) -> Attribute.Value? {
            get { container[Attribute.self] }
            set { container[Attribute.self] = newValue }
        }

        public subscript(dynamicMember keyPath: KeyPath<Scope, Attribute>) -> Attribute.Value? {
            get { container[Attribute.self] }
            set { container[Attribute.self] = newValue }
        }

        public subscript(dynamicMember keyPath: KeyPath<AttributeDynamicLookup, Attribute>) -> Attribute.Value? {
            get { container[Attribute.self] }
            set { container[Attribute.self] = newValue }
        }

        public subscript<S>(dynamicMember keyPath: KeyPath<Scope, S>) -> Scoped<S> where S: AttributeScope {
            get { Scoped(container: container) }
            set { container = newValue.container }
        }

        @_disfavoredOverload
        public subscript<S>(dynamicMember keyPath: KeyPath<AttributeScopes, S.Type>) -> Scoped<S> where S: AttributeScope {
            get { Scoped(container: container) }
            set { container = newValue.container }
        }

        public subscript<S>(scope: S.Type) -> Scoped<S> where S: AttributeScope {
            get { Scoped(container: container) }
            set { container = newValue.container }
        }

        /// The same attributes, by the names a scope within has for them.
        @dynamicMemberLookup
        public struct Scoped<Subscope>: Sendable where Subscope: AttributeScope {
            var container: AttributeContainer

            public subscript<K>(dynamicMember keyPath: KeyPath<Subscope, K>) -> K.Value? where K: AttributedStringKey, K.Value: Sendable {
                mutating get { container[K.self] }
            }

            public subscript(dynamicMember keyPath: KeyPath<Subscope, Attribute>) -> Attribute.Value? {
                get { container[Attribute.self] }
                set { container[Attribute.self] = newValue }
            }
        }
    }
}

// MARK: - Views

/// A definition for a text editor, whatever its scope.
package struct _FinchTextFormatting: Sendable {
    /// The text as it's shown: only the scope's attributes, constrained.
    package var shown: @Sendable (AttributedString) -> AttributedString
    /// The text as it's kept after an edit: constrained, with the attributes it had besides.
    package var kept: @Sendable (AttributedString) -> AttributedString
    package var limited: @Sendable (AttributeContainer) -> AttributeContainer
}

private struct _FinchTextFormattingKey: EnvironmentKey {
    static var defaultValue: _FinchTextFormatting? { nil }
}

extension EnvironmentValues {
    package var _finchTextFormatting: _FinchTextFormatting? {
        get { self[_FinchTextFormattingKey.self] }
        set { self[_FinchTextFormattingKey.self] = newValue }
    }
}

@available(OpenSwiftUI_v7_0, *)
extension View {
    nonisolated public func attributedTextFormattingDefinition<D>(_ definition: D) -> some View where D: AttributedTextFormattingDefinition {
        let definition = AttributedTextFormatting.AnyDefinition(definition), constraints = definition.finchConstraints
        return environment(\._finchTextFormatting, _FinchTextFormatting(
            shown: {
                var text = $0
                definition.constrain(&text)
                return text
            },
            kept: {
                var text = $0
                AttributedTextFormatting.apply(constraints, in: D.Scope.self, to: &text)
                return text
            },
            limited: { AttributedTextFormatting.limited($0, to: D.Scope.self) }))
    }

    nonisolated public func attributedTextFormattingDefinition<S>(_ scope: S.Type) -> some View where S: AttributeScope {
        attributedTextFormattingDefinition(AttributedTextFormatting.EmptyDefinition<S>())
    }

    nonisolated public func attributedTextFormattingDefinition<S>(_ path: KeyPath<AttributeScopes, S.Type>) -> some View where S: AttributeScope {
        attributedTextFormattingDefinition(S.self)
    }
}
