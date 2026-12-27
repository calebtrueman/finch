// SPDX-License-Identifier: MIT OR Apache-2.0
// Metal's Swift overlay, without a device: which Objective-C method each Swift one calls, and
// with what counts and ranges (an object that answers to any selector writes them down), the
// descriptors' Swift initialisers and accessors, and compressed asset files.
import Compression
import Foundation
import Metal

/// Takes any message, prints its selector and its whole-number arguments ("p" for pointers) and
/// answers zero. A completion handler is called with an error.
final class Recorder: NSObject {
    override class func resolveInstanceMethod(_ selector: Selector!) -> Bool {
        let name = NSStringFromSelector(selector)
        guard name.contains(":") || name == "logs", !name.hasPrefix("_") || name.hasSuffix("Async:"), !name.hasPrefix("encodeWith") else {
            return false
        }
        let colons = name.filter { $0 == ":" }.count
        let ranges = name.components(separatedBy: "ange:").count - 1
        let record: @convention(block) (AnyObject, Int, Int, Int, Int, Int, Int) -> Int = { _, a, b, c, d, e, f in
            let arguments = [a, b, c, d, e, f].prefix(colons + ranges).map { $0 >= 0 && $0 < 1 << 20 ? "\($0)" : "p" }
            print("  [\(name)]", name.contains("Bound") ? "" : arguments.joined(separator: " "))
            if name.contains("completionHandler:") {
                let handler = unsafeBitCast([a, b, c, d, e, f][colons - 1], to: (@convention(block) (AnyObject?, NSError?) -> Void).self)
                handler(nil, NSError(domain: "test", code: 5))
            }
            if name.hasSuffix("Async:") { unsafeBitCast(a, to: (@convention(block) (AnyObject?) -> Void).self)(nil) }
            return 0
        }
        return class_addMethod(self, selector, imp_implementationWithBlock(record), "q@:qqqqqq")
    }
}

let recorder = Recorder()
func fake<T>(_ type: T.Type) -> T { unsafeBitCast(recorder, to: type) }

func attempt(_ body: () throws -> Any) {
    do { print("  returned", try body()) } catch let error as NSError where error.domain == "test" { print("  threw", error.code) } catch {
        print("  threw")
    }
}

func attempt(_ body: () async throws -> Any) async {
    do { print("  returned", try await body()) } catch let error as NSError where error.domain == "test" { print("  threw", error.code) } catch {
        print("  threw")
    }
}

func encoders() {
    let buffer = fake(MTLBuffer.self)
    let texture = fake(MTLTexture.self)
    let commands = fake(MTLIndirectCommandBuffer.self)
    let sampler = fake(MTLSamplerState.self)
    let visible = fake(MTLVisibleFunctionTable.self)
    let intersection = fake(MTLIntersectionFunctionTable.self)
    print("blit")
    let blit = fake(MTLBlitCommandEncoder.self)
    blit.fill(buffer: buffer, range: 3..<10, value: 200)
    blit.resetCommandsInBuffer(commands, range: 1..<4)
    blit.copyIndirectCommandBuffer(commands, sourceRange: 1..<4, destination: commands, destinationIndex: 7)
    blit.optimizeIndirectCommandBuffer(commands, range: 0..<0)
    blit.resolveCounters(fake(MTLCounterSampleBuffer.self), range: 2..<4, destinationBuffer: buffer, destinationOffset: 16)
    print("resources")
    buffer.didModifyRange(5..<9)
    buffer.addDebugMarker("marker", range: 5..<9)
    commands.reset(4..<6)
    visible.setFunctions([nil, nil], range: 1..<3)
    intersection.setBuffers([buffer, nil], offsets: [0, 1], range: 1..<3)
    intersection.setFunctions([nil], range: 1..<2)
    intersection.setVisibleFunctionTables([visible], bufferRange: 6..<7)
    print(
        "views", texture.makeTextureView(pixelFormat: .rgba8Unorm, textureType: .type2D, levels: 1..<3, slices: 0..<1) == nil,
        texture.makeTextureView(pixelFormat: .rgba8Unorm, textureType: .type2D, levels: 1..<3, slices: 0..<1, swizzle: MTLTextureSwizzleChannels())
            == nil)
    attempt { try fake(MTLCounterSampleBuffer.self).resolveCounterRange(1..<4) as Any }
    print("compute")
    let compute = fake(MTLComputeCommandEncoder.self)
    compute.useResources([buffer, texture], usage: .read)
    compute.useHeaps([fake(MTLHeap.self)])
    compute.setBuffers([buffer], offsets: [4], range: 2..<3)
    compute.setBuffers([buffer], offsets: [4], attributeStrides: [8], range: 2..<3)
    compute.setTextures([texture, nil], range: 2..<4)
    compute.setSamplerStates([sampler], range: 2..<3)
    compute.setSamplerStates([sampler], lodMinClamps: [0], lodMaxClamps: [1], range: 2..<3)
    compute.memoryBarrier(resources: [buffer])
    compute.executeCommandsInBuffer(commands, range: 1..<3)
    compute.executeCommandsInBuffer(commands, indirectBuffer: buffer, offset: 12)
    compute.setVisibleFunctionTables([visible], bufferRange: 3..<4)
    compute.setIntersectionFunctionTables([intersection], bufferRange: 3..<4)
    print("acceleration")
    let acceleration = fake(MTLAccelerationStructureCommandEncoder.self)
    acceleration.useResources([buffer], usage: .write)
    acceleration.useHeaps([])
    print("arguments")
    let arguments = fake(MTLArgumentEncoder.self)
    arguments.setBuffers([buffer], offsets: [4], range: 2..<3)
    arguments.setTextures([texture], range: 2..<3)
    arguments.setSamplerStates([sampler], range: 2..<3)
    arguments.setRenderPipelineStates([nil], range: 2..<3)
    arguments.setComputePipelineStates([nil], range: 2..<3)
    arguments.setIndirectCommandBuffers([commands], range: 2..<3)
    arguments.setVisibleFunctionTables([visible], range: 2..<3)
    arguments.setIntersectionFunctionTables([intersection], range: 2..<3)
    arguments.setDepthStencilStates([nil], range: 2..<3)
}

func rendering() {
    let buffer = fake(MTLBuffer.self)
    let texture = fake(MTLTexture.self)
    let commands = fake(MTLIndirectCommandBuffer.self)
    let heap = fake(MTLHeap.self)
    let sampler = fake(MTLSamplerState.self)
    let visible = fake(MTLVisibleFunctionTable.self)
    let intersection = fake(MTLIntersectionFunctionTable.self)
    print("render")
    let render = fake(MTLRenderCommandEncoder.self)
    render.useResources([buffer], usage: .read, stages: .vertex)
    render.useHeaps([heap, heap], stages: .fragment)
    render.setViewports([MTLViewport(), MTLViewport()])
    render.setScissorRects([MTLScissorRect()])
    render.setDepthTestBounds(0.25...0.5)
    render.setVertexBuffers([buffer], offsets: [4], range: 2..<3)
    render.setVertexBuffers([buffer], offsets: [4], attributeStrides: [8], range: 2..<3)
    render.setVertexTextures([texture], range: 2..<3)
    render.setVertexSamplerStates([sampler], range: 2..<3)
    render.setVertexSamplerStates([sampler], lodMinClamps: [0], lodMaxClamps: [1], range: 2..<3)
    render.setFragmentBuffers([buffer], offsets: [4], range: 2..<3)
    render.setFragmentTextures([texture], range: 2..<3)
    render.setFragmentSamplerStates([sampler], range: 2..<3)
    render.setFragmentSamplerStates([sampler], lodMinClamps: [0], lodMaxClamps: [1], range: 2..<3)
    render.setTileBuffers([buffer], offsets: [4], range: 2..<3)
    render.setTileTextures([texture], range: 2..<3)
    render.setTileSamplerStates([sampler], range: 2..<3)
    render.setTileSamplerStates([sampler], lodMinClamps: [0], lodMaxClamps: [1], range: 2..<3)
    render.setObjectBuffers([buffer], offsets: [4], range: 2..<3)
    render.setObjectTextures([texture], range: 2..<3)
    render.setObjectSamplerStates([sampler], range: 2..<3)
    render.setObjectSamplerStates([sampler], lodMinClamps: [0], lodMaxClamps: [1], range: 2..<3)
    render.setMeshBuffers([buffer], offsets: [4], range: 2..<3)
    render.setMeshTextures([texture], range: 2..<3)
    render.setMeshSamplerStates([sampler], range: 2..<3)
    render.setMeshSamplerStates([sampler], lodMinClamps: [0], lodMaxClamps: [1], range: 2..<3)
    render.memoryBarrier(resources: [buffer], after: .vertex, before: .fragment)
    render.executeCommandsInBuffer(commands, range: 1..<3)
    render.executeCommandsInBuffer(commands, indirectBuffer: buffer, offset: 12)
    render.setVertexVisibleFunctionTables([visible], bufferRange: 3..<4)
    render.setFragmentVisibleFunctionTables([visible], bufferRange: 3..<4)
    render.setTileVisibleFunctionTables([visible], bufferRange: 3..<4)
    render.setVertexIntersectionFunctionTables([intersection], bufferRange: 3..<4)
    render.setFragmentIntersectionFunctionTables([intersection], bufferRange: 3..<4)
    render.setTileIntersectionFunctionTables([intersection], bufferRange: 3..<4)
}

func devices() async {
    print("device")
    let device = fake(MTLDevice.self)
    let residency = fake(MTLResidencySet.self)
    print("positions", device.getDefaultSamplePositions(sampleCount: 2).map(\.x), device.sampleTimestamps())
    attempt { try device.makeRenderPipelineState(descriptor: MTLMeshRenderPipelineDescriptor(), options: []) }
    residency.addAllocations([fake(MTLBuffer.self)])
    residency.removeAllocations([])
    fake(MTLCommandQueue.self).addResidencySets([residency])
    fake(MTLCommandQueue.self).removeResidencySets([residency, residency])
    let commands = fake(MTLCommandBuffer.self)
    commands.useResidencySets([residency])
    await commands.scheduled()
    await commands.completed()
    attempt { MTLCopyAllDevicesWithObserver { _, _ in }.observer is NSObjectProtocol }
}

@available(macOS 26.0, *)
func metal4() async {
    print("render 4")
    let buffer = fake(MTLBuffer.self)
    let texture = fake(MTLTexture.self)
    let commands = fake(MTLIndirectCommandBuffer.self)
    let residency = fake(MTLResidencySet.self)
    let render = fake(MTL4RenderCommandEncoder.self)
    render.setViewports([MTLViewport()])
    render.setScissorRects([MTLScissorRect(), MTLScissorRect()])
    render.setVertexAmplificationCount(2)
    render.setVertexAmplificationCount([MTLVertexAmplificationViewMapping()])
    render.setDepthTestBounds(0...1)
    render.executeCommands(buffer: commands, range: 1..<3)
    render.barrier(afterQueueStages: .vertex, beforeStages: .fragment)
    render.barrier(afterStages: .vertex, beforeQueueStages: .fragment, visibilityOptions: [])
    render.barrier(afterEncoderStages: .vertex, beforeEncoderStages: .fragment)
    print("compute 4")
    let compute = fake(MTL4ComputeCommandEncoder.self)
    compute.executeCommands(buffer: commands, range: 1..<3)
    compute.fill(buffer: buffer, range: 2..<4, value: 9)
    compute.copyCommands(sourceBuffer: commands, sourceRange: 1..<3, destinationBuffer: commands, destinationIndex: 2)
    compute.resetCommands(buffer: commands, range: 1..<3)
    compute.optimizeCommands(buffer: commands, range: 1..<3)
    compute.copy(
        sourceTexture: texture, sourceSlice: 1, sourceLevel: 2, sourceOrigin: MTLOrigin(), sourceSize: MTLSize(), destinationBuffer: buffer,
        destinationOffset: 0, destinationBytesPerRow: 4, destinationBytesPerImage: 5)
    compute.copy(
        sourceBuffer: buffer, sourceOffset: 1, sourceBytesPerRow: 2, sourceBytesPerImage: 3, sourceSize: MTLSize(), destinationTexture: texture,
        destinationSlice: 0, destinationLevel: 0, destinationOrigin: MTLOrigin())
    print("queue 4")
    let queue = fake(MTL4CommandQueue.self)
    let buffers = fake(MTL4CommandBuffer.self)
    queue.commit([buffers])
    queue.commit([buffers, buffers], options: MTL4CommitOptions())
    queue.addResidencySets([residency])
    queue.removeResidencySets([residency])
    queue.updateMappings(texture: texture, heap: nil, operations: [])
    queue.updateMappings(buffer: buffer, heap: nil, operations: [])
    queue.copyMappings(sourceTexture: texture, destinationTexture: texture, operations: [])
    queue.copyMappings(sourceBuffer: buffer, destinationBuffer: buffer, operations: [])
    buffers.useResidencySets([residency])
    buffers.resolveCounterHeap(fake(MTL4CounterHeap.self), range: 1..<3, buffer: MTL4BufferRange())
    attempt { try fake(MTL4CounterHeap.self).resolveCounterRange(1..<4) as Any }
    fake(MTL4CounterHeap.self).invalidateCounterRange(1..<4)
    _ = fake(MTLResourceViewPool.self).copyResourceViews(sourcePool: fake(MTLResourceViewPool.self), sourceRange: 1..<3, destinationIndex: 6)
    print("compiler 4")
    let compiler = fake(MTL4Compiler.self)
    let archive = fake(MTL4Archive.self)
    let library = fake(MTLLibrary.self)
    let pipeline = fake(MTLRenderPipelineState.self)
    let computing = MTL4ComputePipelineDescriptor()
    let rendering = MTL4RenderPipelineDescriptor()
    let linking = MTL4PipelineStageDynamicLinkingDescriptor()
    let renderLinking = MTL4RenderPipelineDynamicLinkingDescriptor()
    await attempt { try await compiler.makeComputePipelineState(descriptor: computing) }
    await attempt { try await compiler.makeComputePipelineState(descriptor: computing, dynamicLinkingDescriptor: linking) }
    await attempt { try await compiler.makeRenderPipelineState(descriptor: rendering) }
    await attempt { try await compiler.makeRenderPipelineState(descriptor: rendering, dynamicLinkingDescriptor: renderLinking) }
    await attempt { try await compiler.makeRenderPipelineStateBySpecialization(descriptor: rendering, pipeline: pipeline) }
    await attempt { try await compiler.makeBinaryFunction(descriptor: MTL4BinaryFunctionDescriptor()) }
    await attempt { try await compiler.makeLibrary(descriptor: MTL4LibraryDescriptor()) }
    await attempt { try await compiler.makeDynamicLibrary(library: library) }
    await attempt { try await compiler.makeDynamicLibrary(url: URL(fileURLWithPath: "/")) }
    await attempt { try await compiler.makeMachineLearningPipelineState(descriptor: MTL4MachineLearningPipelineDescriptor()) }
    func now() {
        attempt { try compiler.makeComputePipelineState(descriptor: computing) }
        attempt { try compiler.makeComputePipelineState(descriptor: computing, dynamicLinkingDescriptor: linking) }
        attempt { try compiler.makeRenderPipelineState(descriptor: rendering) }
        attempt { try compiler.makeRenderPipelineState(descriptor: rendering, dynamicLinkingDescriptor: renderLinking) }
        attempt { try compiler.makeRenderPipelineStateBySpecialization(descriptor: rendering, pipeline: pipeline) }
        attempt { try compiler.makeBinaryFunction(descriptor: MTL4BinaryFunctionDescriptor()) }
        attempt { try compiler.makeMachineLearningPipelineState(descriptor: MTL4MachineLearningPipelineDescriptor()) }
        attempt { try archive.makeComputePipelineState(descriptor: computing) }
        attempt { try archive.makeComputePipelineState(descriptor: computing, dynamicLinkingDescriptor: linking) }
        attempt { try archive.makeRenderPipelineState(descriptor: rendering) }
        attempt { try archive.makeRenderPipelineState(descriptor: rendering, dynamicLinkingDescriptor: renderLinking) }
    }
    now()
}

func descriptors() {
    print("descriptors")
    let layer = MTLRasterizationRateLayerDescriptor(horizontal: [1, 0.5, 0.25], vertical: [1, 0.75])
    layer.horizontal[1] = 0.625
    print("layer", layer.sampleCount.width, layer.sampleCount.height, (0..<3).map { layer.horizontal[$0] }, (0..<2).map { layer.vertical[$0] })
    let size = MTLSize(width: 640, height: 480, depth: 0)
    for map in [
        MTLRasterizationRateMapDescriptor(screenSize: size), .init(screenSize: size, layer: layer, label: "one"),
        .init(screenSize: size, layers: [layer, layer]),
    ] {
        print("map", map.screenSize.width, map.screenSize.height, map.layerCount, map.label as Any, map.layers[0]?.sampleCount.width as Any)
    }
    let pass = MTLRenderPassDescriptor()
    print("pass", pass.getSamplePositions().count)
    pass.setSamplePositions([MTLSamplePosition(x: 0.25, y: 0.5), MTLSamplePosition(x: 0.75, y: 0)])
    print("pass", pass.getSamplePositions().map { [$0.x, $0.y] })
    pass.setSamplePositions([])
    print("pass", pass.getSamplePositions().count)
    let constants = MTLFunctionConstantValues()
    constants.setConstantValues([1, 2] as [Int32], type: .int, range: 0..<2)
    guard #available(macOS 26.0, *) else { return }
    let pass4 = MTL4RenderPassDescriptor()
    pass4.samplePositions = [MTLSamplePosition(x: 0.25, y: 0.5), MTLSamplePosition(x: 0.5, y: 0)]
    print("pass 4", pass4.samplePositions.map { [$0.x, $0.y] })
    let map = MTLLogicalToPhysicalColorAttachmentMap()
    print("attachments", (0..<8).map { map[$0] })
    map[2] = 5
    print("attachments", (0..<8).map { map[$0] })
    for extents in [[3, 4, 5], [], [7], [Int](repeating: 2, count: 16), [Int](repeating: 2, count: 17), [0, -1]] {
        let tensor = MTLTensorExtents(extents)
        print("extents", extents.count, tensor?.rank as Any, tensor?.extents as Any)
    }
    let view = MTLTextureViewDescriptor()
    print("view", view.levelRange, view.sliceRange)
    view.levelRange = 1..<4
    view.sliceRange = 2..<3
    print("view", view.levelRange, view.sliceRange)
    let learning = MTL4MachineLearningPipelineDescriptor()
    learning.setInputDimensions([MTLTensorExtents([3, 4])!, MTLTensorExtents([5])!], bufferIndex: 2)
    print("inputs", (0..<5).map { learning.inputDimensions(bufferIndex: $0)?.extents as Any })
}

func files() {
    print("files", MTLIOCompressionContextDefaultChunkSize(), MTLIOCreateCompressionContext("/no/such/directory/file", .zlib, 0) == nil)
    let path = NSTemporaryDirectory() + "finch-metal-overlay-\(getpid())"
    defer { unlink(path) }
    let text = [UInt8]((0..<3000).map { UInt8(97 + $0 / 7 % 5) })
    let methods: [(String, MTLIOCompressionMethod, compression_algorithm)] = [
        ("zlib", .zlib, COMPRESSION_ZLIB), ("lzfse", .lzfse, COMPRESSION_LZFSE), ("lz4", .lz4, COMPRESSION_LZ4_RAW),
        ("lzma", .lzma, COMPRESSION_LZMA),
    ]
    for (name, method, algorithm) in methods {
        for (size, chunk) in [(3000, 1024), (2048, 1024), (0, 1024), (20, 7), (3000, 0)] {
            guard let context = MTLIOCreateCompressionContext(path, method, chunk) else {
                print("no context")
                continue
            }
            MTLIOCompressionContextAppendData(context, text, size / 3)
            text.withUnsafeBytes { MTLIOCompressionContextAppendData(context, $0.baseAddress! + size / 3, size - size / 3) }
            let status = MTLIOFlushAndDestroyCompressionContext(context)
            let file = [UInt8](try! Data(contentsOf: URL(fileURLWithPath: path)))
            func word(_ index: Int) -> Int { (0..<8).reduce(0) { $0 | Int(file[index * 8 + $1]) << ($1 * 8) } }
            var read: [UInt8] = []
            var packed: [Int] = []
            for index in 0..<word(2) {
                let part = Array(file[word(4 + index * 3)...].prefix(word(5 + index * 3)))
                packed.append(word(3 + index * 3))
                if packed.last == 0 {
                    read += part
                    continue
                }
                var out = [UInt8](repeating: 0, count: word(1) + 1)
                read +=
                    out.prefix(compression_decode_buffer(&out, out.count, part, part.count, nil, algorithm)).isEmpty
                    ? [] : out.prefix(min(word(1), size - read.count))
            }
            // (whether LZ4 gains on so little is up to its encoder)
            print("file", name, size, chunk, status.rawValue, String(word(0), radix: 16), word(1), name == "lz4" ? "-" : "\(packed)", word(4), read == Array(text.prefix(size)))
        }
    }
}

@main struct MetalOverlayTest {
    static func main() async {
        var image = Dl_info()
        dladdr(dlsym(UnsafeMutableRawPointer(bitPattern: -2), "$s5Metal15MTLLogContainerVMn"), &image)
        print("image", image.dli_fname.map { String(cString: $0) } ?? "none")
        encoders()
        rendering()
        await devices()
        if #available(macOS 26.0, *) { await metal4() }
        descriptors()
        files()
    }
}
