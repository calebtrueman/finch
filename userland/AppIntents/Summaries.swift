// SPDX-License-Identifier: MIT OR Apache-2.0
//
// Parameter summaries that depend on a parameter's value or on the widget they are shown in.

public import Foundation

@resultBuilder
public enum ParameterSummaryBuilder<Intent: AppIntent> {
    public static func buildExpression<Summary>(_ expression: Summary) -> Summary
    where Summary: ParameterSummary, Intent == Summary.Intent { expression }

    public static func buildBlock<Summary>(_ block: Summary) -> Summary
    where Summary: ParameterSummary, Intent == Summary.Intent { block }
}

public protocol _ParameterSummarySwitchCase {
    associatedtype Intent: AppIntent
    associatedtype Value: _IntentValue
    associatedtype Summary: ParameterSummary
}

public struct ParameterSummaryCaseCondition<Intent: AppIntent, Value: _IntentValue, Summary: ParameterSummary>: _ParameterSummarySwitchCase {
    private let value: [Value]
    private let parameterSummary: Summary

    public init(_ value: Value, @ParameterSummaryBuilder<Intent> _ parameterSummary: () -> Summary) {
        self.init([value], parameterSummary)
    }

    public init(_ value: [Value], @ParameterSummaryBuilder<Intent> _ parameterSummary: () -> Summary) {
        self.value = value
        self.parameterSummary = parameterSummary()
    }
}

public struct ParameterSummaryDefaultCaseCondition<Intent: AppIntent, Value: _IntentValue, Summary: ParameterSummary>: _ParameterSummarySwitchCase {
    private let parameterSummary: Summary

    public init(@ParameterSummaryBuilder<Intent> _ parameterSummary: () -> Summary) {
        self.parameterSummary = parameterSummary()
    }
}

public struct ParameterSummaryTupleCaseCondition<Intent: AppIntent, Value: _IntentValue, ValueType>: _ParameterSummarySwitchCase {
    public typealias Summary = Never
    private let value: ValueType

    init(_ value: ValueType) { self.value = value }
}

@resultBuilder
public enum ParameterSummaryCaseBuilder<Intent: AppIntent, Value: _IntentValue> {
    public static func buildExpression<Condition>(_ expression: Condition) -> Condition
    where Condition: _ParameterSummarySwitchCase, Condition.Intent == Intent, Condition.Value == Value { expression }
}

public struct ParameterSummarySwitchCondition<Intent: AppIntent, Value: _IntentValue, CaseCondition: _ParameterSummarySwitchCase>: ParameterSummary {
    public enum WidgetFamily: Hashable {
        case widgetFamily
    }

    /// nil when it is the widget's family that is looked at
    private let parameterKeyPath: KeyPath<Intent, IntentParameter<Value>>?
    private let cases: CaseCondition

    public init(_ keyPath: KeyPath<Intent, IntentParameter<Value>>,
                @ParameterSummaryCaseBuilder<Intent, Value> _ builder: () -> CaseCondition) {
        parameterKeyPath = keyPath
        cases = builder()
    }

    public init(_ widgetFamily: WidgetFamily,
                @ParameterSummaryCaseBuilder<Intent, IntentWidgetFamily> _ builder: () -> CaseCondition)
    where Value == IntentWidgetFamily {
        parameterKeyPath = nil
        cases = builder()
    }
}

public enum HasValueComparisonOperator: Hashable {
    case hasNoValue
    case hasAnyValue
}

public enum EquatableComparisonOperator: Hashable {
    case notEqualTo
    case equalTo
}

public enum OneOfComparisonOperator: Hashable {
    case oneOf
}

public enum ComparableComparisonOperator: Hashable {
    case lessThan
    case lessThanOrEqualTo
    case greaterThan
    case greaterThanOrEqualTo
}

public enum StringComparisonOperator: Hashable {
    case doesNotContain
    case contains
    case hasPrefix
    case hasSuffix
}

public struct ParameterSummaryWhenCondition<Intent: AppIntent, WhenCondition: ParameterSummary, Otherwise: ParameterSummary>: ParameterSummary {
    enum Subject {
        case value(AnyKeyPath)
        case identifier(AnyKeyPath)
        case widgetFamily
    }

    private let subject: Subject
    private let comparisonOperator: Any
    private let comparedValue: Any?
    private let whenCondition: WhenCondition
    private let otherwiseCondition: Otherwise

    private init(_ subject: Subject, _ comparisonOperator: Any, _ comparedValue: Any?, _ when: WhenCondition, _ otherwise: Otherwise) {
        self.subject = subject
        self.comparisonOperator = comparisonOperator
        self.comparedValue = comparedValue
        whenCondition = when
        otherwiseCondition = otherwise
    }

    public init<Parameter>(_ keyPath: KeyPath<Intent, Parameter>, _ comparisonOperator: HasValueComparisonOperator,
                          @ParameterSummaryBuilder<Intent> _ when: () -> WhenCondition,
                          @ParameterSummaryBuilder<Intent> otherwise: () -> Otherwise)
    where Parameter: AnyIntentValue {
        self.init(.value(keyPath), comparisonOperator, nil, when(), otherwise())
    }

    public init<ValueType, Parameter>(_ keyPath: KeyPath<Intent, Parameter>, _ comparisonOperator: EquatableComparisonOperator, _ value: ValueType,
                          @ParameterSummaryBuilder<Intent> _ when: () -> WhenCondition,
                          @ParameterSummaryBuilder<Intent> otherwise: () -> Otherwise)
    where ValueType: Equatable, ValueType == Parameter.Value, Parameter: AnyIntentValue {
        self.init(.value(keyPath), comparisonOperator, value, when(), otherwise())
    }

    public init<ValueType, Parameter>(_ keyPath: KeyPath<Intent, Parameter>, _ comparisonOperator: EquatableComparisonOperator, _ value: ValueType.ValueType,
                          @ParameterSummaryBuilder<Intent> _ when: () -> WhenCondition,
                          @ParameterSummaryBuilder<Intent> otherwise: () -> Otherwise)
    where ValueType: ExpressibleByNilLiteral, ValueType == Parameter.Value, Parameter: AnyIntentValue, ValueType.ValueType: Equatable {
        self.init(.value(keyPath), comparisonOperator, value, when(), otherwise())
    }

    public init<ValueType, Parameter>(_ keyPath: KeyPath<Intent, Parameter>, _ comparisonOperator: OneOfComparisonOperator, _ values: [ValueType.ValueType],
                          @ParameterSummaryBuilder<Intent> _ when: () -> WhenCondition,
                          @ParameterSummaryBuilder<Intent> otherwise: () -> Otherwise)
    where ValueType == Parameter.Value, Parameter: AnyIntentValue, ValueType.ValueType: Equatable {
        self.init(.value(keyPath), comparisonOperator, values, when(), otherwise())
    }

    public init<ValueType, Parameter>(_ keyPath: KeyPath<Intent, Parameter>, _ comparisonOperator: ComparableComparisonOperator, _ value: ValueType,
                          @ParameterSummaryBuilder<Intent> _ when: () -> WhenCondition,
                          @ParameterSummaryBuilder<Intent> otherwise: () -> Otherwise)
    where ValueType: Comparable, ValueType == Parameter.Value, Parameter: AnyIntentValue {
        self.init(.value(keyPath), comparisonOperator, value, when(), otherwise())
    }

    public init<Value, Parameter>(_ keyPath: KeyPath<Intent, Parameter>, _ comparisonOperator: ComparableComparisonOperator, _ value: Value.ValueType,
                          @ParameterSummaryBuilder<Intent> _ when: () -> WhenCondition,
                          @ParameterSummaryBuilder<Intent> otherwise: () -> Otherwise)
    where Value: ExpressibleByNilLiteral, Value == Parameter.Value, Parameter: AnyIntentValue, Value.ValueType: Comparable {
        self.init(.value(keyPath), comparisonOperator, value, when(), otherwise())
    }

    public init<Parameter>(_ keyPath: KeyPath<Intent, Parameter>, identifier comparisonOperator: OneOfComparisonOperator, _ values: [String],
                          @ParameterSummaryBuilder<Intent> _ when: () -> WhenCondition,
                          @ParameterSummaryBuilder<Intent> otherwise: () -> Otherwise)
    where Parameter: AnyIntentValue, Parameter.Value.ValueType: AppEntity {
        self.init(.identifier(keyPath), comparisonOperator, values, when(), otherwise())
    }

    public init<Parameter>(_ keyPath: KeyPath<Intent, Parameter>, identifier comparisonOperator: OneOfComparisonOperator, _ values: [Parameter.Value.ValueType.ID],
                          @ParameterSummaryBuilder<Intent> _ when: () -> WhenCondition,
                          @ParameterSummaryBuilder<Intent> otherwise: () -> Otherwise)
    where Parameter: AnyIntentValue, Parameter.Value.ValueType: AppEntity, Parameter.Value.ValueType.ID == Int {
        self.init(.identifier(keyPath), comparisonOperator, values, when(), otherwise())
    }

    public init<Parameter>(_ keyPath: KeyPath<Intent, Parameter>, identifier comparisonOperator: EquatableComparisonOperator, _ value: String,
                          @ParameterSummaryBuilder<Intent> _ when: () -> WhenCondition,
                          @ParameterSummaryBuilder<Intent> otherwise: () -> Otherwise)
    where Parameter: AnyIntentValue, Parameter.Value.ValueType: AppEntity {
        self.init(.identifier(keyPath), comparisonOperator, value, when(), otherwise())
    }

    public init<Parameter>(_ keyPath: KeyPath<Intent, Parameter>, identifier comparisonOperator: EquatableComparisonOperator, _ value: Parameter.Value.ValueType.ID,
                          @ParameterSummaryBuilder<Intent> _ when: () -> WhenCondition,
                          @ParameterSummaryBuilder<Intent> otherwise: () -> Otherwise)
    where Parameter: AnyIntentValue, Parameter.Value.ValueType: AppEntity, Parameter.Value.ValueType.ID == Int {
        self.init(.identifier(keyPath), comparisonOperator, value, when(), otherwise())
    }

    public init<IntentType, Parameter>(_ keyPath: KeyPath<IntentType, Parameter>, identifier comparisonOperator: StringComparisonOperator, _ value: String,
                          @ParameterSummaryBuilder<Intent> _ when: () -> WhenCondition,
                          @ParameterSummaryBuilder<Intent> otherwise: () -> Otherwise)
    where IntentType: AppIntent, Parameter: AnyIntentValue, Parameter.Value.ValueType: AppEntity {
        self.init(.identifier(keyPath), comparisonOperator, value, when(), otherwise())
    }

    public init<IntentType, Parameter>(_ keyPath: KeyPath<IntentType, Parameter>, identifier comparisonOperator: ComparableComparisonOperator, _ value: Parameter.Value.ValueType.ID,
                          @ParameterSummaryBuilder<Intent> _ when: () -> WhenCondition,
                          @ParameterSummaryBuilder<Intent> otherwise: () -> Otherwise)
    where IntentType: AppIntent, Parameter: AnyIntentValue, Parameter.Value.ValueType: AppEntity, Parameter.Value.ValueType.ID == Int {
        self.init(.identifier(keyPath), comparisonOperator, value, when(), otherwise())
    }

    public init<Parameter>(_ keyPath: KeyPath<Intent, Parameter>, identifier comparisonOperator: StringComparisonOperator, _ value: String,
                          @ParameterSummaryBuilder<Intent> _ when: () -> WhenCondition,
                          @ParameterSummaryBuilder<Intent> otherwise: () -> Otherwise)
    where Parameter: AnyIntentValue, Parameter.Value.ValueType: AppEntity {
        self.init(.identifier(keyPath), comparisonOperator, value, when(), otherwise())
    }

    public init<Parameter>(_ keyPath: KeyPath<Intent, Parameter>, identifier comparisonOperator: ComparableComparisonOperator, _ value: Parameter.Value.ValueType.ID,
                          @ParameterSummaryBuilder<Intent> _ when: () -> WhenCondition,
                          @ParameterSummaryBuilder<Intent> otherwise: () -> Otherwise)
    where Parameter: AnyIntentValue, Parameter.Value.ValueType: AppEntity, Parameter.Value.ValueType.ID == Int {
        self.init(.identifier(keyPath), comparisonOperator, value, when(), otherwise())
    }

    public init(widgetFamily comparisonOperator: OneOfComparisonOperator, _ values: [IntentWidgetFamily],
                          @ParameterSummaryBuilder<Intent> _ when: () -> WhenCondition,
                          @ParameterSummaryBuilder<Intent> otherwise: () -> Otherwise) {
        self.init(.widgetFamily, comparisonOperator, values, when(), otherwise())
    }

    public init(widgetFamily comparisonOperator: EquatableComparisonOperator, _ value: IntentWidgetFamily,
                          @ParameterSummaryBuilder<Intent> _ when: () -> WhenCondition,
                          @ParameterSummaryBuilder<Intent> otherwise: () -> Otherwise) {
        self.init(.widgetFamily, comparisonOperator, value, when(), otherwise())
    }
}

extension ParameterSummaryWhenCondition: CustomReflectable {
    public var customMirror: Mirror {
        Mirror(self, children: [:], displayStyle: .struct)
    }
}
