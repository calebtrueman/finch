// SPDX-License-Identifier: MIT OR Apache-2.0
// Multi arrays and feature values, as Swift has them.
import Foundation

@available(macOS 10.13, iOS 11.0, watchOS 4.0, tvOS 11.0, *)
extension MLMultiArray {
    private convenience init<C: Collection>(_ data: C, _ type: MLMultiArrayDataType, _ number: (C.Element) -> NSNumber) throws {
        try self.init(shape: [NSNumber(value: data.count)], dataType: type)
        for (i, v) in data.enumerated() { self[i] = number(v) }
    }
    public convenience init<C: Collection>(_ data: C) throws where C.Element: FixedWidthInteger { try self.init(data, .int32) { NSNumber(value: Int32($0)) } }
    public convenience init<C: Collection>(_ data: C) throws where C.Element == Float { try self.init(data, .float32) { NSNumber(value: $0) } }
    public convenience init<C: Collection>(_ data: C) throws where C.Element == Double { try self.init(data, .double) { NSNumber(value: $0) } }
    @available(macOS 13.0, iOS 16.0, watchOS 9.0, tvOS 16.0, *)
    public convenience init(shape: [Int], dataType: MLMultiArrayDataType, strides: [Int]) {
        self.init(__shape: shape as [NSNumber], dataType: dataType, strides: strides as [NSNumber])
    }
    @available(macOS 12.0, iOS 15.0, watchOS 8.0, tvOS 15.0, *)
    public convenience init<ShapedArray: MLShapedArrayProtocol>(_ shapedArray: ShapedArray) {
        let core = coreOf(shapedArray), type = ShapedArray.Scalar.multiArrayDataType
        let n = Swift.max(core.count, 1), p = UnsafeMutablePointer<ShapedArray.Scalar>.allocate(capacity: n)
        withExtendedLifetime(core.memory) { core.copy(to: p) }
        try! self.init(dataPointer: p, shape: core.shape as [NSNumber], dataType: type, strides: contiguousStrides(core.shape) as [NSNumber],
                       deallocator: { $0.deallocate() })
    }
    @available(macOS 12.3, iOS 15.4, watchOS 8.5, tvOS 15.4, *)
    public func withUnsafeBytes<R>(_ body: (_ ptr: UnsafeRawBufferPointer) throws -> R) rethrows -> R {
        try scoped({ use in self.__getBytesWithHandler { p, size in use(UnsafeRawBufferPointer(start: p, count: size)) } }, body)
    }
    @available(macOS 12.3, iOS 15.4, watchOS 8.5, tvOS 15.4, *)
    public func withUnsafeMutableBytes<R>(_ body: (_ ptr: UnsafeMutableRawBufferPointer, _ strides: [Int]) throws -> R) rethrows -> R {
        try scoped({ use in self.__getMutableBytes { p, size, strides in use((UnsafeMutableRawBufferPointer(start: p, count: size), strides.map(\.intValue))) } },
                   { try body($0.0, $0.1) })
    }
    @available(macOS 12.3, iOS 15.4, watchOS 8.5, tvOS 15.4, *)
    public func withUnsafeBufferPointer<S: MLShapedArrayScalar, R>(ofType type: S.Type, _ body: (_ ptr: UnsafeBufferPointer<S>) throws -> R) rethrows -> R {
        precondition(dataType == type.multiArrayDataType, "The multi array is of another data type.")
        return try withUnsafeBytes { try body($0.bindMemory(to: S.self)) }
    }
    @available(macOS 12.3, iOS 15.4, watchOS 8.5, tvOS 15.4, *)
    public func withUnsafeMutableBufferPointer<S: MLShapedArrayScalar, R>(ofType type: S.Type, _ body: (_ ptr: UnsafeMutableBufferPointer<S>, _ strides: [Int]) throws -> R) rethrows -> R {
        precondition(dataType == type.multiArrayDataType, "The multi array is of another data type.")
        return try withUnsafeMutableBytes { try body($0.bindMemory(to: S.self), $1) }
    }
}
// Runs body within an Objective-C method that takes a block, and gives what it returns or throws
private func scoped<T, R>(_ call: @escaping (_ use: (T) -> Void) -> Void, _ body: (T) throws -> R) rethrows -> R {
    var result: Result<R, any Error>?
    func run(_ body: (T) throws -> R, _ rescue: (any Error) throws -> R) rethrows -> R {
        call { value in result = Result { try body(value) } }
        switch result! {
        case .success(let r): return r
        case .failure(let e): return try rescue(e)
        }
    }
    return try run(body) { throw $0 }
}

@available(macOS 10.13, iOS 11.0, watchOS 4.0, tvOS 11.0, *)
private func check<S>(_ array: MLMultiArray, _ type: S.Type) throws {
    let matches: Bool
    switch array.dataType {
    case .double: matches = type == Double.self
    case .float32: matches = type == Float.self
    case .int32: matches = type == Int32.self
    case .float16: matches = MemoryLayout<S>.size == 2 && type != Int16.self && type != UInt16.self
    case .int8: matches = type == Int8.self
    @unknown default: matches = false
    }
    if !matches {
        throw NSError(domain: MLModelErrorDomain, code: MLModelError.generic.rawValue, userInfo: [NSLocalizedDescriptionKey: "The multi array is of another data type."])
    }
}
@available(macOS 10.13, iOS 11.0, watchOS 4.0, tvOS 11.0, *)
extension UnsafeBufferPointer {
    public init(_ multiArray: MLMultiArray) throws {
        try check(multiArray, Element.self)
        self.init(start: multiArray.dataPointer.assumingMemoryBound(to: Element.self), count: multiArray.count)
    }
}
@available(macOS 10.13, iOS 11.0, watchOS 4.0, tvOS 11.0, *)
extension UnsafeMutableBufferPointer {
    public init(_ multiArray: MLMultiArray) throws {
        try check(multiArray, Element.self)
        self.init(start: multiArray.dataPointer.assumingMemoryBound(to: Element.self), count: multiArray.count)
    }
}

@available(macOS 12.0, iOS 15.0, watchOS 8.0, tvOS 15.0, *)
extension MLFeatureValue {
    public convenience init<Scalar: MLShapedArrayScalar>(shapedArray: MLShapedArray<Scalar>) { self.init(multiArray: MLMultiArray(shapedArray)) }
    public func shapedArrayValue<Scalar: MLShapedArrayScalar>(of type: Scalar.Type) -> MLShapedArray<Scalar>? {
        guard let array = multiArrayValue, array.dataType == type.multiArrayDataType else { return nil }
        return MLShapedArray(array)
    }
}

@available(macOS 14.0, iOS 17.0, watchOS 10.0, tvOS 17.0, *)
public struct MLSendableFeatureValue: Equatable, @unchecked Sendable {
    enum Value: Equatable {
        case undefined
        case integer(Int)
        case double(Double)
        case float(Float)
        case half(Float16)
        case string(String)
        case strings([String])
        case stringKeys([String: Double])
        case integerKeys([Int: Double])
        case array(MLMultiArray)      // that no one else has
    }
    let value: Value
    public let type: MLFeatureType
    init(_ value: Value, _ type: MLFeatureType) {
        self.value = value
        self.type = type
    }
    public var isUndefined: Bool { value == .undefined }
    public var isScalar: Bool {
        switch value {
        case .integer, .double, .float: return true
        default: return false
        }
    }
    public var isShapedArray: Bool { if case .array = value { return true } else { return false } }
    public var integerValue: Int? {
        if case .integer(let v) = value { return v }
        return nil
    }
    public var float16Value: Float16? {
        if case .half(let v) = value { return v }
        return nil
    }
    public var floatValue: Float? {
        if case .float(let v) = value { return v }
        return nil
    }
    public var doubleValue: Double? {
        if case .double(let v) = value { return v }
        return nil
    }
    public var stringValue: String? {
        if case .string(let v) = value { return v }
        return nil
    }
    public var stringArrayValue: [String]? {
        if case .strings(let v) = value { return v }
        return nil
    }
    public var stringDictionaryValue: [String: Double]? {
        if case .stringKeys(let v) = value { return v }
        return nil
    }
    public var integerDictionaryValue: [Int: Double]? {
        if case .integerKeys(let v) = value { return v }
        return nil
    }
    public func shapedArrayValue<Scalar: MLShapedArrayScalar>(of type: Scalar.Type) -> MLShapedArray<Scalar>? {
        guard case .array(let a) = value, a.dataType == type.multiArrayDataType else { return nil }
        return MLShapedArray(a)
    }

    public init(undefined type: MLFeatureType) { self.init(.undefined, type) }
    public init(_ value: Int) { self.init(.integer(value), .int64) }
    public init(_ value: Int32) { self.init(.integer(Int(value)), .int64) }
    public init(_ value: Float16) { self.init(.half(value), .double) }
    public init(_ value: Float) { self.init(.float(value), .double) }
    public init(_ value: Double) { self.init(.double(value), .double) }
    public init(_ value: String) { self.init(.string(value), .string) }
    public init(_ value: [String]) { self.init(.strings(value), .sequence) }
    public init(_ value: [String: Double]) { self.init(.stringKeys(value), .dictionary) }
    public init(_ value: [String: Int]) { self.init(.stringKeys(value.mapValues(Double.init)), .dictionary) }
    public init(_ value: [Int: Double]) { self.init(.integerKeys(value), .dictionary) }
    public init(_ value: [Int: Int]) { self.init(.integerKeys(value.mapValues(Double.init)), .dictionary) }
    public init<Scalar: MLShapedArrayScalar>(_ value: MLShapedArray<Scalar>) { self.init(.array(MLMultiArray(value)), .multiArray) }
    public init?(_ value: MLFeatureValue) {
        if value.isUndefined { self.init(undefined: value.type); return }
        switch value.type {
        case .int64: self.init(Int(value.int64Value))
        case .double: self.init(value.doubleValue)
        case .string: self.init(value.stringValue)
        case .sequence:
            // (there is no value for a sequence of integers)
            guard let s = value.sequenceValue, s.type == .string else { return nil }
            self.init(s.stringValues)
        case .dictionary:
            let d = value.dictionaryValue
            if let s = d as? [String: NSNumber] { self.init(s.mapValues(\.doubleValue)) }
            else if let i = d as? [Int: NSNumber] { self.init(i.mapValues(\.doubleValue)) }
            else { return nil }
        case .multiArray:
            guard let a = value.multiArrayValue, let copy = try? MLMultiArray(shape: a.shape, dataType: a.dataType) else { return nil }
            a.transfer(to: copy)
            self.init(.array(copy), .multiArray)
        default: return nil
        }
    }
    public static func == (a: MLSendableFeatureValue, b: MLSendableFeatureValue) -> Bool { a.type == b.type && a.value == b.value }
}
@available(macOS 14.0, iOS 17.0, watchOS 10.0, tvOS 17.0, *)
extension MLSendableFeatureValue: CustomDebugStringConvertible {
    public var debugDescription: String {
        switch value {
        case .undefined: return "Undefined Feature of \(type)"
        case .integer(let v): return "Integer feature: \(v)"
        case .double(let v): return "Double feature: \(v)"
        case .float(let v): return "Float feature: \(v)"
        case .half(let v): return "Float16 feature: \(v)"
        case .string(let v): return "String feature: \(v)"
        case .strings(let v): return "String array feature: \(v)"
        case .stringKeys(let v): return "String dictionary feature: \(v)"
        case .integerKeys(let v): return "Integer dictionary feature: \(v)"
        case .array(let v):
            func text<S: MLShapedArrayScalar>(_ type: S.Type) -> String { "MLShapedArray<\(S.self)> feature: \(MLShapedArray<S>(v).description)" }
            switch v.dataType {
            case .double: return text(Double.self)
            case .float32: return text(Float.self)
            case .int32: return text(Int32.self)
            case .int8: return text(Int8.self)
            default: return text(Float16.self)
            }
        }
    }
}
@available(macOS 14.0, iOS 17.0, watchOS 10.0, tvOS 17.0, *)
extension MLFeatureValue {
    public convenience init(_ value: MLSendableFeatureValue) {
        switch value.value {
        case .undefined: self.init(undefined: value.type)
        case .integer(let v): self.init(int64: Int64(v))
        case .double(let v): self.init(double: v)
        case .float(let v): self.init(double: Double(v))
        case .half(let v): self.init(double: Double(v))
        case .string(let v): self.init(string: v)
        case .strings(let v): self.init(sequence: MLSequence(strings: v))
        case .stringKeys(let v): try! self.init(dictionary: v as [NSString: NSNumber])
        case .integerKeys(let v): try! self.init(dictionary: v as [NSNumber: NSNumber])
        case .array(let v):
            let copy = try! MLMultiArray(shape: v.shape, dataType: v.dataType)
            v.transfer(to: copy)
            self.init(multiArray: copy)
        }
    }
}
