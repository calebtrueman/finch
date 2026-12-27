// SPDX-License-Identifier: MIT OR Apache-2.0
// What Metal's Swift half has gained since swift-5.2.5 (whose Metal.swift this is built with):
// arrays and ranges in place of pointers, counts and NSRanges, over the methods Metal's API
// notes keep private to Swift ("__").
import Foundation
@_exported import Metal

// MARK: - Commands

extension MTLBlitCommandEncoder {
    @available(macOS 10.15, *)
    public func resolveCounters(
        _ sampleBuffer: any MTLCounterSampleBuffer, range: Range<Int>, destinationBuffer: any MTLBuffer, destinationOffset: Int
    ) {
        __resolveCounters(sampleBuffer, in: NSRange(range), destinationBuffer: destinationBuffer, destinationOffset: destinationOffset)
    }
}

/// The messages a command buffer's shaders logged.
@available(macOS 11.0, *)
public struct MTLLogContainer: Sequence {
    public typealias Element = MTLFunctionLog
    fileprivate let log: any __MTLLogContainer

    public struct Iterator: IteratorProtocol {
        private var messages: NSFastEnumerationIterator

        fileprivate init(_ log: any __MTLLogContainer) { messages = NSFastEnumerationIterator(log) }
        public mutating func next() -> (any MTLFunctionLog)? { messages.next() as? any MTLFunctionLog }
    }

    public func makeIterator() -> Iterator { Iterator(log) }
}

/// The waiting methods under names of their own: the SDK has them unavailable to async code,
/// and doesn't have the two that take a handler (the back-deployed functions below, which
/// programs carry copies of, call them on macOS 26).
@usableFromInline
@objc protocol __MTLObjCProxy: NSObjectProtocol {
    @objc(__waitUntilScheduledAsync:) func __waitUntilScheduledAsync(_: @escaping (any MTLCommandBuffer) -> Void)
    @objc(__waitUntilCompletedAsync:) func __waitUntilCompletedAsync(_: @escaping (any MTLCommandBuffer) -> Void)
    @objc(waitUntilScheduled) func __waitUntilScheduledSync()
    @objc(waitUntilCompleted) func __waitUntilCompletedSync()
}

@available(macOS 10.11, *)
extension MTLCommandBuffer {
    @available(macOS 11.0, *)
    public var logs: MTLLogContainer { MTLLogContainer(log: __logs) }

    @available(macOS 15.0, *)
    public func useResidencySets(_ residencySets: [any MTLResidencySet]) { __useResidencySets(residencySets, count: residencySets.count) }

    @available(macOS 10.15, *)
    @backDeployed(before: macOS 26.0)
    public func scheduled() async {
        if #available(macOS 26.0, *) {
            await withUnsafeContinuation { continuation in
                unsafeBitCast(self, to: __MTLObjCProxy.self).__waitUntilScheduledAsync { _ in continuation.resume() }
            }
        } else {
            unsafeBitCast(self, to: __MTLObjCProxy.self).__waitUntilScheduledSync()
        }
    }

    @available(macOS 10.15, *)
    @backDeployed(before: macOS 26.0)
    public func completed() async {
        if #available(macOS 26.0, *) {
            await withUnsafeContinuation { continuation in
                unsafeBitCast(self, to: __MTLObjCProxy.self).__waitUntilCompletedAsync { _ in continuation.resume() }
            }
        } else {
            unsafeBitCast(self, to: __MTLObjCProxy.self).__waitUntilCompletedSync()
        }
    }
}

@available(macOS 10.14, *)
extension MTLSharedEvent {
    @available(macOS 10.15, *)
    @backDeployed(before: macOS 26.0)
    public func valueSignaled(_ value: UInt64) async {
        await withUnsafeContinuation { continuation in
            let listener: MTLSharedEventListener
            if #available(macOS 26.0, *) {
                listener = .shared()
            } else {
                listener = MTLSharedEventListener()
            }
            notify(listener, atValue: value) { _, _ in continuation.resume() }
        }
    }
}

@available(macOS 11.0, *)
extension MTLAccelerationStructureCommandEncoder {
    public func useResources(_ resources: [any MTLResource], usage: MTLResourceUsage) { __use(resources, count: resources.count, usage: usage) }
    public func useHeaps(_ heaps: [any MTLHeap]) { __use(heaps, count: heaps.count) }
}

@available(macOS 11.0, *)
extension MTLVisibleFunctionTable {
    public func setFunctions(_ functions: [(any MTLFunctionHandle)?], range: Range<Int>) { __setFunctions(functions, with: NSRange(range)) }
}

@available(macOS 11.0, *)
extension MTLIntersectionFunctionTable {
    public func setBuffers(_ buffers: [(any MTLBuffer)?], offsets: [Int], range: Range<Int>) {
        __setBuffers(buffers, offsets: offsets, with: NSRange(range))
    }
    public func setFunctions(_ functions: [(any MTLFunctionHandle)?], range: Range<Int>) { __setFunctions(functions, with: NSRange(range)) }

    public func setVisibleFunctionTables(_ functionTables: [(any MTLVisibleFunctionTable)?], bufferRange: Range<Int>) {
        __setVisibleFunctionTables(functionTables, withBufferRange: NSRange(bufferRange))
    }
}

@available(macOS 10.11, *)
extension MTLComputeCommandEncoder {
    @available(macOS 14.0, *)
    public func setBuffers(_ buffers: [(any MTLBuffer)?], offsets: [Int], attributeStrides: [Int], range: Range<Int>) {
        __setBuffers(buffers, offsets: offsets, attributeStrides: attributeStrides, with: NSRange(range))
    }

    @available(macOS 11.0, *)
    @_alwaysEmitIntoClient public func executeCommandsInBuffer(_ buffer: any MTLIndirectCommandBuffer, range: Range<Int>) {
        __executeCommands(in: buffer, with: NSRange(location: range.lowerBound, length: range.count))
    }

    @available(macOS 11.0, *)
    @_alwaysEmitIntoClient public func executeCommandsInBuffer(
        _ buffer: any MTLIndirectCommandBuffer, indirectBuffer indirectRangeBuffer: any MTLBuffer, offset: Int
    ) {
        __executeCommands(in: buffer, indirectBuffer: indirectRangeBuffer, indirectBufferOffset: offset)
    }

    @available(macOS 11.0, *)
    public func setVisibleFunctionTables(_ visibleFunctionTables: [(any MTLVisibleFunctionTable)?], bufferRange: Range<Int>) {
        __setVisibleFunctionTables(visibleFunctionTables, withBufferRange: NSRange(bufferRange))
    }

    @available(macOS 11.0, *)
    public func setIntersectionFunctionTables(_ intersectionFunctionTables: [(any MTLIntersectionFunctionTable)?], bufferRange: Range<Int>) {
        __setIntersectionFunctionTables(intersectionFunctionTables, withBufferRange: NSRange(bufferRange))
    }
}

@available(macOS 10.11, *)
extension MTLRenderCommandEncoder {
    @available(macOS 10.15, *)
    @_alwaysEmitIntoClient public func useResources(_ resources: [any MTLResource], usage: MTLResourceUsage, stages: MTLRenderStages) {
        __use(resources, count: resources.count, usage: usage, stages: stages)
    }

    @available(macOS 10.15, *)
    @_alwaysEmitIntoClient public func useHeaps(_ heaps: [any MTLHeap], stages: MTLRenderStages) { __use(heaps, count: heaps.count, stages: stages) }

    @available(macOS, introduced: 10.15, deprecated: 13.0, renamed: "useResource(_:usage:stages:)")
    @_alwaysEmitIntoClient public func use(_ resource: any MTLResource, usage: MTLResourceUsage, stages: MTLRenderStages) {
        useResource(resource, usage: usage, stages: stages)
    }

    @available(macOS, introduced: 10.15, deprecated: 13.0, renamed: "useResources(_:usage:stages:)")
    @_alwaysEmitIntoClient public func use(_ resources: UnsafePointer<any MTLResource>, count: Int, usage: MTLResourceUsage, stages: MTLRenderStages)
    {
        __use(resources, count: count, usage: usage, stages: stages)
    }

    @available(macOS, introduced: 10.15, deprecated: 13.0, renamed: "useHeap(_:stages:)")
    @_alwaysEmitIntoClient public func use(_ heap: any MTLHeap, stages: MTLRenderStages) { useHeap(heap, stages: stages) }

    @available(macOS, introduced: 10.15, deprecated: 13.0, renamed: "useHeaps(_:stages:)")
    @_alwaysEmitIntoClient public func use(_ heaps: UnsafePointer<any MTLHeap>, count: Int, stages: MTLRenderStages) {
        __use(heaps, count: count, stages: stages)
    }

    @available(macOS 26.0, *)
    public func setDepthTestBounds(_ bounds: ClosedRange<Float>) { __setDepthTestMinBound(bounds.lowerBound, maxBound: bounds.upperBound) }

    @available(macOS 14.0, *)
    public func setVertexBuffers(_ buffers: [(any MTLBuffer)?], offsets: [Int], attributeStrides: [Int], range: Range<Int>) {
        __setVertexBuffers(buffers, offsets: offsets, attributeStrides: attributeStrides, with: NSRange(range))
    }

    // Tile, object and mesh shaders' arguments.

    @available(macOS 11.0, *)
    @_alwaysEmitIntoClient public func setTileBuffers(_ buffers: [(any MTLBuffer)?], offsets: [Int], range: Range<Int>) {
        __setTileBuffers(buffers, offsets: offsets, with: NSRange(location: range.lowerBound, length: range.count))
    }

    @available(macOS 11.0, *)
    @_alwaysEmitIntoClient public func setTileTextures(_ textures: [(any MTLTexture)?], range: Range<Int>) {
        __setTileTextures(textures, with: NSRange(location: range.lowerBound, length: range.count))
    }

    @available(macOS 11.0, *)
    @_alwaysEmitIntoClient public func setTileSamplerStates(_ samplers: [(any MTLSamplerState)?], range: Range<Int>) {
        __setTileSamplerStates(samplers, with: NSRange(location: range.lowerBound, length: range.count))
    }

    @available(macOS 11.0, *)
    @_alwaysEmitIntoClient public func setTileSamplerStates(
        _ samplers: [(any MTLSamplerState)?], lodMinClamps: [Float], lodMaxClamps: [Float], range: Range<Int>
    ) {
        __setTileSamplerStates(
            samplers, lodMinClamps: lodMinClamps, lodMaxClamps: lodMaxClamps, with: NSRange(location: range.lowerBound, length: range.count))
    }

    @available(macOS 13.0, *)
    public func setObjectBuffers(_ buffers: [(any MTLBuffer)?], offsets: [Int], range: Range<Int>) {
        __setObjectBuffers(buffers, offsets: offsets, with: NSRange(range))
    }

    @available(macOS 13.0, *)
    public func setObjectTextures(_ textures: [(any MTLTexture)?], range: Range<Int>) { __setObjectTextures(textures, with: NSRange(range)) }

    @available(macOS 13.0, *)
    public func setObjectSamplerStates(_ samplers: [(any MTLSamplerState)?], range: Range<Int>) {
        __setObjectSamplerStates(samplers, with: NSRange(range))
    }

    @available(macOS 13.0, *)
    public func setObjectSamplerStates(_ samplers: [(any MTLSamplerState)?], lodMinClamps: [Float], lodMaxClamps: [Float], range: Range<Int>) {
        __setObjectSamplerStates(samplers, lodMinClamps: lodMinClamps, lodMaxClamps: lodMaxClamps, with: NSRange(range))
    }

    @available(macOS 13.0, *)
    public func setMeshBuffers(_ buffers: [(any MTLBuffer)?], offsets: [Int], range: Range<Int>) {
        __setMeshBuffers(buffers, offsets: offsets, with: NSRange(range))
    }

    @available(macOS 13.0, *)
    public func setMeshTextures(_ textures: [(any MTLTexture)?], range: Range<Int>) { __setMeshTextures(textures, with: NSRange(range)) }

    @available(macOS 13.0, *)
    public func setMeshSamplerStates(_ samplers: [(any MTLSamplerState)?], range: Range<Int>) {
        __setMeshSamplerStates(samplers, with: NSRange(range))
    }

    @available(macOS 13.0, *)
    public func setMeshSamplerStates(_ samplers: [(any MTLSamplerState)?], lodMinClamps: [Float], lodMaxClamps: [Float], range: Range<Int>) {
        __setMeshSamplerStates(samplers, lodMinClamps: lodMinClamps, lodMaxClamps: lodMaxClamps, with: NSRange(range))
    }

    // Function tables, which take the places of buffers.

    @available(macOS 12.0, *)
    public func setVertexVisibleFunctionTables(_ functionTables: [(any MTLVisibleFunctionTable)?], bufferRange: Range<Int>) {
        __setVertexVisibleFunctionTables(functionTables, withBufferRange: NSRange(bufferRange))
    }

    @available(macOS 12.0, *)
    public func setVertexIntersectionFunctionTables(_ functionTables: [(any MTLIntersectionFunctionTable)?], bufferRange: Range<Int>) {
        __setVertexIntersectionFunctionTables(functionTables, withBufferRange: NSRange(bufferRange))
    }

    @available(macOS 12.0, *)
    public func setFragmentVisibleFunctionTables(_ functionTables: [(any MTLVisibleFunctionTable)?], bufferRange: Range<Int>) {
        __setFragmentVisibleFunctionTables(functionTables, withBufferRange: NSRange(bufferRange))
    }

    @available(macOS 12.0, *)
    public func setFragmentIntersectionFunctionTables(_ functionTables: [(any MTLIntersectionFunctionTable)?], bufferRange: Range<Int>) {
        __setFragmentIntersectionFunctionTables(functionTables, withBufferRange: NSRange(bufferRange))
    }

    @available(macOS 12.0, *)
    public func setTileVisibleFunctionTables(_ functionTables: [(any MTLVisibleFunctionTable)?], bufferRange: Range<Int>) {
        __setTileVisibleFunctionTables(functionTables, withBufferRange: NSRange(bufferRange))
    }

    @available(macOS 12.0, *)
    public func setTileIntersectionFunctionTables(_ functionTables: [(any MTLIntersectionFunctionTable)?], bufferRange: Range<Int>) {
        __setTileIntersectionFunctionTables(functionTables, withBufferRange: NSRange(bufferRange))
    }
}

// MARK: - Devices and resources

@available(macOS 10.11, *)
extension MTLDevice {
    /// The CPU's and the GPU's clocks at the same moment.
    @available(macOS 10.15, *)
    public func sampleTimestamps() -> (cpu: MTLTimestamp, gpu: MTLTimestamp) {
        var cpu: MTLTimestamp = 0
        var gpu: MTLTimestamp = 0
        __sampleTimestamps(&cpu, gpuTimestamp: &gpu)
        return (cpu, gpu)
    }

    @_alwaysEmitIntoClient public func makeLibrary(data: DispatchData) throws -> any MTLLibrary { try makeLibrary(data: data as __DispatchData) }

    @_alwaysEmitIntoClient public func makeComputePipelineState(descriptor: MTLComputePipelineDescriptor, options: MTLPipelineOption) throws -> (
        any MTLComputePipelineState, MTLComputePipelineReflection?
    ) {
        var reflection: MTLAutoreleasedComputePipelineReflection?
        let pipeline = try makeComputePipelineState(descriptor: descriptor, options: options, reflection: &reflection)
        return (pipeline, reflection)
    }

    @_alwaysEmitIntoClient public func makeRenderPipelineState(descriptor: MTLRenderPipelineDescriptor, options: MTLPipelineOption) throws -> (
        any MTLRenderPipelineState, MTLRenderPipelineReflection?
    ) {
        var reflection: MTLAutoreleasedRenderPipelineReflection?
        let pipeline = try makeRenderPipelineState(descriptor: descriptor, options: options, reflection: &reflection)
        return (pipeline, reflection)
    }

    @available(macOS 11.0, *)
    @_alwaysEmitIntoClient public func makeRenderPipelineState(tileDescriptor: MTLTileRenderPipelineDescriptor, options: MTLPipelineOption) throws
        -> (
            any MTLRenderPipelineState, MTLRenderPipelineReflection?
        )
    {
        var reflection: MTLAutoreleasedRenderPipelineReflection?
        let pipeline = try makeRenderPipelineState(tileDescriptor: tileDescriptor, options: options, reflection: &reflection)
        return (pipeline, reflection)
    }

    @available(macOS 13.0, *)
    public func makeRenderPipelineState(descriptor: MTLMeshRenderPipelineDescriptor, options: MTLPipelineOption) throws -> (
        any MTLRenderPipelineState, MTLRenderPipelineReflection?
    ) {
        var reflection: MTLAutoreleasedRenderPipelineReflection?
        let pipeline = try __newRenderPipelineState(withMeshDescriptor: descriptor, options: options, reflection: &reflection)
        return (pipeline, reflection)
    }
}

@available(macOS 10.15, *)
extension MTLCounterSampleBuffer {
    public func resolveCounterRange(_ range: Range<Int>) throws -> Data? { __resolveCounterRange(NSRange(range)) }
}

/// Nil if the file can't be made. (The string is copied for as long as the C function needs it.)
@available(macOS 13.0, *)
public func MTLIOCreateCompressionContext(_ path: String, _ type: MTLIOCompressionMethod, _ chunkSize: Int) -> MTLIOCompressionContext? {
    __MTLIOCreateCompressionContext(path, type, chunkSize)
}

@available(macOS 15.0, *)
extension MTLResidencySet {
    public func addAllocations(_ allocations: [any MTLAllocation]) { __addAllocations(allocations, count: allocations.count) }
    public func removeAllocations(_ allocations: [any MTLAllocation]) { __removeAllocations(allocations, count: allocations.count) }
}

@available(macOS 10.11, *)
extension MTLCommandQueue {
    @available(macOS 15.0, *)
    public func addResidencySets(_ residencySets: [any MTLResidencySet]) { __addResidencySets(residencySets, count: residencySets.count) }

    @available(macOS 15.0, *)
    public func removeResidencySets(_ residencySets: [any MTLResidencySet]) { __removeResidencySets(residencySets, count: residencySets.count) }
}

@available(macOS 10.13, *)
extension MTLArgumentEncoder {
    @available(macOS 11.0, *)
    @_alwaysEmitIntoClient public func setComputePipelineStates(_ pipelines: [(any MTLComputePipelineState)?], range: Range<Int>) {
        __setComputePipelineStates(pipelines, with: NSRange(location: range.lowerBound, length: range.count))
    }

    @available(macOS 11.0, *)
    public func setVisibleFunctionTables(_ visibleFunctionTables: [(any MTLVisibleFunctionTable)?], range: Range<Int>) {
        __setVisibleFunctionTables(visibleFunctionTables, withBufferRange: NSRange(range))
    }

    @available(macOS 11.0, *)
    public func setIntersectionFunctionTables(_ intersectionFunctionTables: [(any MTLIntersectionFunctionTable)?], range: Range<Int>) {
        __setIntersectionFunctionTables(intersectionFunctionTables, withBufferRange: NSRange(range))
    }

    @available(macOS 26.0, *)
    public func setDepthStencilStates(_ depthStencilStates: [(any MTLDepthStencilState)?], range: Range<Int>) {
        __setDepthStencilStates(depthStencilStates, with: NSRange(range))
    }
}

@available(macOS 10.11, *)
extension MTLTexture {
    @available(macOS 10.15, *)
    public func makeTextureView(
        pixelFormat: MTLPixelFormat, textureType: MTLTextureType, levels levelRange: Range<Int>, slices sliceRange: Range<Int>,
        swizzle: MTLTextureSwizzleChannels
    ) -> (any MTLTexture)? {
        __newTextureView(with: pixelFormat, textureType: textureType, levels: NSRange(levelRange), slices: NSRange(sliceRange), swizzle: swizzle)
    }
}

@available(macOS 26.0, *)
extension MTLResourceViewPool {
    public func copyResourceViews(sourcePool: any MTLResourceViewPool, sourceRange: Range<Int>, destinationIndex: Int) -> MTLResourceID {
        __copyResourceViews(from: sourcePool, sourceRange: NSRange(sourceRange), destinationIndex: destinationIndex)
    }
}

// MARK: - Descriptors

/// The array's own subscript, which Swift imports neither as one nor as methods.
@objc private protocol Samples {
    @objc(objectAtIndexedSubscript:) func number(at index: Int) -> NSNumber
    @objc(setObject:atIndexedSubscript:) func setNumber(_ number: NSNumber, at index: Int)
}

@available(macOS 10.15.4, *)
extension MTLRasterizationRateSampleArray {
    public subscript(index: Int) -> Float {
        get { unsafeBitCast(self, to: Samples.self).number(at: index).floatValue }
        set { unsafeBitCast(self, to: Samples.self).setNumber(NSNumber(value: newValue), at: index) }
    }
}

@available(macOS 10.15.4, *)
extension MTLRasterizationRateLayerDescriptor {
    public convenience init(horizontal: [Float], vertical: [Float]) {
        self.init(__sampleCount: MTLSize(width: horizontal.count, height: vertical.count, depth: 0), horizontal: horizontal, vertical: vertical)
    }
}

@available(macOS 10.15.4, *)
extension MTLRasterizationRateMapDescriptor {
    public convenience init(screenSize: MTLSize, label: String? = nil) {
        self.init()
        self.screenSize = screenSize
        self.label = label
    }

    public convenience init(screenSize: MTLSize, layer: MTLRasterizationRateLayerDescriptor, label: String? = nil) {
        self.init(screenSize: screenSize, layers: [layer], label: label)
    }

    public convenience init(screenSize: MTLSize, layers: [MTLRasterizationRateLayerDescriptor], label: String? = nil) {
        self.init(screenSize: screenSize, label: label)
        for (index, layer) in layers.enumerated() { setLayer(layer, at: index) }
    }
}

@available(macOS 26.0, *)
extension MTL4RenderPassDescriptor {
    public var samplePositions: [MTLSamplePosition] {
        get {
            var positions = [MTLSamplePosition](repeating: MTLSamplePosition(x: 0, y: 0), count: __getSamplePositions(nil, count: 0))
            __getSamplePositions(&positions, count: positions.count)
            return positions
        }
        set(positions) { __setSamplePositions(positions, count: positions.count) }
    }
}

@available(macOS 26.0, *)
extension MTLLogicalToPhysicalColorAttachmentMap {
    public subscript(logicalIndex: Int) -> Int {
        get { __getPhysicalIndex(forLogicalIndex: logicalIndex) }
        set(physicalIndex) { __setPhysicalIndex(physicalIndex, forLogicalIndex: logicalIndex) }
    }
}

@available(macOS 26.0, *)
extension MTLTensorExtents {
    public convenience init?(_ values: [Int]) { self.init(__rank: values.count, values: values) }
    public var extents: [Int] { (0..<rank).map { __extent(atDimensionIndex: $0) } }
}

@available(macOS 26.0, *)
extension MTL4MachineLearningPipelineDescriptor {
    /// For the buffers from bufferIndex on.
    public func setInputDimensions(_ dimensions: [MTLTensorExtents], bufferIndex: Int) {
        __setInputDimensions(dimensions, with: NSRange(location: bufferIndex, length: dimensions.count))
    }
}

@available(macOS 26.0, *)
extension MTLTextureViewDescriptor {
    public var levelRange: Range<Int> {
        get { Range(__levelRange)! }
        set(value) { __levelRange = NSRange(value) }
    }

    public var sliceRange: Range<Int> {
        get { Range(__sliceRange)! }
        set(value) { __sliceRange = NSRange(value) }
    }
}
