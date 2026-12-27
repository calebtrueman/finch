// SPDX-License-Identifier: MIT OR Apache-2.0
// Metal 4's Swift half: arrays and ranges in place of pointers, counts and NSRanges, optional
// arguments in place of a method for each combination, and async compiling.
import Foundation
@_exported import Metal

// MARK: - Commands

@available(macOS 26.0, *)
extension MTL4RenderCommandEncoder {
    public func setViewports(_ viewports: [MTLViewport]) { __setViewports(viewports, count: viewports.count) }
    public func setScissorRects(_ scissorRects: [MTLScissorRect]) { __setScissorRects(scissorRects, count: scissorRects.count) }
    public func setVertexAmplificationCount(_ count: Int) { __setVertexAmplificationCount(count, viewMappings: nil) }

    public func setVertexAmplificationCount(_ viewMappings: [MTLVertexAmplificationViewMapping]) {
        __setVertexAmplificationCount(viewMappings.count, viewMappings: viewMappings)
    }

    public func setDepthTestBounds(_ bounds: ClosedRange<Float>) { __setDepthTestMinBound(bounds.lowerBound, maxBound: bounds.upperBound) }
    public func executeCommands(buffer: any MTLIndirectCommandBuffer, range: Range<Int>) { __executeCommands(in: buffer, with: NSRange(range)) }
}

@available(macOS 26.0, *)
extension MTL4ComputeCommandEncoder {
    public func executeCommands(buffer: any MTLIndirectCommandBuffer, range: Range<Int>) { __executeCommands(in: buffer, with: NSRange(range)) }

    public func copy(
        sourceTexture: any MTLTexture, sourceSlice: Int, sourceLevel: Int, sourceOrigin: MTLOrigin, sourceSize: MTLSize,
        destinationBuffer: any MTLBuffer,
        destinationOffset: Int, destinationBytesPerRow: Int, destinationBytesPerImage: Int, options: MTLBlitOption = []
    ) {
        __copy(
            from: sourceTexture, sourceSlice: sourceSlice, sourceLevel: sourceLevel, sourceOrigin: sourceOrigin, sourceSize: sourceSize,
            to: destinationBuffer,
            destinationOffset: destinationOffset, destinationBytesPerRow: destinationBytesPerRow, destinationBytesPerImage: destinationBytesPerImage,
            options: options)
    }

    public func copy(
        sourceBuffer: any MTLBuffer, sourceOffset: Int, sourceBytesPerRow: Int, sourceBytesPerImage: Int, sourceSize: MTLSize,
        destinationTexture: any MTLTexture, destinationSlice: Int, destinationLevel: Int, destinationOrigin: MTLOrigin, options: MTLBlitOption = []
    ) {
        __copy(
            from: sourceBuffer, sourceOffset: sourceOffset, sourceBytesPerRow: sourceBytesPerRow, sourceBytesPerImage: sourceBytesPerImage,
            sourceSize: sourceSize, to: destinationTexture, destinationSlice: destinationSlice, destinationLevel: destinationLevel,
            destinationOrigin: destinationOrigin, options: options)
    }

    public func fill(buffer: any MTLBuffer, range: Range<Int>, value: UInt8) { __fill(buffer, range: NSRange(range), value: value) }

    public func copyCommands(
        sourceBuffer: any MTLIndirectCommandBuffer, sourceRange: Range<Int>, destinationBuffer: any MTLIndirectCommandBuffer, destinationIndex: Int
    ) {
        __copy(sourceBuffer, sourceRange: NSRange(sourceRange), destination: destinationBuffer, destinationIndex: destinationIndex)
    }

    public func resetCommands(buffer: any MTLIndirectCommandBuffer, range: Range<Int>) { __resetCommands(in: buffer, with: NSRange(range)) }
    public func optimizeCommands(buffer: any MTLIndirectCommandBuffer, range: Range<Int>) {
        __optimizeIndirectCommandBuffer(buffer, with: NSRange(range))
    }
}

@available(macOS 26.0, *)
extension MTL4CommandQueue {
    public func commit(_ commandBuffers: [any MTL4CommandBuffer], options: MTL4CommitOptions? = nil) {
        if let options {
            __commit(commandBuffers, count: commandBuffers.count, options: options)
        } else {
            __commit(commandBuffers, count: commandBuffers.count)
        }
    }

    public func addResidencySets(_ residencySets: [any MTLResidencySet]) { __add(residencySets, count: residencySets.count) }
    public func removeResidencySets(_ residencySets: [any MTLResidencySet]) { __remove(residencySets, count: residencySets.count) }

    public func updateMappings(texture: any MTLTexture, heap: (any MTLHeap)?, operations: [MTL4UpdateSparseTextureMappingOperation]) {
        __updateTextureMappings(texture, heap: heap, operations: operations, count: operations.count)
    }

    public func updateMappings(buffer: any MTLBuffer, heap: (any MTLHeap)?, operations: [MTL4UpdateSparseBufferMappingOperation]) {
        __updateBufferMappings(buffer, heap: heap, operations: operations, count: operations.count)
    }

    public func copyMappings(sourceTexture: any MTLTexture, destinationTexture: any MTLTexture, operations: [MTL4CopySparseTextureMappingOperation]) {
        __copyTextureMappings(from: sourceTexture, to: destinationTexture, operations: operations, count: operations.count)
    }

    public func copyMappings(sourceBuffer: any MTLBuffer, destinationBuffer: any MTLBuffer, operations: [MTL4CopySparseBufferMappingOperation]) {
        __copyBufferMappings(from: sourceBuffer, to: destinationBuffer, operations: operations, count: operations.count)
    }
}

@available(macOS 26.0, *)
extension MTL4CommandBuffer {
    public func useResidencySets(_ residencySets: [any MTLResidencySet]) { __use(residencySets, count: residencySets.count) }

    public func resolveCounterHeap(
        _ counterHeap: any MTL4CounterHeap, range: Range<Int>, buffer: MTL4BufferRange, fenceToWait: (any MTLFence)? = nil,
        fenceToUpdate: (any MTLFence)? = nil
    ) {
        __resolve(counterHeap, with: NSRange(range), intoBuffer: buffer, wait: fenceToWait, update: fenceToUpdate)
    }
}

@available(macOS 26.0, *)
extension MTL4CommandEncoder {
    public func barrier(afterQueueStages: MTLStages, beforeStages: MTLStages, visibilityOptions: MTL4VisibilityOptions = [.device]) {
        __barrier(afterQueue: afterQueueStages, before: beforeStages, visibilityOptions: visibilityOptions)
    }

    public func barrier(afterStages: MTLStages, beforeQueueStages: MTLStages, visibilityOptions: MTL4VisibilityOptions = [.device]) {
        __barrier(after: afterStages, beforeQueue: beforeQueueStages, visibilityOptions: visibilityOptions)
    }

    public func barrier(afterEncoderStages: MTLStages, beforeEncoderStages: MTLStages, visibilityOptions: MTL4VisibilityOptions = [.device]) {
        __barrier(afterEncoderStages: afterEncoderStages, beforeEncoderStages: beforeEncoderStages, visibilityOptions: visibilityOptions)
    }
}

@available(macOS 26.0, *)
extension MTL4CounterHeap {
    public func resolveCounterRange(_ range: Range<Int>) throws -> Data? { __resolveCounterRange(NSRange(range)) }
    public func invalidateCounterRange(_ range: Range<Int>) { __invalidateCounterRange(NSRange(range)) }
}

// MARK: - Compiling

/// What a completion handler was given, for the async methods: a result, or an error (of
/// Metal's own if it had neither).
private func resume<Result>(_ continuation: CheckedContinuation<Result, any Error>, _ result: Result?, _ error: (any Error)?) {
    if let result {
        continuation.resume(returning: result)
    } else {
        continuation.resume(throwing: error ?? NSError(domain: "MTL4CompilerErrorDomain", code: 0))
    }
}

@available(macOS 26.0, *)
extension MTL4Compiler {
    public func makeComputePipelineState(
        descriptor: MTL4ComputePipelineDescriptor, dynamicLinkingDescriptor: MTL4PipelineStageDynamicLinkingDescriptor? = nil,
        compilerTaskOptions: MTL4CompilerTaskOptions? = nil
    ) throws -> any MTLComputePipelineState {
        try __newComputePipelineState(with: descriptor, dynamicLinkingDescriptor: dynamicLinkingDescriptor, compilerTaskOptions: compilerTaskOptions)
    }

    public func makeComputePipelineState(
        descriptor: MTL4ComputePipelineDescriptor, dynamicLinkingDescriptor: MTL4PipelineStageDynamicLinkingDescriptor? = nil,
        compilerTaskOptions: MTL4CompilerTaskOptions? = nil
    ) async throws -> any MTLComputePipelineState {
        try await withCheckedThrowingContinuation { continuation in
            __newComputePipelineState(
                with: descriptor, dynamicLinkingDescriptor: dynamicLinkingDescriptor, compilerTaskOptions: compilerTaskOptions
            ) { resume(continuation, $0, $1) }
        }
    }

    public func makeRenderPipelineState(
        descriptor: MTL4PipelineDescriptor, dynamicLinkingDescriptor: MTL4RenderPipelineDynamicLinkingDescriptor? = nil,
        compilerTaskOptions: MTL4CompilerTaskOptions? = nil
    ) throws -> any MTLRenderPipelineState {
        try __newRenderPipelineState(with: descriptor, dynamicLinkingDescriptor: dynamicLinkingDescriptor, compilerTaskOptions: compilerTaskOptions)
    }

    public func makeRenderPipelineState(
        descriptor: MTL4PipelineDescriptor, dynamicLinkingDescriptor: MTL4RenderPipelineDynamicLinkingDescriptor? = nil,
        compilerTaskOptions: MTL4CompilerTaskOptions? = nil
    ) async throws -> any MTLRenderPipelineState {
        try await withCheckedThrowingContinuation { continuation in
            __newRenderPipelineState(
                with: descriptor, dynamicLinkingDescriptor: dynamicLinkingDescriptor, compilerTaskOptions: compilerTaskOptions
            ) { resume(continuation, $0, $1) }
        }
    }

    public func makeRenderPipelineStateBySpecialization(descriptor: MTL4PipelineDescriptor, pipeline: any MTLRenderPipelineState) throws
        -> any MTLRenderPipelineState
    {
        try __newRenderPipelineStateBySpecialization(with: descriptor, pipeline: pipeline)
    }

    public func makeRenderPipelineStateBySpecialization(descriptor: MTL4PipelineDescriptor, pipeline: any MTLRenderPipelineState) async throws
        -> any MTLRenderPipelineState
    {
        try await withCheckedThrowingContinuation { continuation in
            __newRenderPipelineStateBySpecialization(with: descriptor, pipeline: pipeline) { resume(continuation, $0, $1) }
        }
    }

    public func makeBinaryFunction(descriptor: MTL4BinaryFunctionDescriptor, compilerTaskOptions: MTL4CompilerTaskOptions? = nil) throws
        -> any MTL4BinaryFunction
    {
        try __newBinaryFunction(with: descriptor, compilerTaskOptions: compilerTaskOptions)
    }

    public func makeBinaryFunction(descriptor: MTL4BinaryFunctionDescriptor, compilerTaskOptions: MTL4CompilerTaskOptions? = nil) async throws
        -> any MTL4BinaryFunction
    {
        try await withCheckedThrowingContinuation { continuation in
            __newBinaryFunction(with: descriptor, compilerTaskOptions: compilerTaskOptions) { resume(continuation, $0, $1) }
        }
    }

    public func makeLibrary(descriptor: MTL4LibraryDescriptor) async throws -> any MTLLibrary {
        try await withCheckedThrowingContinuation { continuation in
            __newLibrary(with: descriptor) { resume(continuation, $0, $1) }
        }
    }

    public func makeDynamicLibrary(library: any MTLLibrary) async throws -> any MTLDynamicLibrary {
        try await withCheckedThrowingContinuation { continuation in
            __newDynamicLibrary(library) { resume(continuation, $0, $1) }
        }
    }

    public func makeDynamicLibrary(url: URL) async throws -> any MTLDynamicLibrary {
        try await withCheckedThrowingContinuation { continuation in
            __newDynamicLibrary(with: url) { resume(continuation, $0, $1) }
        }
    }

    public func makeMachineLearningPipelineState(descriptor: MTL4MachineLearningPipelineDescriptor) throws -> any MTL4MachineLearningPipelineState {
        try __newMachineLearningPipelineState(with: descriptor)
    }

    public func makeMachineLearningPipelineState(descriptor: MTL4MachineLearningPipelineDescriptor) async throws
        -> any MTL4MachineLearningPipelineState
    {
        try await withCheckedThrowingContinuation { continuation in
            __newMachineLearningPipelineState(with: descriptor) { resume(continuation, $0, $1) }
        }
    }
}

@available(macOS 26.0, *)
extension MTL4Archive {
    public func makeComputePipelineState(
        descriptor: MTL4ComputePipelineDescriptor, dynamicLinkingDescriptor: MTL4PipelineStageDynamicLinkingDescriptor? = nil
    ) throws
        -> any MTLComputePipelineState
    {
        if let dynamicLinkingDescriptor {
            return try __newComputePipelineState(with: descriptor, dynamicLinkingDescriptor: dynamicLinkingDescriptor)
        }
        return try __newComputePipelineState(with: descriptor)
    }

    public func makeRenderPipelineState(
        descriptor: MTL4PipelineDescriptor, dynamicLinkingDescriptor: MTL4RenderPipelineDynamicLinkingDescriptor? = nil
    ) throws
        -> any MTLRenderPipelineState
    {
        if let dynamicLinkingDescriptor {
            return try __newRenderPipelineState(with: descriptor, dynamicLinkingDescriptor: dynamicLinkingDescriptor)
        }
        return try __newRenderPipelineState(with: descriptor)
    }
}
