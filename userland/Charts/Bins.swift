// SPDX-License-Identifier: MIT OR Apache-2.0
// Round thresholds for numbers and dates, for axes and for binning (docs/design/CHARTS.md has the
// measurements that these follow).
import Foundation

/// The steps between round numbers: 1, 2 and 5 of each power of ten, and 25, 250 and so on.
enum RoundSteps {
    /// The step that divides the range into the number of parts nearest to the wanted one;
    /// the smaller step when two are as near.
    static func step(_ low: Double, _ high: Double, desiredCount: Int, minimum: Double = 0) -> Double? {
        step(low, high, wanted: Double(max(desiredCount, 1)), minimum: minimum)
    }

    static func step(_ low: Double, _ high: Double, wanted: Double, minimum: Double, parts: ((Double) -> Double)? = nil) -> Double? {
        let length = high - low
        guard length > 0, length.isFinite else { return nil }
        let magnitude = Int(log10(length / max(wanted, 1)).rounded(.down))
        var best: (step: Double, distance: Double)?
        for power in (magnitude - 1)...(magnitude + 2) {
            for digits in [1.0, 2, 2.5, 5] where digits != 2.5 || power >= 1 {
                let step = scaled(digits, power)
                guard step >= minimum else { continue }
                let distance = abs((parts?(step) ?? count(low, high, step)) - wanted)
                if best == nil || distance < best!.distance { best = (step, distance) }
            }
        }
        return best?.step ?? (minimum > 0 ? minimum : nil)
    }

    private static func scaled(_ digits: Double, _ power: Int) -> Double {
        power >= 0 ? digits * pow(10, Double(power)) : digits / pow(10, Double(-power))
    }

    static func count(_ low: Double, _ high: Double, _ step: Double) -> Double { up(high / step) - down(low / step) }

    /// Rounding that a value a hair off a whole number doesn't notice.
    static func down(_ value: Double) -> Double { let whole = value.rounded(); return abs(value - whole) < 1e-9 * max(1, abs(whole)) ? whole : value.rounded(.down) }
    static func up(_ value: Double) -> Double { let whole = value.rounded(); return abs(value - whole) < 1e-9 * max(1, abs(whole)) ? whole : value.rounded(.up) }

    /// The multiples of the step from the one at or below the range to the one at or above it.
    static func values(_ low: Double, _ high: Double, step: Double) -> [Double] {
        let first = down(low / step), last = up(high / step)
        guard last >= first, last - first < 100_000 else { return [] }
        return (0...Int(last - first)).map { (first + Double($0)) * step }
    }
}

/// The steps between round dates.
struct DateStep {
    var component: Calendar.Component
    var count: Int
    /// about how long it is
    var seconds: Double

    static let all: [DateStep] = {
        let day = 86400.0, year = 365.2425 * day, month = year / 12
        var steps = [1, 5, 15, 30].map { DateStep(component: .second, count: $0, seconds: Double($0)) }
        steps += [1, 5, 15, 30].map { DateStep(component: .minute, count: $0, seconds: Double($0) * 60) }
        steps += [1, 3, 6, 12].map { DateStep(component: .hour, count: $0, seconds: Double($0) * 3600) }
        steps += [1, 2].map { DateStep(component: .day, count: $0, seconds: Double($0) * day) }
        steps += [1, 2].map { DateStep(component: .weekOfYear, count: $0, seconds: Double($0) * 7 * day) }
        steps += [1, 2, 3, 6].map { DateStep(component: .month, count: $0, seconds: Double($0) * month) }
        for power in 0..<6 { steps += [1, 2, 5].map { let years = $0 * Int(pow(10, Double(power))); return DateStep(component: .year, count: years, seconds: Double(years) * year) } }
        return steps
    }()

    /// The step that makes about as many bins as are wanted.
    static func best(_ low: Date, _ high: Date, desiredCount: Int, calendar: Calendar) -> DateStep {
        let length = high.timeIntervalSince(low), wanted = max(desiredCount, 1)
        var best: (step: DateStep, distance: Int)?
        for step in all where length / step.seconds < 20 * Double(wanted) {
            let distance = abs(step.values(low, high, calendar: calendar).count - 1 - wanted)
            if best == nil || distance < best!.distance { best = (step, distance) }
        }
        return best?.step ?? all[all.count - 1]
    }

    /// Dates a step apart, from the unit that the range begins in to the first at or after its end.
    func values(_ low: Date, _ high: Date, calendar: Calendar, inYear: Bool = true) -> [Date] {
        var start = calendar.dateInterval(of: component, for: low)?.start ?? low
        if component == .month, count > 1, inYear {
            // quarters and halves are the year's in bins, and an axis's own
            let month = calendar.component(.month, from: start)
            start = calendar.date(byAdding: .month, value: -((month - 1) % count), to: start) ?? start
        }
        var dates = [start], index = 1
        while dates[dates.count - 1] < high || dates.count == 1, dates.count < 100_000 {
            guard let next = calendar.date(byAdding: component, value: count * index, to: start), next > dates[dates.count - 1] else { break }
            dates.append(next)
            index += 1
        }
        return dates
    }
}

public struct ChartBinRange<Bound>: RangeExpression where Bound: Comparable {
    public let lowerBound: Bound
    public let upperBound: Bound
    /// whether the upper bound belongs to it, as it does in the last bin
    let isClosed: Bool

    public func contains(_ element: Bound) -> Bool {
        element >= lowerBound && (isClosed ? element <= upperBound : element < upperBound)
    }

    public func relative<C>(to collection: C) -> Range<Bound> where Bound == C.Index, C: Collection {
        lowerBound..<(isClosed ? collection.index(after: upperBound) : upperBound)
    }
}

extension ChartBinRange: Equatable where Bound: Equatable {}
extension ChartBinRange: Hashable where Bound: Hashable {}
extension ChartBinRange: Sendable where Bound: Sendable {}

/// The bin that a value is in: the first for those before it, the last for those after.
private func binIndex<Value: Comparable>(_ value: Value, _ thresholds: [Value]) -> Int {
    var low = 0, high = thresholds.count
    while low < high {
        let middle = (low + high) / 2
        if thresholds[middle] <= value { low = middle + 1 } else { high = middle }
    }
    return min(max(low - 1, 0), max(thresholds.count - 2, 0))
}

/// How many bins a number of values is given.
private func binCount(_ count: Int) -> Int { max(1, Int(log2(Double(max(count, 1))))) }

public struct DateBins {
    public var thresholds: [Date] { dates }
    private let dates: [Date]

    public init(thresholds: [Date]) { dates = thresholds }

    public init(timeInterval: TimeInterval, range: ClosedRange<Date>) {
        var dates = [range.lowerBound]
        while dates[dates.count - 1] < range.upperBound { dates.append(range.lowerBound + timeInterval * Double(dates.count)) }
        self.dates = dates
    }

    public init(unit: Calendar.Component, by stride: Int = 1, range: ClosedRange<Date>, calendar: Calendar = .autoupdatingCurrent) {
        var dates = [calendar.dateInterval(of: unit, for: range.lowerBound)?.start ?? range.lowerBound]
        while dates[dates.count - 1] < range.upperBound || dates.count == 1 {
            guard let next = calendar.date(byAdding: unit, value: stride * dates.count, to: dates[0]), next > dates[dates.count - 1] else { break }
            dates.append(next)
        }
        self.dates = dates
    }

    public init(range: ClosedRange<Date>, desiredCount: Int = 10, calendar: Calendar = .autoupdatingCurrent) {
        guard range.lowerBound < range.upperBound else {
            dates = DateStep(component: .minute, count: 1, seconds: 60).values(range.lowerBound, range.upperBound, calendar: calendar)
            return
        }
        dates = DateStep.best(range.lowerBound, range.upperBound, desiredCount: desiredCount, calendar: calendar).values(range.lowerBound, range.upperBound, calendar: calendar)
    }

    public init(data: [Date], desiredCount: Int? = nil, calendar: Calendar = .autoupdatingCurrent) {
        guard let low = data.min(), let high = data.max() else {
            let zero = Date(timeIntervalSinceReferenceDate: 0)
            self.init(thresholds: [zero, zero + 1])
            return
        }
        self.init(range: low...high, desiredCount: desiredCount ?? binCount(data.count), calendar: calendar)
    }

    public subscript(position: Int) -> ChartBinRange<Date> {
        ChartBinRange(lowerBound: dates[position], upperBound: dates[position + 1], isClosed: position == dates.count - 2)
    }

    public func index(for value: Date) -> Int { binIndex(value, dates) }
    public func index(after i: Int) -> Int { i + 1 }
    public var startIndex: Int { 0 }
    public var endIndex: Int { Swift.max(dates.count - 1, 0) }
}

extension DateBins: Collection {}
extension DateBins: Equatable {}

public struct NumberBins<Value> where Value: Comparable, Value: Numeric {
    public var thresholds: [Value] { numbers }
    private let numbers: [Value]

    public init(thresholds: [Value]) { numbers = thresholds }

    public init(size: Value, range: ClosedRange<Value>) where Value: BinaryFloatingPoint {
        numbers = RoundSteps.values(Double(range.lowerBound), Double(range.upperBound), step: Double(size)).map { Value($0) }
    }

    public init(size: Value, range: ClosedRange<Value>) where Value: BinaryInteger {
        numbers = RoundSteps.values(Double(range.lowerBound), Double(range.upperBound), step: Double(size)).map { Value($0) }
    }

    public init(range: ClosedRange<Value>, count: Int) where Value: BinaryFloatingPoint {
        let size = (range.upperBound - range.lowerBound) / Value(count)
        numbers = (0...count).map { range.lowerBound + size * Value($0) }
    }

    /// The range has to be divisible by the count.
    public init(range: ClosedRange<Value>, count: Int) where Value: BinaryInteger {
        let length = range.upperBound - range.lowerBound
        precondition(length % Value(count) == 0, "a range of whole numbers can only be divided evenly")
        numbers = (0...count).map { range.lowerBound + length / Value(count) * Value($0) }
    }

    public init(range: ClosedRange<Value>, desiredCount: Int = 10, minimumStride: Value = 0) where Value: BinaryFloatingPoint {
        let low = Double(range.lowerBound), high = Double(range.upperBound)
        let step = RoundSteps.step(low, high, desiredCount: desiredCount, minimum: Double(minimumStride))
        numbers = step.map { RoundSteps.values(low, high, step: $0).map { Value($0) } } ?? []
    }

    public init(range: ClosedRange<Value>, desiredCount: Int = 10, minimumStride: Value = 0) where Value: BinaryInteger {
        let low = Double(range.lowerBound), high = Double(range.upperBound)
        let step = RoundSteps.step(low, high, desiredCount: desiredCount, minimum: Swift.max(1, Double(minimumStride)))
        numbers = step.map { RoundSteps.values(low, high, step: $0).map { Value($0) } } ?? []
    }

    public init(data: [Value], desiredCount: Int? = nil, minimumStride: Value = 0) where Value: BinaryFloatingPoint {
        guard let low = data.min(), let high = data.max() else { self.init(thresholds: [0, 1]); return }
        self.init(range: low...high, desiredCount: desiredCount ?? binCount(data.count), minimumStride: minimumStride)
    }

    public init(data: [Value], desiredCount: Int? = nil, minimumStride: Value = 0) where Value: BinaryInteger {
        guard let low = data.min(), let high = data.max() else { self.init(thresholds: [0, 1]); return }
        self.init(range: low...high, desiredCount: desiredCount ?? binCount(data.count), minimumStride: minimumStride)
    }

    public subscript(position: Int) -> ChartBinRange<Value> {
        ChartBinRange(lowerBound: numbers[position], upperBound: numbers[position + 1], isClosed: position == numbers.count - 2)
    }

    public func index(for value: Value) -> Int { binIndex(value, numbers) }
    public func index(after i: Int) -> Int { i + 1 }
    public var startIndex: Int { 0 }
    public var endIndex: Int { Swift.max(numbers.count - 1, 0) }
}

extension NumberBins: Collection {}
extension NumberBins: Equatable {}
