// SPDX-License-Identifier: MIT OR Apache-2.0
// Models, devices and plans, as Swift has them.
@_exported import CoreML
import Foundation

@available(macOS 14.0, iOS 17.0, watchOS 10.0, tvOS 17.0, *)
public enum MLComputeDevice: Equatable, Hashable, CustomStringConvertible, Sendable {
    case cpu(MLCPUComputeDevice)
    case gpu(MLGPUComputeDevice)
    case neuralEngine(MLNeuralEngineComputeDevice)

    init?(_ device: any MLComputeDeviceProtocol) {
        switch device {
        case let d as MLCPUComputeDevice: self = .cpu(d)
        case let d as MLGPUComputeDevice: self = .gpu(d)
        case let d as MLNeuralEngineComputeDevice: self = .neuralEngine(d)
        default: return nil
        }
    }
    public var description: String {
        switch self {
        case .cpu(let d): return d.description
        case .gpu(let d): return d.description
        case .neuralEngine(let d): return d.description
        }
    }
    public static var allComputeDevices: [MLComputeDevice] { __MLAllComputeDevices().compactMap(MLComputeDevice.init) }
}

@available(macOS 14.4, iOS 17.4, watchOS 10.4, tvOS 17.4, *)
public struct MLOptimizationHints: Equatable, Sendable {
    public enum ReshapeFrequency: Int, Sendable { case frequent, infrequent }
    @available(macOS 15.0, iOS 18.0, watchOS 11.0, tvOS 18.0, *)
    public enum SpecializationStrategy: Int, Sendable { case `default`, fastPrediction }

    public var reshapeFrequency: ReshapeFrequency = .frequent
    var strategy = 0
    @available(macOS 15.0, iOS 18.0, watchOS 11.0, tvOS 18.0, *)
    public var specializationStrategy: SpecializationStrategy {
        get { SpecializationStrategy(rawValue: strategy) ?? .default }
        set { strategy = newValue.rawValue }
    }
    public init() {}
}

extension MLModelConfiguration {
    @available(macOS 14.4, iOS 17.4, watchOS 10.4, tvOS 17.4, *)
    public var optimizationHints: MLOptimizationHints {
        get {
            var hints = MLOptimizationHints()
            hints.reshapeFrequency = .init(rawValue: __optimizationHints.reshapeFrequency.rawValue) ?? .frequent
            hints.strategy = __optimizationHints.specializationStrategy.rawValue
            return hints
        }
        set {
            let hints = __MLOptimizationHints()
            hints.reshapeFrequency = __MLReshapeFrequencyHint(rawValue: newValue.reshapeFrequency.rawValue)!
            hints.specializationStrategy = __MLSpecializationStrategy(rawValue: newValue.strategy)!
            __optimizationHints = hints
        }
    }
}

@available(macOS 15.0, iOS 18.0, watchOS 11.0, tvOS 18.0, *)
extension MLStateConstraint {
    public var bufferShape: [Int] { __bufferShape.map(\.intValue) }
}

@available(macOS 15.0, iOS 18.0, watchOS 11.0, tvOS 18.0, *)
extension MLState {
    // The array of the only state
    @available(*, deprecated, message: "Use withMultiArray(for:) instead.")
    public func withMultiArray<R>(_ body: (MLMultiArray) -> R) throws -> R {
        let names = perform(NSSelectorFromString("fcm_names"))?.takeUnretainedValue() as? [String] ?? []
        guard names.count == 1 else {
            throw NSError(domain: MLModelErrorDomain, code: MLModelError.generic.rawValue,
                          userInfo: [NSLocalizedDescriptionKey: "The model has \(names.count) states, not one."])
        }
        return withMultiArray(for: names[0], body)
    }
    public func withMultiArray<R>(for stateName: String, _ body: (MLMultiArray) throws -> R) rethrows -> R {
        // The error can only be the one that body threw
        func rethrow(_ result: Result<R, any Error>, _ body: (MLMultiArray) throws -> R) rethrows -> R {
            var array: MLMultiArray?
            if case .success(let value) = result { return value }
            __getMultiArray(forStateNamed: stateName) { array = $0 }
            return try body(array!)
        }
        var result: Result<R, any Error>?
        __getMultiArray(forStateNamed: stateName) { array in result = Result { try body(array) } }
        return try rethrow(result!, body)
    }
}

private struct Sent<T>: @unchecked Sendable { let value: T }

@available(macOS 10.13, iOS 11.0, watchOS 4.0, tvOS 11.0, *)
extension MLModel {
    @available(macOS 11.0, iOS 14.0, watchOS 7.0, tvOS 14.0, *)
    public class func load(contentsOf url: URL, configuration: MLModelConfiguration = MLModelConfiguration(),
                           completionHandler handler: @escaping (Result<MLModel, any Error>) -> Void) {
        __loadContents(of: url, configuration: configuration) { model, error in handler(result(model, error)) }
    }
    @available(macOS 12.0, iOS 15.0, watchOS 8.0, tvOS 15.0, *)
    public class func load(contentsOf url: URL, configuration: MLModelConfiguration = MLModelConfiguration()) async throws -> MLModel {
        try await withCheckedThrowingContinuation { c in
            __loadContents(of: url, configuration: configuration) { model, error in c.resume(with: result(model, error).map(Sent.init)) }
        }.value
    }
    @available(macOS 13.0, iOS 16.0, tvOS 16.0, *)
    public class func compileModel(at url: URL, completionHandler handler: @escaping (Result<URL, any Error>) -> Void) {
        __compileModel(at: url) { url, error in handler(result(url, error)) }
    }
    @available(macOS 13.0, iOS 16.0, tvOS 16.0, *)
    public class func compileModel(at url: URL) async throws -> URL {
        try await withCheckedThrowingContinuation { c in __compileModel(at: url) { url, error in c.resume(with: result(url, error)) } }
    }

    @available(macOS 15.0, iOS 18.0, watchOS 11.0, tvOS 18.0, *)
    public func makeState() -> MLState { __newState() }
    @available(macOS 15.0, iOS 18.0, watchOS 11.0, tvOS 18.0, *)
    @usableFromInline func newState() -> MLState { __newState() }

    @available(macOS 14.0, iOS 17.0, watchOS 10.0, tvOS 17.0, *)
    public func prediction(from input: any MLFeatureProvider, options: MLPredictionOptions = MLPredictionOptions()) async throws -> any MLFeatureProvider {
        try Task.checkCancellation()
        return try await withCheckedThrowingContinuation { c in
            __prediction(fromFeatures: input, options: options) { output, error in c.resume(with: result(output, error).map(Sent.init)) }
        }.value
    }
    @available(macOS 15.0, iOS 18.0, watchOS 11.0, tvOS 18.0, *)
    public func prediction(from input: any MLFeatureProvider, using state: MLState, options: MLPredictionOptions = MLPredictionOptions()) async throws -> any MLFeatureProvider {
        try Task.checkCancellation()
        return try await withCheckedThrowingContinuation { c in
            __prediction(fromFeatures: input, using: state, options: options) { output, error in c.resume(with: result(output, error).map(Sent.init)) }
        }.value
    }
    @available(macOS 14.0, iOS 17.0, watchOS 10.0, tvOS 17.0, *)
    public static var availableComputeDevices: [MLComputeDevice] { __availableComputeDevices.compactMap(MLComputeDevice.init) }
}
private func result<T>(_ value: T?, _ error: (any Error)?) -> Result<T, any Error> {
    if let value { return .success(value) }
    return .failure(error ?? NSError(domain: MLModelErrorDomain, code: MLModelError.generic.rawValue))
}

@available(macOS 14.4, iOS 17.4, watchOS 10.4, tvOS 17.4, *)
public enum MLModelStructure: Sendable {
    public struct Program: Sendable {
        public struct ValueType: Sendable { let text: String }
        public struct Value: Sendable {}
        public struct NamedValueType: Sendable {
            public let name: String
            public let type: ValueType
            init(_ t: __MLModelStructureProgramNamedValueType) {
                name = t.name
                type = ValueType(text: t.type.description)
            }
        }
        public enum Binding: Sendable {
            case value(Value)
            case name(String)
        }
        public struct Argument: Sendable { public let bindings: [Binding] }
        public struct Function: Sendable {
            public let inputs: [NamedValueType]
            public let block: Block
        }
        public struct Block: Sendable {
            public let inputs: [NamedValueType]
            public let outputNames: [String]
            public let operations: [Operation]
            init(_ b: __MLModelStructureProgramBlock) {
                inputs = b.inputs.map(NamedValueType.init)
                outputNames = b.outputNames
                operations = b.operations.map(Operation.init)
            }
        }
        public struct Operation: Sendable {
            public let operatorName: String
            public let inputs: [String: Argument]
            public let outputs: [NamedValueType]
            public let blocks: [Block]
            let original: Original
            init(_ o: __MLModelStructureProgramOperation) {
                operatorName = o.operatorName
                inputs = o.inputs.mapValues { Argument(bindings: $0.bindings.map { b in b.name.map(Binding.name) ?? .value(Value()) }) }
                outputs = o.outputs.map(NamedValueType.init)
                blocks = o.blocks.map(Block.init)
                original = Original(object: o)
            }
        }
        struct Original: @unchecked Sendable { let object: __MLModelStructureProgramOperation }
        public let functions: [String: Function]
    }
    public struct NeuralNetwork: Sendable {
        public struct Layer: Sendable {
            public let name: String
            public let type: String
            public let inputNames: [String]
            public let outputNames: [String]
            let original: Original
            struct Original: @unchecked Sendable { let object: __MLModelStructureNeuralNetworkLayer }
        }
        public let layers: [Layer]
    }
    public struct Pipeline: Sendable {
        public let subModelNames: [String]
        public let subModels: [MLModelStructure]
    }
    case neuralNetwork(NeuralNetwork)
    case program(Program)
    case pipeline(Pipeline)
    case unsupported

    init(_ s: __MLModelStructure) {
        if let p = s.program {
            self = .program(Program(functions: p.functions.mapValues { .init(inputs: $0.inputs.map(Program.NamedValueType.init), block: .init($0.block)) }))
        } else if let n = s.neuralNetwork {
            self = .neuralNetwork(NeuralNetwork(layers: n.layers.map {
                .init(name: $0.name, type: $0.type, inputNames: $0.inputNames, outputNames: $0.outputNames, original: .init(object: $0))
            }))
        } else if let p = s.pipeline {
            self = .pipeline(Pipeline(subModelNames: p.subModelNames, subModels: p.subModels.map(MLModelStructure.init)))
        } else { self = .unsupported }
    }
    public static func load(contentsOf url: URL) async throws -> MLModelStructure {
        try await withCheckedThrowingContinuation { c in
            __MLModelStructure.loadContents(of: url) { s, error in c.resume(with: result(s, error).map(MLModelStructure.init)) }
        }
    }
    public static func load(asset: MLModelAsset) async throws -> MLModelStructure {
        try await withCheckedThrowingContinuation { c in
            __MLModelStructure.load(asset) { s, error in c.resume(with: result(s, error).map(MLModelStructure.init)) }
        }
    }
}

@available(macOS 14.4, iOS 17.4, watchOS 10.4, tvOS 17.4, *)
public class MLComputePlan: @unchecked Sendable {
    public struct DeviceUsage: Sendable {
        public let supported: [MLComputeDevice]
        public let preferred: MLComputeDevice
        init?(_ u: __MLComputePlanDeviceUsage?) {
            guard let u, let p = MLComputeDevice(u.preferred) else { return nil }
            supported = u.supported.compactMap(MLComputeDevice.init)
            preferred = p
        }
    }
    public struct Cost: Sendable { public let weight: Double }

    public final let modelStructure: MLModelStructure
    let plan: __MLComputePlan
    init(_ plan: __MLComputePlan) {
        self.plan = plan
        modelStructure = MLModelStructure(plan.modelStructure)
    }
    public static func load(asset: MLModelAsset, configuration: MLModelConfiguration) async throws -> MLComputePlan {
        try await withCheckedThrowingContinuation { c in
            __MLComputePlan.load(asset, configuration: configuration) { p, error in c.resume(with: result(p, error).map(MLComputePlan.init)) }
        }
    }
    public static func load(contentsOf url: URL, configuration: MLModelConfiguration) async throws -> MLComputePlan {
        try await withCheckedThrowingContinuation { c in
            __MLComputePlan.loadContents(of: url, configuration: configuration) { p, error in c.resume(with: result(p, error).map(MLComputePlan.init)) }
        }
    }
    public func estimatedCost(of operation: MLModelStructure.Program.Operation) -> Cost? {
        plan.cost(of: operation.original.object).map { Cost(weight: $0.weight) }
    }
    public func deviceUsage(for layer: MLModelStructure.NeuralNetwork.Layer) -> DeviceUsage? { DeviceUsage(plan.computeDeviceUsage(for: layer.original.object)) }
    public func deviceUsage(for operation: MLModelStructure.Program.Operation) -> DeviceUsage? { DeviceUsage(plan.computeDeviceUsage(for: operation.original.object)) }
}

@available(macOS 15.0, iOS 18.0, watchOS 11.0, tvOS 18.0, *)
public struct MLComputePolicy: Sendable, Hashable, CustomStringConvertible, CustomReflectable {
    let units: Int
    public init(_ computeUnits: MLComputeUnits) { units = computeUnits.rawValue }
    public static var cpuAndGPU: MLComputePolicy { MLComputePolicy(.cpuAndGPU) }
    public static var cpuOnly: MLComputePolicy { MLComputePolicy(.cpuOnly) }
    public var description: String {
        switch MLComputeUnits(rawValue: units) {
        case .cpuOnly: return "cpuOnly"
        case .cpuAndGPU: return "cpuAndGPU"
        case .cpuAndNeuralEngine: return "cpuAndNeuralEngine"
        default: return "all"
        }
    }
    public var customMirror: Mirror { Mirror(self, children: ["computeUnits": description]) }
}
