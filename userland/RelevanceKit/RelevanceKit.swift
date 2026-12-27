// SPDX-License-Identifier: MIT OR Apache-2.0
//
// RelevanceKit.framework: Finch's, to Apple's interface. When something an app offers (a
// widget's intent) is of use: at a date, at a place, or at a point of the day. The values are
// kept in Objective-C objects, as Apple's are; Finch suggests nothing by them yet.

public import CoreLocation
public import Foundation

@available(macOS 14.0, *)
@_originallyDefinedIn(module: "AppIntents", macOS 26.0)
public struct RelevantContext {
    let rkContext: RKRelevantContext

    public static func date(_ exact: Date) -> RelevantContext {
        RelevantContext(rkContext: RKDateRelevantContext(from: exact, to: nil, priority: .default))
    }

    @available(macOS, introduced: 14.0, deprecated: 26.0, message: "Please use date(interval:) or date(range:).")
    public static func date(from: Date, to: Date) -> RelevantContext {
        RelevantContext(rkContext: RKDateRelevantContext(from: from, to: to, priority: .default))
    }

    public static func location(_ exact: CLRegion) -> RelevantContext {
        RelevantContext(rkContext: RKLocationRelevantContext(region: exact))
    }

    public static func location(inferred: InferredLocation) -> RelevantContext {
        routine(inferred.condition.routine)
    }

    public static func sleep(_ condition: SleepCondition) -> RelevantContext { routine(condition.condition.routine) }

    public static func fitness(_ condition: FitnessCondition) -> RelevantContext { routine(condition.condition.routine) }

    public static func hardware(headphones: HeadphonesCondition) -> RelevantContext { routine(headphones.condition.routine) }

    private static func routine(_ routine: RKDailyRoutineRelevantContext.Routine) -> RelevantContext {
        RelevantContext(rkContext: RKDailyRoutineRelevantContext(routine: routine))
    }

    public struct InferredLocation {
        fileprivate enum _Condition {
            case home, work, school, commute

            var routine: RKDailyRoutineRelevantContext.Routine {
                switch self {
                case .home: .home
                case .work: .work
                case .school: .school
                case .commute: .commute
                }
            }
        }

        fileprivate let condition: _Condition

        public static var home: InferredLocation { InferredLocation(condition: .home) }
        public static var work: InferredLocation { InferredLocation(condition: .work) }
        public static var school: InferredLocation { InferredLocation(condition: .school) }
        public static var commute: InferredLocation { InferredLocation(condition: .commute) }
    }

    public struct SleepCondition {
        fileprivate enum _Condition {
            case wakeup, bedtime

            var routine: RKDailyRoutineRelevantContext.Routine { self == .wakeup ? .wakeup : .bedtime }
        }

        fileprivate let condition: _Condition

        public static var wakeup: SleepCondition { SleepCondition(condition: .wakeup) }
        public static var bedtime: SleepCondition { SleepCondition(condition: .bedtime) }
    }

    public struct FitnessCondition {
        fileprivate enum _Condition {
            case workoutActive, activityRingsIncomplete

            var routine: RKDailyRoutineRelevantContext.Routine {
                self == .workoutActive ? .workoutActive : .activityRingsIncomplete
            }
        }

        fileprivate let condition: _Condition

        public static var workoutActive: FitnessCondition { FitnessCondition(condition: .workoutActive) }
        public static var activityRingsIncomplete: FitnessCondition { FitnessCondition(condition: .activityRingsIncomplete) }
    }

    public struct HeadphonesCondition {
        fileprivate enum _Condition {
            case connected

            var routine: RKDailyRoutineRelevantContext.Routine { .headphonesConnected }
        }

        fileprivate let condition: _Condition

        public static var connected: HeadphonesCondition { HeadphonesCondition(condition: .connected) }
    }
}

@available(macOS 26.0, *)
extension RelevantContext {
    public static func date(_ exact: Date, kind: DateKind) -> RelevantContext {
        RelevantContext(rkContext: RKDateRelevantContext(from: exact, to: nil, priority: kind.kind.priority))
    }

    public static func date(interval: DateInterval, kind: DateKind) -> RelevantContext {
        RelevantContext(rkContext: RKDateRelevantContext(from: interval.start, to: interval.end, priority: kind.kind.priority))
    }

    public static func date(range: ClosedRange<Date>, kind: DateKind) -> RelevantContext {
        RelevantContext(rkContext: RKDateRelevantContext(from: range.lowerBound, to: range.upperBound, priority: kind.kind.priority))
    }

    public struct DateKind {
        fileprivate enum _Kind {
            case informational, `default`, scheduled

            var priority: RKDateRelevantContext.Priority {
                switch self {
                case .informational: .informational
                case .default: .default
                case .scheduled: .calendarEvent
                }
            }
        }

        fileprivate let kind: _Kind

        public static var informational: DateKind { DateKind(kind: .informational) }
        public static var `default`: DateKind { DateKind(kind: .default) }
        public static var scheduled: DateKind { DateKind(kind: .scheduled) }
    }
}

// MARK: - The objects behind them

/// A context as an object: copied, archived and compared by what it holds.
@objc(RKRelevantContext)
class RKRelevantContext: NSObject, NSSecureCoding, NSCopying {
    class var supportsSecureCoding: Bool { true }
    override init() {}
    required init?(coder: NSCoder) {}
    func encode(with coder: NSCoder) {}
    func copy(with zone: NSZone? = nil) -> Any { self }

    var text: String { "" }
    override var description: String { "<\(text)>" }
    override var debugDescription: String { description }
}

@objc(RKDateRelevantContext)
final class RKDateRelevantContext: RKRelevantContext {
    enum Priority: Int {
        case `default`, informational, calendarEvent

        var name: String {
            switch self {
            case .default: "Default"
            case .informational: "Informational"
            case .calendarEvent: "Calendar Event"
            }
        }
    }

    let from: Date, to: Date?, priority: Priority

    init(from: Date, to: Date?, priority: Priority) {
        (self.from, self.to, self.priority) = (from, to, priority)
        super.init()
    }

    override class var supportsSecureCoding: Bool { true }

    required init?(coder: NSCoder) {
        guard let from = coder.decodeObject(of: NSDate.self, forKey: "from"),
              let priority = Priority(rawValue: coder.decodeInteger(forKey: "priority")) else { return nil }
        self.from = from as Date
        to = coder.decodeObject(of: NSDate.self, forKey: "to") as Date?
        self.priority = priority
        super.init(coder: coder)
    }

    override func encode(with coder: NSCoder) {
        coder.encode(from as NSDate, forKey: "from")
        coder.encode(to as NSDate?, forKey: "to")
        coder.encode(priority.rawValue, forKey: "priority")
    }

    override var text: String {
        if let to { "date range: \(from) to \(to), priority: \(priority.name)" } else { "date: \(from), priority: \(priority.name)" }
    }

    override var hash: Int { from.hashValue }
    override func isEqual(_ object: Any?) -> Bool {
        guard let other = object as? RKDateRelevantContext else { return false }
        return from == other.from && to == other.to && priority == other.priority
    }
}

@objc(RKLocationRelevantContext)
final class RKLocationRelevantContext: RKRelevantContext {
    let region: CLRegion

    init(region: CLRegion) {
        self.region = region.copy() as! CLRegion
        super.init()
    }

    override class var supportsSecureCoding: Bool { true }

    required init?(coder: NSCoder) {
        guard let region = coder.decodeObject(of: CLRegion.self, forKey: "region") else { return nil }
        self.region = region
        super.init(coder: coder)
    }

    override func encode(with coder: NSCoder) { coder.encode(region, forKey: "region") }
    override var text: String { "location: \(region)" }
    override var hash: Int { region.hash }
    override func isEqual(_ object: Any?) -> Bool { (object as? RKLocationRelevantContext)?.region == region }
}

@objc(RKDailyRoutineRelevantContext)
final class RKDailyRoutineRelevantContext: RKRelevantContext {
    enum Routine: String {
        case home = ".location(inferred: .home)", work = ".location(inferred: .work)", school = ".location(inferred: .school)"
        case commute = ".location(inferred: commute)"
        case wakeup = ".sleep(.wakeup)", bedtime = ".sleep(.bedtime)"
        case workoutActive = ".fitness(.workoutActive)", activityRingsIncomplete = ".fitness(.activityRingsIncomplete)"
        case headphonesConnected = ".hardware(headphones: .connected)"
    }

    let routine: Routine

    init(routine: Routine) {
        self.routine = routine
        super.init()
    }

    override class var supportsSecureCoding: Bool { true }

    required init?(coder: NSCoder) {
        guard let name = coder.decodeObject(of: NSString.self, forKey: "routine"), let routine = Routine(rawValue: name as String)
        else { return nil }
        self.routine = routine
        super.init(coder: coder)
    }

    override func encode(with coder: NSCoder) { coder.encode(routine.rawValue as NSString, forKey: "routine") }
    override var text: String { "routine: \(routine.rawValue)" }
    override var hash: Int { routine.hashValue }
    override func isEqual(_ object: Any?) -> Bool { (object as? RKDailyRoutineRelevantContext)?.routine == routine }
}
