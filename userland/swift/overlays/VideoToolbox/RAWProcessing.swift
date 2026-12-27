import CoreVideo
import Foundation
import Metal
// SPDX-License-Identifier: MIT OR Apache-2.0
// RAW processing sessions, and their parameters as values.
@_exported import VideoToolbox

public protocol _VTInitTrampoline<T> {
    associatedtype T: AnyObject
    init(referencing: Self.T)
}

@available(macOS 15.0, *)
public protocol _VTRAWProcessingSessionInitTrampoline: _VTInitTrampoline where T == VTRAWProcessingSession {}

@available(macOS 15.0, *)
extension _VTRAWProcessingSessionInitTrampoline {
    public init(formatDescription: CMFormatDescription, outputPixelBufferAttributes: [String: any Sendable]) throws {
        self.init(
            referencing: try make { __VTRAWProcessingSessionCreate(nil, formatDescription, outputPixelBufferAttributes as CFDictionary, nil, &$0) })
    }
}

@available(macOS 15.0, *)
extension VTRAWProcessingSession: _VTRAWProcessingSessionInitTrampoline {
    public typealias T = VTRAWProcessingSession
}

@available(macOS 15.0, *)
extension VTRAWProcessingSession {
    public enum Parameter: Equatable, Sendable {
        case bool(BooleanParameter)
        case int(IntegerParameter)
        case float(FloatParameter)
        case list(ListParameter)
        case subgroup(details: Details, elements: [Parameter])

        public struct Details: Equatable, Sendable {
            public let name: String
            public let description: String
            public let isEnabled: Bool
        }

        public struct Values<Value>: Equatable, Sendable where Value: Equatable, Value: Sendable {
            public let initial: Value
            public let current: Value
            public let neutral: Value?
            public let camera: Value?
            public let minimum: Value?
            public let maximum: Value?
        }

        public struct BooleanParameter: Equatable, Sendable {
            public let details: Details
            public let values: Values<Bool>
            public let key: String
        }

        public struct IntegerParameter: Equatable, Sendable {
            public let details: Details
            public let values: Values<Int>
            public let key: String
        }

        public struct FloatParameter: Equatable, Sendable {
            public let details: Details
            public let values: Values<Float>
            public let key: String
        }

        public struct ListParameter: Equatable, Sendable {
            public struct Element: Equatable, Sendable {
                public let id: Int
                public let details: Details
            }

            public let details: Details
            public let values: Values<Int>
            public let elements: [Element]
            public let key: String
        }
    }
}

// MARK: - Parameters from their dictionaries

@available(macOS 15.0, *)
extension VTRAWProcessingSession.Parameter.Values {
    fileprivate init?(_ from: NSDictionary) {
        guard let initial = from[__kVTRAWProcessingParameter_InitialValue] as? Value else { return nil }
        self.init(
            initial: initial, current: from[__kVTRAWProcessingParameter_CurrentValue] as? Value ?? initial,
            neutral: from[__kVTRAWProcessingParameter_NeutralValue] as? Value, camera: from[__kVTRAWProcessingParameter_CameraValue] as? Value,
            minimum: from[__kVTRAWProcessingParameter_MinimumValue] as? Value, maximum: from[__kVTRAWProcessingParameter_MaximumValue] as? Value)
    }
}

@available(macOS 15.0, *)
extension VTRAWProcessingSession.Parameter {
    fileprivate static func parameters(_ array: Any?) -> [Self] { (array as? [NSDictionary] ?? []).compactMap(Self.init) }

    fileprivate init?(_ from: NSDictionary) {
        let details = Details(
            name: from[__kVTRAWProcessingParameter_Name] as? String ?? "",
            description: from[__kVTRAWProcessingParameter_Description] as? String ?? "",
            isEnabled: from[__kVTRAWProcessingParameter_Enabled] as? Bool ?? true)
        let type = (from[__kVTRAWProcessingParameter_ValueType] as? String ?? "") as CFString
        if type == __kVTRAWProcessingParameterValueType_SubGroup {
            self = .subgroup(details: details, elements: Self.parameters(from[__kVTRAWProcessingParameter_SubGroup]))
            return
        }
        guard let key = from[__kVTRAWProcessingParameter_Key] as? String else { return nil }
        switch type {
        case __kVTRAWProcessingParameterValueType_Boolean:
            guard let values = Values<Bool>(from) else { return nil }
            self = .bool(BooleanParameter(details: details, values: values, key: key))
        case __kVTRAWProcessingParameterValueType_Integer:
            guard let values = Values<Int>(from) else { return nil }
            self = .int(IntegerParameter(details: details, values: values, key: key))
        case __kVTRAWProcessingParameterValueType_Float:
            guard let values = Values<Float>(from) else { return nil }
            self = .float(FloatParameter(details: details, values: values, key: key))
        case __kVTRAWProcessingParameterValueType_List:
            guard let values = Values<Int>(from) else { return nil }
            let elements = (from[__kVTRAWProcessingParameter_ListArray] as? [NSDictionary] ?? []).compactMap { element -> ListParameter.Element? in
                guard let id = element[__kVTRAWProcessingParameterListElement_ListElementID] as? Int else { return nil }
                return ListParameter.Element(
                    id: id,
                    details: Details(
                        name: element[__kVTRAWProcessingParameterListElement_Label] as? String ?? "",
                        description: element[__kVTRAWProcessingParameterListElement_Description] as? String ?? "", isEnabled: true))
            }
            self = .list(ListParameter(details: details, values: values, elements: elements, key: key))
        default: return nil
        }
    }
}

// MARK: - Sessions

@available(macOS 15.0, *)
extension VTRAWProcessingSession: @unchecked Sendable {
    public var processingParameters: [Parameter] {
        get throws { Parameter.parameters(try make { __VTRAWProcessingSessionCopyProcessingParameters(self, &$0) }) }
    }

    /// The parameters each time they change.
    public func parameters() -> any AsyncSequence<[Parameter], Never> {
        AsyncStream([Parameter].self) { continuation in
            let status = __VTRAWProcessingSessionSetParameterChangedHandler(self) { continuation.yield(Parameter.parameters($0)) }
            guard status == noErr else { return continuation.finish() }
            continuation.onTermination = { [weak self] _ in
                if let self { _ = __VTRAWProcessingSessionSetParameterChangedHandler(self, nil) }
            }
        }
    }

    public func updateParameter(values: [String: Any]) throws {
        try check(__VTRAWProcessingSessionSetProcessingParameters(self, values as CFDictionary))
    }
}

@available(macOS 15.0, *)
extension VTRAWProcessingSession {
    public func process(frame: CVPixelBuffer) async throws -> CVPixelBuffer {
        struct Processed: @unchecked Sendable { let buffer: CVPixelBuffer }
        let processed = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Processed, any Error>) in
            let status = __VTRAWProcessingSessionProcessFrame(self, frame, nil) { status, buffer in
                guard status == noErr, let buffer else {
                    return continuation.resume(
                        throwing: NSError(domain: NSOSStatusErrorDomain, code: Int(status == noErr ? kVTAllocationFailedErr : status)))
                }
                continuation.resume(returning: Processed(buffer: buffer))
            }
            if status != noErr { continuation.resume(throwing: NSError(domain: NSOSStatusErrorDomain, code: Int(status))) }
        }
        return processed.buffer
    }

    public var metalDevice: (any MTLDevice)? {
        get {
            var value: CFTypeRef?
            let status = withUnsafeMutablePointer(to: &value) {
                VTSessionCopyProperty(self, key: __kVTRAWProcessingPropertyKey_MetalDeviceRegistryID, allocator: nil, valueOut: $0)
            }
            guard status == noErr, let registryID = (value as? NSNumber)?.uint64Value else { return nil }
            return MTLCopyAllDevices().first { $0.registryID == registryID }
        }
        set(newValue) {
            VTSessionSetProperty(
                self, key: __kVTRAWProcessingPropertyKey_MetalDeviceRegistryID, value: newValue.map { NSNumber(value: $0.registryID) } as CFTypeRef?)
        }
    }
}
