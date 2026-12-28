// SPDX-License-Identifier: MIT OR Apache-2.0
// Signposts that MetricKit counts, for Swift.
@_exported import MetricKit
import Foundation
import os

// (os takes its arguments one by one, not as an array)
private func emit(_ type: OSSignpostType, _ dso: UnsafeRawPointer, _ log: OSLog, _ name: StaticString, _ id: OSSignpostID, _ format: StaticString, _ a: [any CVarArg]) {
    switch a.count {
    case 0: os_signpost(type, dso: dso, log: log, name: name, signpostID: id, format)
    case 1: os_signpost(type, dso: dso, log: log, name: name, signpostID: id, format, a[0])
    case 2: os_signpost(type, dso: dso, log: log, name: name, signpostID: id, format, a[0], a[1])
    case 3: os_signpost(type, dso: dso, log: log, name: name, signpostID: id, format, a[0], a[1], a[2])
    case 4: os_signpost(type, dso: dso, log: log, name: name, signpostID: id, format, a[0], a[1], a[2], a[3])
    case 5: os_signpost(type, dso: dso, log: log, name: name, signpostID: id, format, a[0], a[1], a[2], a[3], a[4])
    case 6: os_signpost(type, dso: dso, log: log, name: name, signpostID: id, format, a[0], a[1], a[2], a[3], a[4], a[5])
    case 7: os_signpost(type, dso: dso, log: log, name: name, signpostID: id, format, a[0], a[1], a[2], a[3], a[4], a[5], a[6])
    case 8: os_signpost(type, dso: dso, log: log, name: name, signpostID: id, format, a[0], a[1], a[2], a[3], a[4], a[5], a[6], a[7])
    // More than that is marked without its text: the signpost counts, a wrong argument would crash.
    default: os_signpost(type, dso: dso, log: log, name: name, signpostID: id)
    }
}

@available(macOS 10.15, *)
public func mxSignpost(_ type: OSSignpostType, dso: UnsafeRawPointer = #dsohandle, log: OSLog, name: StaticString, signpostID: OSSignpostID = .exclusive,
                       _ format: StaticString = "%{public, signpost:metrics}@",
                       _ arguments: [any CVarArg] = [Unmanaged<NSObject>.fromOpaque(_MXSignpostMetricsSnapshot()).takeUnretainedValue()]) {
    emit(type, dso, log, name, signpostID, format, arguments)
}

@available(macOS 12.0, *)
public func mxSignpostAnimationIntervalBegin(dso: UnsafeRawPointer = #dsohandle, log: OSLog, name: StaticString, signpostID: OSSignpostID = .exclusive,
                                             _ format: StaticString = "isAnimation=YES \n%{public, signpost:metrics}@",
                                             _ arguments: [any CVarArg] = [Unmanaged<NSObject>.fromOpaque(_MXSignpostMetricsSnapshot()).takeUnretainedValue()]) {
    emit(.begin, dso, log, name, signpostID, format, arguments)
}
