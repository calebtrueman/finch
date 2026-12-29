// SPDX-License-Identifier: MIT OR Apache-2.0
// What can be plotted: numbers, dates and names, and the types that turn into one of them.
import Foundation
import SwiftUI

/// A plotted value in the form that the chart works with.
enum Datum: Hashable, Sendable {
    case number(Double)
    /// seconds since the reference date
    case date(Double)
    case name(String)

    var scalar: Double? {
        switch self {
        case .number(let value), .date(let value): value
        case .name: nil
        }
    }

    var name: String? { if case .name(let name) = self { name } else { nil } }
    var isDate: Bool { if case .date = self { true } else { false } }

    /// The same kind of value with another number in it.
    func with(_ scalar: Double) -> Datum {
        switch self {
        case .date: .date(scalar)
        default: .number(scalar)
        }
    }
}

public protocol Plottable {
    associatedtype PrimitivePlottable: PrimitivePlottableProtocol
    var primitivePlottable: Self.PrimitivePlottable { get }
    init?(primitivePlottable: Self.PrimitivePlottable)
}

public protocol PrimitivePlottableProtocol: Plottable where Self == Self.PrimitivePlottable {
    static var _primitivePlottableKind: _PrimitivePlottableKind<Self> { get }
}

extension PrimitivePlottableProtocol {
    public var primitivePlottable: Self { self }
    public init?(primitivePlottable: Self.PrimitivePlottable) { self = primitivePlottable }
}

/// How a primitive value becomes a datum, and a datum the value again.
public struct _PrimitivePlottableKind<Value> where Value: PrimitivePlottableProtocol {
    let encode: (Value) -> Datum
    let decode: (Datum) -> Value?
    var isInteger = false

    static func real(_ encode: @escaping (Value) -> Double, _ decode: @escaping (Double) -> Value) -> Self {
        Self(encode: { .number(encode($0)) }, decode: { $0.scalar.map(decode) })
    }

    static func integer<I: FixedWidthInteger>(_ type: I.Type) -> Self where Value == I {
        Self(encode: { .number(Double($0)) },
             decode: { if let value = $0.scalar, value.isFinite, let whole = I(exactly: value.rounded()) { whole } else { nil } },
             isInteger: true)
    }
}

extension Plottable {
    var datum: Datum { PrimitivePlottable._primitivePlottableKind.encode(primitivePlottable) }

    static func from(_ datum: Datum) -> Self? {
        PrimitivePlottable._primitivePlottableKind.decode(datum).flatMap { Self(primitivePlottable: $0) }
    }

    static var plotsIntegers: Bool { PrimitivePlottable._primitivePlottableKind.isInteger }
}

extension Plottable where Self: RawRepresentable, Self.RawValue == String {
    public var primitivePlottable: String { rawValue }
    public init?(primitivePlottable: Self.RawValue) { self.init(rawValue: primitivePlottable) }
}

extension Never: PrimitivePlottableProtocol {
    public static var _primitivePlottableKind: _PrimitivePlottableKind<Never> { .init(encode: { _ -> Datum in }, decode: { _ in nil }) }
    public var primitivePlottable: Never { fatalError() }
    public init?(primitivePlottable: Never) { return nil }
}

extension Double: Plottable, PrimitivePlottableProtocol {
    public static var _primitivePlottableKind: _PrimitivePlottableKind<Double> { .real({ $0 }, { $0 }) }
}

extension String: Plottable, PrimitivePlottableProtocol {
    public static var _primitivePlottableKind: _PrimitivePlottableKind<String> { .init(encode: { .name($0) }, decode: { $0.name }) }
}

extension Date: Plottable, PrimitivePlottableProtocol {
    public static var _primitivePlottableKind: _PrimitivePlottableKind<Date> {
        .init(encode: { .date($0.timeIntervalSinceReferenceDate) },
              decode: { $0.scalar.map { Date(timeIntervalSinceReferenceDate: $0) } })
    }
}

extension Float16: PrimitivePlottableProtocol {
    public static var _primitivePlottableKind: _PrimitivePlottableKind<Float16> { .real({ Double($0) }, { Float16($0) }) }
}

extension Float: PrimitivePlottableProtocol {
    public static var _primitivePlottableKind: _PrimitivePlottableKind<Float> { .real({ Double($0) }, { Float($0) }) }
}

extension Decimal: Plottable {
    public var primitivePlottable: Double { NSDecimalNumber(decimal: self).doubleValue }
    public init?(primitivePlottable: Double) { self.init(primitivePlottable) }
}

extension Int: PrimitivePlottableProtocol {
    public var primitivePlottable: Int { self }
    public init?(primitivePlottable: Int) { self = primitivePlottable }
    public static var _primitivePlottableKind: _PrimitivePlottableKind<Int> { .integer(Int.self) }
}

extension Int8: PrimitivePlottableProtocol {
    public static var _primitivePlottableKind: _PrimitivePlottableKind<Int8> { .integer(Int8.self) }
}

extension Int16: PrimitivePlottableProtocol {
    public var primitivePlottable: Int16 { self }
    public init?(primitivePlottable: Int16) { self = primitivePlottable }
    public static var _primitivePlottableKind: _PrimitivePlottableKind<Int16> { .integer(Int16.self) }
}

extension Int32: PrimitivePlottableProtocol {
    public static var _primitivePlottableKind: _PrimitivePlottableKind<Int32> { .integer(Int32.self) }
}

extension Int64: PrimitivePlottableProtocol {
    public var primitivePlottable: Int64 { self }
    public init?(primitivePlottable: Int64) { self = primitivePlottable }
    public static var _primitivePlottableKind: _PrimitivePlottableKind<Int64> { .integer(Int64.self) }
}

extension UInt: PrimitivePlottableProtocol {
    public static var _primitivePlottableKind: _PrimitivePlottableKind<UInt> { .integer(UInt.self) }
}

extension UInt8: PrimitivePlottableProtocol {
    public var primitivePlottable: UInt8 { self }
    public init?(primitivePlottable: UInt8) { self = primitivePlottable }
    public static var _primitivePlottableKind: _PrimitivePlottableKind<UInt8> { .integer(UInt8.self) }
}

extension UInt16: PrimitivePlottableProtocol {
    public static var _primitivePlottableKind: _PrimitivePlottableKind<UInt16> { .integer(UInt16.self) }
}

extension UInt32: PrimitivePlottableProtocol {
    public static var _primitivePlottableKind: _PrimitivePlottableKind<UInt32> { .integer(UInt32.self) }
}

extension UInt64: PrimitivePlottableProtocol {
    public static var _primitivePlottableKind: _PrimitivePlottableKind<UInt64> { .integer(UInt64.self) }
}

/// A calendar unit that a date stands for the whole of.
struct DateUnit {
    var component: Calendar.Component
    var calendar: Calendar

    init(_ component: Calendar.Component, _ calendar: Calendar?) {
        self.component = component
        self.calendar = calendar ?? .autoupdatingCurrent
    }

    func interval(_ seconds: Double) -> (Double, Double) {
        let date = Date(timeIntervalSinceReferenceDate: seconds)
        guard let interval = calendar.dateInterval(of: component, for: date) else { return (seconds, seconds) }
        return (interval.start.timeIntervalSinceReferenceDate, interval.end.timeIntervalSinceReferenceDate)
    }
}

/// What a mark plots on one of its channels.
struct Plotted {
    var label: Text
    var start: Datum
    /// where a range or a calendar unit ends
    var end: Datum?
    var isInteger = false

    /// The value's own place: the middle of a range.
    var middle: Datum {
        guard let end, let a = start.scalar, let b = end.scalar else { return start }
        return start.with((a + b) / 2)
    }
}

public struct PlottableValue<Value> where Value: Plottable {
    var plotted: Plotted

    init(_ label: Text, _ start: Datum, _ end: Datum? = nil) {
        plotted = Plotted(label: label, start: start, end: end, isInteger: Value.plotsIntegers)
    }
}

extension PlottableValue {
    public static func value(_ labelKey: LocalizedStringKey, _ value: Value) -> PlottableValue<Value> { .value(Text(labelKey), value) }

    @_disfavoredOverload @_alwaysEmitIntoClient public static func value(_ labelResource: LocalizedStringResource, _ value: Value) -> PlottableValue<Value> {
        PlottableValue.value(Text(labelResource), value)
    }

    @_disfavoredOverload public static func value<S>(_ label: S, _ value: Value) -> PlottableValue<Value> where S: StringProtocol {
        .value(Text(label), value)
    }

    public static func value(_ label: Text, _ value: Value) -> PlottableValue<Value> { .init(label, value.datum) }
}

extension PlottableValue {
    public static func value(_ labelKey: LocalizedStringKey, _ range: Range<Value>) -> PlottableValue<Value> where Value: Comparable {
        .value(Text(labelKey), range)
    }

    @_disfavoredOverload @_alwaysEmitIntoClient public static func value(_ labelResource: LocalizedStringResource, _ range: Range<Value>) -> PlottableValue<Value> where Value: Comparable {
        PlottableValue.value(Text(labelResource), range)
    }

    @_disfavoredOverload public static func value<S>(_ label: S, _ range: Range<Value>) -> PlottableValue<Value> where Value: Comparable, S: StringProtocol {
        .value(Text(label), range)
    }

    public static func value(_ label: Text, _ range: Range<Value>) -> PlottableValue<Value> where Value: Comparable {
        .init(label, range.lowerBound.datum, range.upperBound.datum)
    }
}

extension PlottableValue {
    public static func value(_ labelKey: LocalizedStringKey, _ range: ChartBinRange<Value>) -> PlottableValue<Value> where Value: Comparable {
        .value(Text(labelKey), range)
    }

    @_disfavoredOverload @_alwaysEmitIntoClient public static func value(_ labelResource: LocalizedStringResource, _ range: ChartBinRange<Value>) -> PlottableValue<Value> where Value: Comparable {
        PlottableValue.value(Text(labelResource), range.lowerBound ..< range.upperBound)
    }

    @_disfavoredOverload public static func value<S>(_ label: S, _ range: ChartBinRange<Value>) -> PlottableValue<Value> where Value: Comparable, S: StringProtocol {
        .value(Text(label), range)
    }

    public static func value(_ label: Text, _ range: ChartBinRange<Value>) -> PlottableValue<Value> where Value: Comparable {
        .init(label, range.lowerBound.datum, range.upperBound.datum)
    }
}

extension PlottableValue {
    public static func value(_ labelKey: LocalizedStringKey, _ date: Date, unit: Calendar.Component, calendar: Calendar? = nil) -> PlottableValue<Value> where Value == Date {
        .value(Text(labelKey), date, unit: unit, calendar: calendar)
    }

    @_disfavoredOverload @_alwaysEmitIntoClient public static func value(_ labelResource: LocalizedStringResource, _ date: Date, unit: Calendar.Component, calendar: Calendar? = nil) -> PlottableValue<Value> where Value == Date {
        PlottableValue.value(Text(labelResource), date, unit: unit, calendar: calendar)
    }

    @_disfavoredOverload public static func value<S>(_ label: S, _ date: Date, unit: Calendar.Component, calendar: Calendar? = nil) -> PlottableValue<Value> where Value == Date, S: StringProtocol {
        .value(Text(label), date, unit: unit, calendar: calendar)
    }

    public static func value(_ label: Text, _ date: Date, unit: Calendar.Component, calendar: Calendar? = nil) -> PlottableValue<Value> where Value == Date {
        let (start, end) = DateUnit(unit, calendar).interval(date.timeIntervalSinceReferenceDate)
        return .init(label, .date(start), .date(end))
    }
}

/// A value read from each element of the data that a whole plot is made of.
public struct PlottableProjection<DataElement, DataValue> where DataValue: Plottable {
    let plotted: (DataElement) -> Plotted

    init(_ label: Text, _ start: @escaping (DataElement) -> Datum, _ end: ((DataElement) -> Datum)? = nil) {
        plotted = { Plotted(label: label, start: start($0), end: end?($0), isInteger: DataValue.plotsIntegers) }
    }

    init(_ label: Text, _ date: @escaping (DataElement) -> Datum, _ unit: DateUnit) {
        plotted = {
            let datum = date($0)
            let (start, end) = unit.interval(datum.scalar ?? 0)
            return Plotted(label: label, start: .date(start), end: .date(end))
        }
    }
}

extension PlottableProjection {
    public static func value(_ label: Text, _ value: KeyPath<DataElement, DataValue>) -> PlottableProjection<DataElement, DataValue> {
        .init(label, { $0[keyPath: value].datum })
    }

    @_disfavoredOverload public static func value(_ label: some StringProtocol, _ value: KeyPath<DataElement, DataValue>) -> PlottableProjection<DataElement, DataValue> {
        .value(Text(label), value)
    }

    public static func value(_ labelKey: LocalizedStringKey, _ value: KeyPath<DataElement, DataValue>) -> PlottableProjection<DataElement, DataValue> {
        .value(Text(labelKey), value)
    }

    @_disfavoredOverload @_alwaysEmitIntoClient public static func value(_ labelResource: LocalizedStringResource, _ value: KeyPath<DataElement, DataValue>) -> PlottableProjection<DataElement, DataValue> {
        PlottableProjection.value(Text(labelResource), value)
    }

    public static func value(_ label: Text, _ start: KeyPath<DataElement, DataValue>, _ end: KeyPath<DataElement, DataValue>) -> PlottableProjection<DataElement, DataValue> where DataValue: Comparable {
        .init(label, { $0[keyPath: start].datum }, { $0[keyPath: end].datum })
    }

    @_disfavoredOverload public static func value(_ label: some StringProtocol, _ start: KeyPath<DataElement, DataValue>, _ end: KeyPath<DataElement, DataValue>) -> PlottableProjection<DataElement, DataValue> where DataValue: Comparable {
        .value(Text(label), start, end)
    }

    public static func value(_ labelKey: LocalizedStringKey, _ start: KeyPath<DataElement, DataValue>, _ end: KeyPath<DataElement, DataValue>) -> PlottableProjection<DataElement, DataValue> where DataValue: Comparable {
        .value(Text(labelKey), start, end)
    }

    @_disfavoredOverload @_alwaysEmitIntoClient public static func value(_ labelResource: LocalizedStringResource, _ start: KeyPath<DataElement, DataValue>, _ end: KeyPath<DataElement, DataValue>) -> PlottableProjection<DataElement, DataValue> where DataValue: Comparable {
        PlottableProjection.value(Text(labelResource), start, end)
    }
}

extension PlottableProjection where DataValue.PrimitivePlottable == Date {
    public static func value(_ label: Text, _ date: KeyPath<DataElement, DataValue>, unit: Calendar.Component, calendar: Calendar? = nil) -> PlottableProjection<DataElement, DataValue> {
        .init(label, { $0[keyPath: date].datum }, DateUnit(unit, calendar))
    }

    @_disfavoredOverload public static func value(_ label: some StringProtocol, _ date: KeyPath<DataElement, DataValue>, unit: Calendar.Component, calendar: Calendar? = nil) -> PlottableProjection<DataElement, DataValue> {
        .value(Text(label), date, unit: unit, calendar: calendar)
    }

    public static func value(_ labelKey: LocalizedStringKey, _ date: KeyPath<DataElement, DataValue>, unit: Calendar.Component, calendar: Calendar? = nil) -> PlottableProjection<DataElement, DataValue> {
        .value(Text(labelKey), date, unit: unit, calendar: calendar)
    }

    @_disfavoredOverload @_alwaysEmitIntoClient public static func value(_ labelResource: LocalizedStringResource, _ date: KeyPath<DataElement, DataValue>, unit: Calendar.Component, calendar: Calendar? = nil) -> PlottableProjection<DataElement, DataValue> {
        PlottableProjection.value(Text(labelResource), date, unit: unit, calendar: calendar)
    }
}

extension PlottableProjection {
    public static func value(_ label: Text, _ value: DataValue) -> PlottableProjection<DataElement, DataValue> {
        let datum = value.datum
        return .init(label, { _ in datum })
    }

    @_disfavoredOverload public static func value(_ label: some StringProtocol, _ value: DataValue) -> PlottableProjection<DataElement, DataValue> {
        .value(Text(label), value)
    }

    public static func value(_ labelKey: LocalizedStringKey, _ value: DataValue) -> PlottableProjection<DataElement, DataValue> {
        .value(Text(labelKey), value)
    }

    @_disfavoredOverload @_alwaysEmitIntoClient public static func value(_ labelResource: LocalizedStringResource, _ value: DataValue) -> PlottableProjection<DataElement, DataValue> {
        PlottableProjection.value(Text(labelResource), value)
    }

    public static func value(_ label: Text, _ start: DataValue, _ end: DataValue) -> PlottableProjection<DataElement, DataValue> where DataValue: Comparable {
        let from = start.datum, to = end.datum
        return .init(label, { _ in from }, { _ in to })
    }

    @_disfavoredOverload public static func value(_ label: some StringProtocol, _ start: DataValue, _ end: DataValue) -> PlottableProjection<DataElement, DataValue> where DataValue: Comparable {
        .value(Text(label), start, end)
    }

    public static func value(_ labelKey: LocalizedStringKey, _ start: DataValue, _ end: DataValue) -> PlottableProjection<DataElement, DataValue> where DataValue: Comparable {
        .value(Text(labelKey), start, end)
    }

    @_disfavoredOverload @_alwaysEmitIntoClient public static func value(_ labelResource: LocalizedStringResource, _ start: DataValue, _ end: DataValue) -> PlottableProjection<DataElement, DataValue> where DataValue: Comparable {
        PlottableProjection.value(Text(labelResource), start, end)
    }
}

extension PlottableProjection where DataValue == Date {
    public static func value(_ label: Text, _ date: DataValue, unit: Calendar.Component, calendar: Calendar? = nil) -> PlottableProjection<DataElement, DataValue> {
        let datum = date.datum
        return .init(label, { _ in datum }, DateUnit(unit, calendar))
    }

    @_disfavoredOverload public static func value(_ label: some StringProtocol, _ date: DataValue, unit: Calendar.Component, calendar: Calendar? = nil) -> PlottableProjection<DataElement, DataValue> {
        .value(Text(label), date, unit: unit, calendar: calendar)
    }

    public static func value(_ labelKey: LocalizedStringKey, _ date: DataValue, unit: Calendar.Component, calendar: Calendar? = nil) -> PlottableProjection<DataElement, DataValue> {
        .value(Text(labelKey), date, unit: unit, calendar: calendar)
    }

    @_disfavoredOverload @_alwaysEmitIntoClient public static func value(_ labelResource: LocalizedStringResource, _ date: DataValue, unit: Calendar.Component, calendar: Calendar? = nil) -> PlottableProjection<DataElement, DataValue> {
        PlottableProjection.value(Text(labelResource), date, unit: unit, calendar: calendar)
    }
}
