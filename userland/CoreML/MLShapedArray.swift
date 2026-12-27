// SPDX-License-Identifier: MIT OR Apache-2.0
// Shaped arrays: values over memory that is shared until one of them is changed.
import CoreVideo
import Foundation

@available(macOS 12.0, iOS 15.0, watchOS 8.0, tvOS 15.0, *)
public protocol MLShapedArrayScalar { static var multiArrayDataType: MLMultiArrayDataType { get } }
@available(macOS 12.0, iOS 15.0, watchOS 8.0, tvOS 15.0, *)
extension Int32: MLShapedArrayScalar { public static var multiArrayDataType: MLMultiArrayDataType { .int32 } }
@available(macOS 26.0, iOS 26.0, tvOS 26.0, watchOS 26.0, visionOS 26.0, *)
extension Int8: MLShapedArrayScalar { public static var multiArrayDataType: MLMultiArrayDataType { .int8 } }
@available(macOS 12.0, iOS 15.0, watchOS 8.0, tvOS 15.0, *)
extension Double: MLShapedArrayScalar { public static var multiArrayDataType: MLMultiArrayDataType { .double } }
@available(macOS 12.0, iOS 15.0, watchOS 8.0, tvOS 15.0, *)
extension Float: MLShapedArrayScalar { public static var multiArrayDataType: MLMultiArrayDataType { .float32 } }
@available(macOS 15.0, iOS 16.0, watchOS 9.0, tvOS 16.0, *)
extension Float16: MLShapedArrayScalar { public static var multiArrayDataType: MLMultiArrayDataType { .float16 } }

@available(macOS 12.0, iOS 15.0, watchOS 8.0, tvOS 15.0, *)
public protocol MLShapedArrayRangeExpression { func relative(toShapedArrayAxis range: Range<Int>) -> Range<Int> }
@available(macOS 12.0, iOS 15.0, watchOS 8.0, tvOS 15.0, *)
extension Range: MLShapedArrayRangeExpression where Bound == Int {
    public func relative(toShapedArrayAxis range: Range<Int>) -> Range<Int> { self }
}
@available(macOS 12.0, iOS 15.0, watchOS 8.0, tvOS 15.0, *)
extension PartialRangeFrom: MLShapedArrayRangeExpression where Bound == Int {
    public func relative(toShapedArrayAxis range: Range<Int>) -> Range<Int> { lowerBound..<range.upperBound }
}
@available(macOS 12.0, iOS 15.0, watchOS 8.0, tvOS 15.0, *)
extension PartialRangeUpTo: MLShapedArrayRangeExpression where Bound == Int {
    public func relative(toShapedArrayAxis range: Range<Int>) -> Range<Int> { range.lowerBound..<upperBound }
}
@available(macOS 12.0, iOS 15.0, watchOS 8.0, tvOS 15.0, *)
extension ClosedRange: MLShapedArrayRangeExpression where Bound == Int {
    public func relative(toShapedArrayAxis range: Range<Int>) -> Range<Int> { lowerBound..<(upperBound + 1) }
}
@available(macOS 12.0, iOS 15.0, watchOS 8.0, tvOS 15.0, *)
extension PartialRangeThrough: MLShapedArrayRangeExpression where Bound == Int {
    public func relative(toShapedArrayAxis range: Range<Int>) -> Range<Int> { range.lowerBound..<(upperBound + 1) }
}

@available(macOS 12.0, iOS 15.0, watchOS 8.0, tvOS 15.0, *)
public protocol MLShapedArrayProtocol<Scalar>: ExpressibleByArrayLiteral, MutableCollection, RandomAccessCollection where Index == Int {
    associatedtype Scalar: MLShapedArrayScalar
    init(bytesNoCopy bytes: UnsafeRawPointer, shape: [Int], strides: [Int], deallocator: Data.Deallocator)
    init(unsafeUninitializedShape shape: [Int], initializingWith initializer: (_ ptr: inout UnsafeMutableBufferPointer<Scalar>, _ strides: [Int]) throws -> Void) rethrows
    var shape: [Int] { get }
    var strides: [Int] { get }
    subscript<C: Collection>(sliceRanges: C) -> MLShapedArraySlice<Scalar> where C.Element == Range<Int> { get set }
    subscript<C: Collection>(indices: C) -> MLShapedArraySlice<Scalar> where C.Element == Int { get set }
    subscript<C: Collection>(scalarAt indices: C) -> Scalar where C.Element == Int { get set }
    func withUnsafeShapedBufferPointer<R>(_ body: (_ ptr: UnsafeBufferPointer<Scalar>, _ shape: [Int], _ strides: [Int]) throws -> R) rethrows -> R
    mutating func withUnsafeMutableShapedBufferPointer<R>(_ body: (_ ptr: inout UnsafeMutableBufferPointer<Scalar>, _ shape: [Int], _ strides: [Int]) throws -> R) rethrows -> R
}

@available(macOS 13.0, iOS 16.0, watchOS 9.0, tvOS 16.0, *)
public enum MLShapedArrayBufferLayout: Sendable {
    case firstMajorContiguous
    case lastMajorContiguous
    case strides(_: [Int])
}

// Memory, and what keeps it
final class Memory {
    let base: UnsafeMutableRawPointer
    let elements: Int              // that fit, from the base
    let owned: Bool                // whether it may be written to
    let pixelBuffer: CVPixelBuffer?
    private let release: () -> Void

    init(base: UnsafeMutableRawPointer, elements: Int, owned: Bool, pixelBuffer: CVPixelBuffer? = nil, release: @escaping () -> Void) {
        self.base = base
        self.elements = elements
        self.owned = owned
        self.pixelBuffer = pixelBuffer
        self.release = release
    }
    convenience init<S>(of type: S.Type, count: Int) {
        let base = UnsafeMutableRawPointer.allocate(byteCount: Swift.max(count, 1) * MemoryLayout<S>.stride, alignment: 64)
        base.initializeMemory(as: UInt8.self, repeating: 0, count: Swift.max(count, 1) * MemoryLayout<S>.stride)
        self.init(base: base, elements: count, owned: true) { base.deallocate() }
    }
    deinit { release() }
}

func product(_ shape: [Int]) -> Int { shape.reduce(1, *) }
func contiguousStrides(_ shape: [Int]) -> [Int] {
    var strides = [Int](repeating: 1, count: shape.count), n = 1
    for i in shape.indices.reversed() {
        strides[i] = n
        n *= shape[i]
    }
    return strides
}
// The elements from the first to the last one
func extent(_ shape: [Int], _ strides: [Int]) -> Int {
    shape.contains(0) ? 0 : zip(shape, strides).reduce(1) { $0 + ($1.0 - 1) * $1.1 }
}

// What both kinds of arrays are
@available(macOS 12.0, iOS 15.0, watchOS 8.0, tvOS 15.0, *)
struct Core<Scalar: MLShapedArrayScalar> {
    var memory: Memory
    var offset = 0
    var shape: [Int]
    var strides: [Int]

    init(shape: [Int]) {
        precondition(shape.allSatisfy { $0 >= 0 }, "A shape can't have negative sizes.")
        self.shape = shape
        strides = contiguousStrides(shape)
        memory = Memory(of: Scalar.self, count: product(shape))
    }
    init(memory: Memory, offset: Int, shape: [Int], strides: [Int]) {
        self.memory = memory
        self.offset = offset
        self.shape = shape
        self.strides = strides
    }
    init(bytes: UnsafeRawPointer, shape: [Int], strides: [Int], deallocator: Data.Deallocator) {
        precondition(shape.count == strides.count, "The shape and the strides differ in length.")
        precondition(strides.allSatisfy { $0 >= 0 }, "Strides can't be negative.")
        let n = extent(shape, strides), base = UnsafeMutableRawPointer(mutating: bytes), size = n * MemoryLayout<Scalar>.stride
        let memory = Memory(base: base, elements: n, owned: false) {
            switch deallocator {
            case .free: free(base)
            case .unmap: munmap(base, size)
            case .custom(let f): f(base, size)
            case .virtualMemory: vm_deallocate(mach_task_self_, vm_address_t(UInt(bitPattern: base)), vm_size_t(size))
            default: break
            }
        }
        self.init(memory: memory, offset: 0, shape: shape, strides: strides)
    }
    init(data: Data, shape: [Int], strides: [Int]) {
        precondition(shape.count == strides.count, "The shape and the strides differ in length.")
        let n = extent(shape, strides)
        precondition(data.count >= n * MemoryLayout<Scalar>.stride, "The data is too short for the shape.")
        let memory = Memory(of: Scalar.self, count: n)
        data.withUnsafeBytes { memory.base.copyMemory(from: $0.baseAddress ?? UnsafeRawPointer(memory.base), byteCount: n * MemoryLayout<Scalar>.stride) }
        self.init(memory: memory, offset: 0, shape: shape, strides: strides)
    }
    init(_ array: MLMultiArray) {
        self.init(shape: array.shape.map(\.intValue))
        let to = memory
        if array.dataType == Scalar.multiArrayDataType, let copy = try? MLMultiArray(dataPointer: to.base, shape: array.shape, dataType: array.dataType, strides: strides as [NSNumber]) {
            array.transfer(to: copy)
        } else {
            preconditionFailure("The multi array is of another data type than the shaped array.")
        }
    }
    init(converting array: MLMultiArray) {
        self.init(shape: array.shape.map(\.intValue))
        guard let copy = try? MLMultiArray(dataPointer: memory.base, shape: array.shape, dataType: Scalar.multiArrayDataType, strides: strides as [NSNumber]) else {
            preconditionFailure("The multi array can't be converted.")
        }
        array.transfer(to: copy)
    }
    init(pixelBuffer: CVPixelBuffer, shape: [Int]) {
        let array = MLMultiArray(pixelBuffer: pixelBuffer, shape: shape as [NSNumber])
        precondition(array.dataType == Scalar.multiArrayDataType, "The pixel buffer's format is of another type than the array's scalars.")
        let strides = array.strides.map(\.intValue)
        let base = array.dataPointer
        self.init(memory: Memory(base: base, elements: extent(shape, strides), owned: true, pixelBuffer: pixelBuffer) { withExtendedLifetime(array) {} },
                  offset: 0, shape: shape, strides: strides)
    }

    var base: UnsafeMutablePointer<Scalar> { memory.base.assumingMemoryBound(to: Scalar.self) + offset }
    var count: Int { product(shape) }
    var isContiguous: Bool { zip(shape, zip(strides, contiguousStrides(shape))).allSatisfy { $0 == 1 || $1.0 == $1.1 } }

    // Calls body with where each run of the last dimension begins, in order
    func rows(_ body: (UnsafeMutablePointer<Scalar>, _ n: Int, _ stride: Int) -> Void) {
        guard count > 0 else { return }
        if isContiguous { return body(base, count, 1) }
        let n = shape.last!, stride = strides.last!
        var index = [Int](repeating: 0, count: shape.count - 1), at = 0
        while true {
            body(base + at, n, stride)
            var axis = index.count - 1
            while axis >= 0 {
                index[axis] += 1
                at += strides[axis]
                if index[axis] < shape[axis] { break }
                at -= shape[axis] * strides[axis]
                index[axis] = 0
                axis -= 1
            }
            if axis < 0 { return }
        }
    }
    func copy(to: UnsafeMutablePointer<Scalar>) {
        var to = to
        rows { p, n, stride in
            if stride == 1 { to.update(from: p, count: n) } else { for i in 0..<n { to[i] = p[i * stride] } }
            to += n
        }
    }
    func compact() -> Core {
        let new = Core(shape: shape)
        copy(to: new.base)
        return new
    }
    mutating func makeUnique() {
        if memory.owned, isKnownUniquelyReferenced(&memory) { return }
        self = compact()
    }
    mutating func write(_ value: Core) {
        precondition(value.shape == shape, "The slice's shape, \(value.shape), isn't the one of what it is assigned to, \(shape).")
        let from = value.isContiguous ? value : value.compact()
        makeUnique()
        withExtendedLifetime(from.memory) {
            var p = from.base
            rows { to, n, stride in
                for i in 0..<n { to[i * stride] = p[i] }
                p += n
            }
        }
    }
    func slice(_ ranges: some Collection<Range<Int>>) -> Core {
        precondition(ranges.count <= shape.count, "There are more ranges than dimensions.")
        var new = self
        for (axis, range) in ranges.enumerated() {
            precondition(range.lowerBound >= 0 && range.upperBound <= shape[axis], "The range \(range) is out of the dimension \(axis)'s \(shape[axis]).")
            new.offset += range.lowerBound * strides[axis]
            new.shape[axis] = range.count
        }
        return new
    }
    func element(_ indices: some Collection<Int>) -> Core {
        precondition(indices.count <= shape.count, "There are more indices than dimensions.")
        var new = self
        for (axis, i) in indices.enumerated() {
            precondition(i >= 0 && i < shape[axis], "The index \(i) is out of the dimension \(axis)'s \(shape[axis]).")
            new.offset += i * strides[axis]
        }
        new.shape.removeFirst(indices.count)
        new.strides.removeFirst(indices.count)
        return new
    }
    func scalar(_ indices: some Collection<Int>) -> Scalar {
        precondition(indices.count == shape.count, "A scalar needs an index for each dimension.")
        return withExtendedLifetime(memory) { element(indices).base.pointee }
    }
    // Writes into a part of this array, which shares its memory
    mutating func change(_ part: (Core) -> Core, _ value: Core) {
        makeUnique()
        let target = part(self)
        precondition(value.shape == target.shape, "The slice's shape, \(value.shape), isn't the one of what it is assigned to, \(target.shape).")
        let from = value.isContiguous && value.memory !== memory ? value : value.compact()
        withExtendedLifetime((from.memory, memory)) {
            var p = from.base
            target.rows { to, n, stride in
                for i in 0..<n { to[i * stride] = p[i] }
                p += n
            }
        }
    }
    func read<R>(_ body: (UnsafeBufferPointer<Scalar>, [Int], [Int]) throws -> R) rethrows -> R {
        try withExtendedLifetime(memory) { try body(UnsafeBufferPointer(start: base, count: extent(shape, strides)), shape, strides) }
    }
    mutating func modify<R>(_ body: (inout UnsafeMutableBufferPointer<Scalar>, [Int], [Int]) throws -> R) rethrows -> R {
        makeUnique()
        var p = UnsafeMutableBufferPointer(start: base, count: extent(shape, strides))
        return try withExtendedLifetime(memory) { try body(&p, shape, strides) }
    }
    func reshaped(_ to: [Int]) -> Core {
        precondition(product(to) == count, "The shape \(to) has another number of scalars than \(shape).")
        var new = isContiguous ? self : compact()
        new.shape = to
        new.strides = contiguousStrides(to)
        return new
    }
    func transposed(_ axes: [Int]) -> Core {
        precondition(axes.sorted() == Array(shape.indices), "The permutation \(axes) isn't one of the array's dimensions.")
        return Core(memory: memory, offset: offset, shape: axes.map { shape[$0] }, strides: axes.map { strides[$0] })
    }
    func squeezed() -> Core {
        let keep = shape.indices.filter { shape[$0] != 1 }
        return Core(memory: memory, offset: offset, shape: keep.map { shape[$0] }, strides: keep.map { strides[$0] })
    }
    func expanded(_ axis: Int) -> Core {
        var new = self
        let at = axis < 0 ? axis + shape.count + 1 : axis
        new.shape.insert(1, at: at)
        new.strides.insert(at < strides.count ? strides[at] * shape[at] : 1, at: at)
        return new
    }
    func layout(_ strides: [Int]) -> Core {
        precondition(strides.count == shape.count, "The strides have the wrong length.")
        if strides == self.strides { return self }
        let new = Core(memory: Memory(of: Scalar.self, count: extent(shape, strides)), offset: 0, shape: shape, strides: strides)
        let from = isContiguous ? self : compact()
        withExtendedLifetime(from.memory) {
            var p = from.base
            new.rows { to, n, stride in
                for i in 0..<n { to[i * stride] = p[i] }
                p += n
            }
        }
        return new
    }
    @available(macOS 13.0, iOS 16.0, watchOS 9.0, tvOS 16.0, *)
    func layout(_ l: MLShapedArrayBufferLayout) -> Core {
        switch l {
        case .firstMajorContiguous: return layout(contiguousStrides(shape))
        case .lastMajorContiguous: return layout(Array(contiguousStrides(shape.reversed()).reversed()))
        case .strides(let s): return layout(s)
        }
    }
    static func concatenating(_ parts: [Core], axis: Int) -> Core {
        guard let first = parts.first else { return Core(shape: []) }
        let axis = axis < 0 ? axis + first.shape.count : axis
        precondition(first.shape.indices.contains(axis), "The axis is out of the arrays' dimensions.")
        var shape = first.shape
        shape[axis] = parts.reduce(0) { $0 + $1.shape[axis] }
        var out = Core(shape: shape), at = 0
        for p in parts {
            var expected = first.shape
            expected[axis] = p.shape[axis]
            precondition(p.shape == expected, "The arrays' shapes don't fit together.")
            let range = at..<(at + p.shape[axis])
            out.change({ $0.slice(shape.indices.prefix(axis + 1).map { $0 == axis ? range : 0..<shape[$0] }) }, p)
            at = range.upperBound
        }
        return out
    }
}

@available(macOS 12.0, iOS 15.0, watchOS 8.0, tvOS 15.0, *)
public struct MLShapedArray<Scalar: MLShapedArrayScalar>: MLShapedArrayProtocol, @unchecked Sendable {
    public typealias ArrayLiteralElement = Scalar
    public typealias SubSequence = MLShapedArraySlice<Scalar>
    public typealias Element = MLShapedArraySlice<Scalar>
    public typealias Index = Int
    public typealias Indices = Range<Int>
    public typealias Iterator = IndexingIterator<MLShapedArray<Scalar>>
    var core: Core<Scalar>
    init(core: Core<Scalar>) { self.core = core }

    public init(bytesNoCopy bytes: UnsafeRawPointer, shape: [Int], strides: [Int], deallocator: Data.Deallocator) {
        core = Core(bytes: bytes, shape: shape, strides: strides, deallocator: deallocator)
    }
    public init(data: Data, shape: [Int], strides: [Int]) { core = Core(data: data, shape: shape, strides: strides) }
    public init(data: Data, shape: [Int]) { core = Core(data: data, shape: shape, strides: contiguousStrides(shape)) }
    public init(unsafeUninitializedShape shape: [Int], initializingWith initializer: (_ ptr: inout UnsafeMutableBufferPointer<Scalar>, _ strides: [Int]) throws -> Void) rethrows {
        core = Core(shape: shape)
        try core.modify { p, _, strides in try initializer(&p, strides) }
    }
    public init(scalar: Scalar) { self.init(repeating: scalar, shape: []) }
    public init<S: Sequence>(scalars: S, shape: [Int]) where S.Element == Scalar {
        self.init(unsafeUninitializedShape: shape) { p, _ in fillAll(p, with: scalars) }
    }
    public init<S: Sequence>(concatenating shapedArrays: S, alongAxis: Int) where S.Element: MLShapedArrayProtocol, S.Element.Scalar == Scalar {
        core = .concatenating(shapedArrays.map(coreOf), axis: alongAxis)
    }
    public init(mutating pixelBuffer: CVPixelBuffer, shape: [Int]) { core = Core(pixelBuffer: pixelBuffer, shape: shape) }
    public init(_ multiArray: MLMultiArray) { core = Core(multiArray) }

    public var shape: [Int] { core.shape }
    public var strides: [Int] { core.strides }
    public var indices: Range<Int> { startIndex..<endIndex }
    public var startIndex: Int { 0 }
    public var endIndex: Int { core.shape.first ?? 0 }
    public subscript(index: Int) -> MLShapedArraySlice<Scalar> {
        get { MLShapedArraySlice(core: core.element(CollectionOfOne(index))) }
        set { core.change({ $0.element(CollectionOfOne(index)) }, newValue.core) }
    }
    public subscript<C: Collection>(indices: C) -> MLShapedArraySlice<Scalar> where C.Element == Int {
        get { MLShapedArraySlice(core: core.element(indices)) }
        set { core.change({ $0.element(indices) }, newValue.core) }
    }
    public subscript<C: Collection>(scalarAt indices: C) -> Scalar where C.Element == Int {
        get { core.scalar(indices) }
        set {
            precondition(indices.count == shape.count, "A scalar needs an index for each dimension.")
            core.makeUnique()
            core.element(indices).base.pointee = newValue
        }
    }
    public subscript<C: Collection>(sliceRanges: C) -> MLShapedArraySlice<Scalar> where C.Element == Range<Int> {
        get { MLShapedArraySlice(core: core.slice(sliceRanges), origins: beginnings(sliceRanges, [Int](repeating: 0, count: shape.count)), whole: shape) }
        set { core.change({ $0.slice(sliceRanges) }, newValue.core) }
    }
    public func withUnsafeShapedBufferPointer<R>(_ body: (_ ptr: UnsafeBufferPointer<Scalar>, _ shape: [Int], _ strides: [Int]) throws -> R) rethrows -> R { try core.read(body) }
    public mutating func withUnsafeMutableShapedBufferPointer<R>(_ body: (inout UnsafeMutableBufferPointer<Scalar>, _ shape: [Int], _ strides: [Int]) throws -> R) rethrows -> R {
        try core.modify(body)
    }
    @available(macOS 13.0, iOS 16.0, watchOS 9.0, tvOS 16.0, *)
    public func withPixelBufferIfAvailable<R>(_ body: (_ pixelBuffer: CVPixelBuffer) throws -> R) rethrows -> R? { try core.memory.pixelBuffer.map(body) }
    @available(macOS 13.0, iOS 16.0, watchOS 9.0, tvOS 16.0, *)
    public mutating func withMutablePixelBufferIfAvailable<R>(_ body: (_ pixelBuffer: CVPixelBuffer) throws -> R) rethrows -> R? {
        // (One that others see too isn't this array's to change)
        guard isKnownUniquelyReferenced(&core.memory) else { return nil }
        return try core.memory.pixelBuffer.map(body)
    }
    public func reshaped(to newShape: [Int]) -> MLShapedArray { MLShapedArray(core: core.reshaped(newShape)) }
    public func squeezingShape() -> MLShapedArray { MLShapedArray(core: core.squeezed()) }
    public func expandingShape(at axis: Int) -> MLShapedArray { MLShapedArray(core: core.expanded(axis)) }
    public func transposed() -> MLShapedArray { MLShapedArray(core: core.transposed(core.shape.indices.reversed())) }
    public func transposed(permutation axes: [Int]) -> MLShapedArray { MLShapedArray(core: core.transposed(axes)) }
    @available(macOS 13.0, iOS 16.0, watchOS 9.0, tvOS 16.0, *)
    public func changingLayout(to bufferLayout: MLShapedArrayBufferLayout) -> MLShapedArray { MLShapedArray(core: core.layout(bufferLayout)) }
    @available(macOS 13.0, iOS 16.0, watchOS 9.0, tvOS 16.0, *)
    public mutating func withUnsafeMutableShapedBufferPointer<R>(using bufferLayout: MLShapedArrayBufferLayout,
                                                                 _ body: (_ ptr: inout UnsafeMutableBufferPointer<Scalar>, _ shape: [Int], _ strides: [Int]) throws -> R) rethrows -> R {
        core = core.layout(bufferLayout)
        return try core.modify(body)
    }
}

@available(macOS 12.0, iOS 15.0, watchOS 8.0, tvOS 15.0, *)
public struct MLShapedArraySlice<Scalar: MLShapedArrayScalar>: MLShapedArrayProtocol, @unchecked Sendable {
    public typealias ArrayLiteralElement = Scalar
    public typealias SubSequence = MLShapedArraySlice<Scalar>
    public typealias Element = MLShapedArraySlice<Scalar>
    public typealias Index = Int
    public typealias Indices = Range<Int>
    public typealias Iterator = IndexingIterator<MLShapedArraySlice<Scalar>>
    var core: Core<Scalar> { didSet { shape = core.shape } }
    public private(set) var shape: [Int]
    // As an ArraySlice, a slice has the indices of the array it is of: where each of its
    // dimensions begins, and how long the array's is, all of which can be read through the
    // slice. (Only scalars are counted from the slice's own beginning.) Once written to, it
    // is an array of its own, whose indices begin at 0.
    private(set) var origins: [Int]
    private var whole: [Int]
    init(core: Core<Scalar>, origins: [Int]? = nil, whole: [Int]? = nil) {
        self.core = core
        shape = core.shape
        self.origins = origins ?? [Int](repeating: 0, count: core.shape.count)
        self.whole = whole ?? core.shape
    }
    private mutating func rebase() {
        origins = [Int](repeating: 0, count: shape.count)
        whole = shape
    }
    // The array's elements or rows, by its indices
    private func part(_ ranges: [Range<Int>]) -> Core<Scalar> {
        precondition(ranges.count <= shape.count, "There are more indices than dimensions.")
        var new = core
        for (axis, range) in ranges.enumerated() {
            precondition(range.lowerBound >= 0 && range.upperBound <= whole[axis], "The indices \(range) are out of the dimension \(axis)'s \(whole[axis]).")
            new.offset += (range.lowerBound - origins[axis]) * core.strides[axis]
            new.shape[axis] = range.count
        }
        return new
    }

    public init(bytesNoCopy bytes: UnsafeRawPointer, shape: [Int], strides: [Int], deallocator: Data.Deallocator) {
        self.init(core: Core(bytes: bytes, shape: shape, strides: strides, deallocator: deallocator))
    }
    public init(data: Data, shape: [Int], strides: [Int]) { self.init(core: Core(data: data, shape: shape, strides: strides)) }
    public init(data: Data, shape: [Int]) { self.init(core: Core(data: data, shape: shape, strides: contiguousStrides(shape))) }
    public init(unsafeUninitializedShape shape: [Int], initializingWith initializer: (_ ptr: inout UnsafeMutableBufferPointer<Scalar>, _ strides: [Int]) throws -> Void) rethrows {
        self.init(core: Core(shape: shape))
        try core.modify { p, _, strides in try initializer(&p, strides) }
    }
    public init(scalar: Scalar) { self.init(repeating: scalar, shape: []) }
    public init<S: Sequence>(scalars: S, shape: [Int]) where S.Element == Scalar {
        self.init(unsafeUninitializedShape: shape) { p, _ in fillAll(p, with: scalars) }
    }
    public init<S: Sequence>(concatenating shapedArrays: S, alongAxis: Int) where S.Element: MLShapedArrayProtocol, S.Element.Scalar == Scalar {
        self.init(core: .concatenating(shapedArrays.map(coreOf), axis: alongAxis))
    }
    public init(mutating pixelBuffer: CVPixelBuffer, shape: [Int]) { self.init(core: Core(pixelBuffer: pixelBuffer, shape: shape)) }
    public init(_ multiArray: MLMultiArray) { self.init(core: Core(multiArray)) }

    public var strides: [Int] { core.strides }
    public var startIndex: Int { origins.first ?? 0 }
    public var endIndex: Int { startIndex + (core.shape.first ?? 0) }
    public subscript<C: Collection>(indices: C) -> MLShapedArraySlice<Scalar> where C.Element == Int {
        get {
            let n = indices.count
            var c = part(indices.map { $0..<$0 + 1 })
            c.shape.removeFirst(n)
            c.strides.removeFirst(n)
            return MLShapedArraySlice(core: c, origins: Array(origins.dropFirst(n)), whole: Array(whole.dropFirst(n)))
        }
        set {
            rebase()
            core.change({ $0.element(indices) }, newValue.core)
        }
    }
    public subscript<C: Collection>(scalarAt indices: C) -> Scalar where C.Element == Int {
        get { core.scalar(indices) }
        set {
            precondition(indices.count == shape.count, "A scalar needs an index for each dimension.")
            rebase()
            core.makeUnique()
            core.element(indices).base.pointee = newValue
        }
    }
    public subscript<C: Collection>(sliceRanges: C) -> MLShapedArraySlice<Scalar> where C.Element == Range<Int> {
        get { MLShapedArraySlice(core: part(Array(sliceRanges)), origins: beginnings(sliceRanges, origins), whole: whole) }
        set {
            rebase()
            core.change({ $0.slice(sliceRanges) }, newValue.core)
        }
    }
    public func withUnsafeShapedBufferPointer<R>(_ body: (_ ptr: UnsafeBufferPointer<Scalar>, _ shape: [Int], _ strides: [Int]) throws -> R) rethrows -> R { try core.read(body) }
    public mutating func withUnsafeMutableShapedBufferPointer<R>(_ body: (_ ptr: inout UnsafeMutableBufferPointer<Scalar>, _ shape: [Int], _ strides: [Int]) throws -> R) rethrows -> R {
        rebase()
        return try core.modify(body)
    }
    public func reshaped(to newShape: [Int]) -> MLShapedArraySlice { MLShapedArraySlice(core: core.reshaped(newShape)) }
    public func squeezingShape() -> MLShapedArraySlice { MLShapedArraySlice(core: core.squeezed()) }
    public func expandingShape(at axis: Int) -> MLShapedArraySlice { MLShapedArraySlice(core: core.expanded(axis)) }
    public func transposed() -> MLShapedArraySlice { MLShapedArraySlice(core: core.transposed(core.shape.indices.reversed())) }
    public func transposed(permutation axes: [Int]) -> MLShapedArraySlice { MLShapedArraySlice(core: core.transposed(axes)) }
    @available(macOS 13.0, iOS 16.0, watchOS 9.0, tvOS 16.0, *)
    public func changingLayout(to bufferLayout: MLShapedArrayBufferLayout) -> MLShapedArraySlice { MLShapedArraySlice(core: core.layout(bufferLayout)) }
    @available(macOS 13.0, iOS 16.0, watchOS 9.0, tvOS 16.0, *)
    public mutating func withUnsafeMutableShapedBufferPointer<R>(using bufferLayout: MLShapedArrayBufferLayout,
                                                                 _ body: (_ ptr: inout UnsafeMutableBufferPointer<Scalar>, _ shape: [Int], _ strides: [Int]) throws -> R) rethrows -> R {
        rebase()
        core = core.layout(bufferLayout)
        return try core.modify(body)
    }
}

private func beginnings(_ ranges: some Collection<Range<Int>>, _ origins: [Int]) -> [Int] {
    ranges.map(\.lowerBound) + origins.dropFirst(ranges.count)
}
private func fillAll<S: Sequence>(_ p: UnsafeMutableBufferPointer<S.Element>, with scalars: S) {
    var n = 0
    for s in scalars {
        precondition(n < p.count, "There are more scalars than the shape has.")
        p[n] = s
        n += 1
    }
    precondition(n == p.count, "There are \(n) scalars for a shape of \(p.count).")
}
@available(macOS 12.0, iOS 15.0, watchOS 8.0, tvOS 15.0, *)
func coreOf<A: MLShapedArrayProtocol>(_ a: A) -> Core<A.Scalar> {
    if let a = a as? MLShapedArray<A.Scalar> { return a.core }
    if let a = a as? MLShapedArraySlice<A.Scalar> { return a.core }
    return Core(memory: Memory(of: A.Scalar.self, count: 0), offset: 0, shape: [0], strides: [1]).replaced(by: a)
}
@available(macOS 12.0, iOS 15.0, watchOS 8.0, tvOS 15.0, *)
extension Core {
    // An app's own kind of shaped array
    fileprivate func replaced<A: MLShapedArrayProtocol>(by a: A) -> Core where A.Scalar == Scalar {
        a.withUnsafeShapedBufferPointer { p, shape, strides in
            let view = Core(memory: Memory(base: UnsafeMutableRawPointer(mutating: p.baseAddress!), elements: p.count, owned: false) {}, offset: 0, shape: shape, strides: strides)
            return view.compact()
        }
    }
}

@available(macOS 12.0, iOS 15.0, watchOS 8.0, tvOS 15.0, *)
extension MLShapedArrayProtocol {
    public subscript<C: Collection>(partialSliceRanges: C) -> MLShapedArraySlice<Scalar> where C.Element == any MLShapedArrayRangeExpression {
        get { self[relative(partialSliceRanges)] }
        set { self[relative(partialSliceRanges)] = newValue }
    }
    public subscript(sliceRange: Range<Int>) -> MLShapedArraySlice<Scalar> {
        get { self[[sliceRange]] }
        set { self[[sliceRange]] = newValue }
    }
    public subscript(sliceRanges: any MLShapedArrayRangeExpression...) -> MLShapedArraySlice<Scalar> {
        get { self[relative(sliceRanges)] }
        set { self[relative(sliceRanges)] = newValue }
    }
    public subscript(sliceRange: any MLShapedArrayRangeExpression) -> MLShapedArraySlice<Scalar> {
        get { self[relative([sliceRange])] }
        set { self[relative([sliceRange])] = newValue }
    }
    private func relative(_ ranges: some Collection<any MLShapedArrayRangeExpression>) -> [Range<Int>] {
        precondition(ranges.count <= shape.count, "There are more ranges than dimensions.")
        let origins = (self as? MLShapedArraySlice<Scalar>)?.origins ?? [Int](repeating: 0, count: shape.count)
        return zip(ranges, zip(shape, origins)).map { $0.relative(toShapedArrayAxis: $1.1..<$1.1 + $1.0) }
    }
    public subscript(indices: Int...) -> MLShapedArraySlice<Scalar> {
        get { self[indices] }
        set { self[indices] = newValue }
    }
    public subscript(scalarAt indices: Int...) -> Scalar {
        get { self[scalarAt: indices] }
        set { self[scalarAt: indices] = newValue }
    }
    public subscript(_: (UnboundedRange_) -> Void) -> MLShapedArraySlice<Scalar> {
        get { self[[Range<Int>]()] }
        set { self[[Range<Int>]()] = newValue }
    }
    public subscript(index: Int) -> MLShapedArraySlice<Scalar> {
        get { self[[index]] }
        set { self[[index]] = newValue }
    }
    public func index(after i: Int) -> Int { i + 1 }
    public func index(_ index: Int, offsetBy distance: Int) -> Int { index + distance }

    public var isScalar: Bool { shape.isEmpty }
    public var count: Int { shape.first ?? 0 }
    public var scalarCount: Int { product(shape) }
    public var scalars: [Scalar] {
        get {
            withUnsafeShapedBufferPointer { p, shape, strides in
                let n = product(shape)
                guard n > 0, let base = p.baseAddress else { return [] }
                let core = Core<Scalar>(memory: Memory(base: UnsafeMutableRawPointer(mutating: base), elements: p.count, owned: false) {}, offset: 0, shape: shape, strides: strides)
                return [Scalar](unsafeUninitializedCapacity: n) { out, count in
                    core.copy(to: out.baseAddress!)
                    count = n
                }
            }
        }
        set { fill(with: newValue) }
    }
    public var scalar: Scalar? {
        get { isScalar ? self[scalarAt: [Int]()] : nil }
        set {
            precondition(isScalar && newValue != nil, "The array isn't a scalar.")
            self[scalarAt: [Int]()] = newValue!
        }
    }
    public mutating func fill(with value: Scalar) {
        withUnsafeMutableShapedBufferPointer { p, shape, strides in
            guard let base = p.baseAddress else { return }
            Core<Scalar>(memory: Memory(base: UnsafeMutableRawPointer(base), elements: p.count, owned: false) {}, offset: 0, shape: shape, strides: strides).rows { q, n, stride in
                for i in 0..<n { q[i * stride] = value }
            }
        }
    }
    public mutating func fill<C: Collection>(with collection: C) where C.Element == Scalar {
        precondition(collection.count == scalarCount, "There are \(collection.count) scalars for an array of \(scalarCount).")
        withUnsafeMutableShapedBufferPointer { p, shape, strides in
            guard let base = p.baseAddress else { return }
            var next = collection.makeIterator()
            Core<Scalar>(memory: Memory(base: UnsafeMutableRawPointer(base), elements: p.count, owned: false) {}, offset: 0, shape: shape, strides: strides).rows { q, n, stride in
                for i in 0..<n { if let v = next.next() { q[i * stride] = v } }
            }
        }
    }

    public init(arrayLiteral elements: Scalar...) { self.init(scalars: elements, shape: [elements.count]) }
    public init(repeating value: Scalar, shape: [Int]) {
        self.init(unsafeUninitializedShape: shape) { p, _ in p.update(repeating: value) }
    }
    public init<S: Sequence>(scalars: S, shape: [Int]) where S.Element == Scalar {
        self.init(unsafeUninitializedShape: shape) { p, _ in fillAll(p, with: scalars) }
    }
    public init(bytesNoCopy bytes: UnsafeRawPointer, shape: [Int], deallocator: Data.Deallocator) {
        self.init(bytesNoCopy: bytes, shape: shape, strides: contiguousStrides(shape), deallocator: deallocator)
    }
    @available(macOS 13.0, iOS 16.0, watchOS 9.0, tvOS 16.0, *)
    public init<T: MLShapedArrayProtocol>(converting source: T) { self.init(converting: MLMultiArray(source)) }
    public init(_ multiArray: MLMultiArray) { self.init(core: Core(multiArray)) }
    public init(converting multiArray: MLMultiArray) { self.init(core: Core(converting: multiArray)) }
    private init(core: Core<Scalar>) {
        self.init(unsafeUninitializedShape: core.shape) { p, _ in if let base = p.baseAddress { core.copy(to: base) } }
    }
}
@available(macOS 12.0, iOS 15.0, watchOS 8.0, tvOS 15.0, *)
extension MLShapedArrayProtocol where Scalar: BinaryFloatingPoint, Scalar.RawSignificand: FixedWidthInteger {
    @available(macOS 13.0, iOS 16.0, watchOS 9.0, tvOS 16.0, *)
    public init(identityMatrixOfSize size: Int) {
        self.init(unsafeUninitializedShape: [size, size]) { p, _ in for i in p.indices { p[i] = i % (size + 1) == 0 ? 1 : 0 } }
    }
    public init(randomScalarsIn range: Range<Scalar>, shape: [Int]) {
        self.init(unsafeUninitializedShape: shape) { p, _ in for i in p.indices { p[i] = .random(in: range) } }
    }
}
@available(macOS 12.0, iOS 15.0, watchOS 8.0, tvOS 15.0, *)
extension MLShapedArrayProtocol where Scalar: FixedWidthInteger {
    @available(macOS 13.0, iOS 16.0, watchOS 9.0, tvOS 16.0, *)
    public init(identityMatrixOfSize size: Int) {
        self.init(unsafeUninitializedShape: [size, size]) { p, _ in for i in p.indices { p[i] = i % (size + 1) == 0 ? 1 : 0 } }
    }
    public init(randomScalarsIn range: Range<Scalar>, shape: [Int]) {
        self.init(unsafeUninitializedShape: shape) { p, _ in for i in p.indices { p[i] = .random(in: range) } }
    }
}

@available(macOS 12.0, iOS 15.0, watchOS 8.0, tvOS 15.0, *)
extension MLShapedArray: Equatable where Scalar: Equatable {
    public static func == (lhs: MLShapedArray, rhs: MLShapedArray) -> Bool { lhs.shape == rhs.shape && lhs.scalars == rhs.scalars }
}
@available(macOS 12.0, iOS 15.0, watchOS 8.0, tvOS 15.0, *)
extension MLShapedArraySlice: Equatable where Scalar: Equatable {
    public static func == (lhs: MLShapedArraySlice, rhs: MLShapedArraySlice) -> Bool { lhs.shape == rhs.shape && lhs.scalars == rhs.scalars }
}
@available(macOS 12.0, iOS 15.0, watchOS 8.0, tvOS 15.0, *)
extension MLShapedArray: CustomStringConvertible {
    public var description: String { scalars.map { "\($0) " }.joined() }
}

// Apple's form: the scalars' memory, with the strides to read it by
private enum Keys: String, CodingKey { case scalarType, scalars, shape, strides }
@available(macOS 13.0, iOS 16.0, watchOS 9.0, tvOS 16.0, *)
private func encodeArray<Scalar>(_ core: Core<Scalar>, to encoder: any Encoder) throws {
    // (memory with gaps would have scalars that aren't the array's)
    let core = extent(core.shape, core.strides) == core.count ? core : core.compact()
    var c = encoder.container(keyedBy: Keys.self)
    try c.encode(Scalar.multiArrayDataType.rawValue, forKey: .scalarType)
    try c.encode(core.shape, forKey: .shape)
    try c.encode(core.strides, forKey: .strides)
    try c.encode(core.read { p, _, _ in Data(buffer: p) }, forKey: .scalars)
}
@available(macOS 13.0, iOS 16.0, watchOS 9.0, tvOS 16.0, *)
private func decodeArray<Scalar>(from decoder: any Decoder) throws -> Core<Scalar> {
    let c = try decoder.container(keyedBy: Keys.self)
    let shape = try c.decode([Int].self, forKey: .shape), strides = try c.decode([Int].self, forKey: .strides)
    let type = try c.decode(Int.self, forKey: .scalarType)
    guard type == Scalar.multiArrayDataType.rawValue else {
        throw DecodingError.typeMismatch(MLShapedArray<Scalar>.self, .init(codingPath: c.codingPath + [Keys.scalarType],
            debugDescription: "The decoded scalar type \(type) doesn't match the expected scalar type \(Scalar.multiArrayDataType.rawValue)"))
    }
    let data = try c.decode(Data.self, forKey: .scalars)
    // What the shape and strides span, which nothing here may take for granted
    var bytes: Int? = shape.count == strides.count && shape.allSatisfy { $0 >= 0 } && strides.allSatisfy { $0 >= 0 } ? 1 : nil
    var count = 1
    for (n, stride) in zip(shape, strides) where bytes != nil {
        let (step, a) = Swift.max(n - 1, 0).multipliedReportingOverflow(by: stride), (sum, b) = bytes!.addingReportingOverflow(step)
        let (all, d) = count.multipliedReportingOverflow(by: Swift.max(n, 1))
        bytes = a || b || d ? nil : sum
        count = all
    }
    if shape.contains(0) { bytes = bytes.map { _ in 0 } }
    // (strides of 0 could claim far more scalars than there are)
    if let n = bytes, count > Swift.max(n, 1) { bytes = nil }
    bytes = bytes.flatMap {
        let (size, o) = $0.multipliedReportingOverflow(by: MemoryLayout<Scalar>.stride)
        return o ? nil : size
    }
    guard let bytes, data.count == bytes else {
        throw DecodingError.dataCorruptedError(forKey: .scalars, in: c, debugDescription: "There are \(data.count) bytes of scalars for the shape \(shape) and strides \(strides).")
    }
    return Core(data: data, shape: shape, strides: strides)
}
@available(macOS 13.0, iOS 16.0, watchOS 9.0, tvOS 16.0, *)
extension MLShapedArray: Encodable where Scalar: Encodable {
    public func encode(to encoder: any Encoder) throws { try encodeArray(core, to: encoder) }
}
@available(macOS 13.0, iOS 16.0, watchOS 9.0, tvOS 16.0, *)
extension MLShapedArray: Decodable where Scalar: Decodable {
    public init(from decoder: any Decoder) throws {
        self.init(core: try decodeArray(from: decoder))
    }
}
@available(macOS 13.0, iOS 16.0, watchOS 9.0, tvOS 16.0, *)
extension MLShapedArraySlice: Encodable where Scalar: Encodable {
    public func encode(to encoder: any Encoder) throws { try encodeArray(core, to: encoder) }
}
@available(macOS 13.0, iOS 16.0, watchOS 9.0, tvOS 16.0, *)
extension MLShapedArraySlice: Decodable where Scalar: Decodable {
    public init(from decoder: any Decoder) throws {
        self.init(core: try decodeArray(from: decoder))
    }
}
