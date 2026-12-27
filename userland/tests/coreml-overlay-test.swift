// SPDX-License-Identifier: MIT OR Apache-2.0
// CoreML's Swift half: shaped arrays, their Codable form, sendable values, devices, and
// asynchronous loading, compiling and predicting. The same program runs against Apple's
// framework and Finch's.
//   finch-coreml-overlay-test <folder of tests/coreml's models>
import CoreML
import Foundation

func show<A: MLShapedArrayProtocol>(_ name: String, _ a: A) {
    print(name, a.shape, a.strides, a.scalarCount, a.isScalar, a.scalars.map { "\($0)" }.joined(separator: " "))
}

func arrays() throws {
    var a = MLShapedArray<Float>(scalars: (0..<24).map(Float.init), shape: [2, 3, 4])
    show("made", a)
    print("description", a.description.split(whereSeparator: \.isWhitespace).joined(separator: " "))
    print("bounds", a.startIndex, a.endIndex, a.count, a.indices)
    show("row", a[1])
    show("rows", a[1, 2])
    print("scalar", a[scalarAt: 1, 2, 3], a[scalarAt: [0, 1, 2]], a[1, 2, 3].scalar ?? -1)
    show("ranges", a[0..<1, 1..<3, 2..<4])
    show("range expressions", a[0..., ...1, 1..<3])
    show("one range", a[1..<2])
    show("all", a[...])
    let part = a[1][1..<3]      // which has the indices of what it is of
    show("slice of a slice", part[1])
    show("beyond it", part[0])
    show("its ranges", part[2...])
    print("its indices", part.indices, part[scalarAt: 0, 0], part.first!.scalars, part.last!.scalars, a[0..<2, 1..<3][1, 0].scalars)
    var own = part
    own[scalarAt: 1, 1] = 77
    show("written to", own)
    print("its indices", own.indices)
    var b = a
    b[scalarAt: 0, 0, 0] = 100
    b[1] = MLShapedArraySlice(repeating: 7, shape: [3, 4])
    show("changed", b)
    show("not changed", a)
    b[0, 1].fill(with: 9)
    b[0..<1, 0..<1, 1..<3].fill(with: [5, 6])
    show("filled", b)
    a.fill(with: 1.5)
    show("filled whole", a)
    let c = MLShapedArray<Float>(scalars: (0..<6).map(Float.init), shape: [2, 3])
    show("transposed", c.transposed())
    show("transposed again", c.transposed().transposed(permutation: [1, 0]))
    show("reshaped", c.reshaped(to: [3, 2]))
    show("reshaped, transposed", c.transposed().reshaped(to: [6]))
    show("expanded", c.expandingShape(at: 1))
    show("squeezed", c.expandingShape(at: 0).squeezingShape())
    show("joined", MLShapedArray<Float>(concatenating: [c, c], alongAxis: 0))
    show("joined by columns", MLShapedArray<Float>(concatenating: [c, c], alongAxis: 1))
    show("scalar", MLShapedArray<Double>(scalar: 4))
    show("identity", MLShapedArray<Int32>(identityMatrixOfSize: 3))
    show("literal", [1, 2, 3] as MLShapedArray<Int32>)
    show("repeated", MLShapedArray<Float16>(repeating: 2.5, shape: [2, 2]))
    show("empty", MLShapedArray<Float>(scalars: [], shape: [0, 3]))
    show("converted", MLShapedArray<Int32>(converting: MLShapedArray<Float>(scalars: [1.9, -1.9, 3], shape: [3])))
    show("from data", MLShapedArray<Int32>(data: Data([1, 0, 0, 0, 2, 0, 0, 0]), shape: [2]))
    show("strides", MLShapedArray<Float>(unsafeUninitializedShape: [2, 3]) { p, s in for i in 0..<p.count { p[i] = Float(i * s[0]) } })
    let wide = MLShapedArray<Float>(data: c.withUnsafeShapedBufferPointer { p, _, _ in Data(buffer: p) }, shape: [2, 2], strides: [3, 1])
    show("wide", wide)
    show("wide, laid out", wide.changingLayout(to: .firstMajorContiguous))
    show("last major", c.changingLayout(to: .lastMajorContiguous))
    print("equal", c == c.transposed().transposed(), c == a.reshaped(to: [24])[0..<6].reshaped(to: [2, 3]).asArray, wide == wide.changingLayout(to: .lastMajorContiguous))
    print("sum", c.reduce(0) { $0 + $1.scalars.reduce(0, +) })
    let m = MLMultiArray(c)
    print("multi array", m.shape, m.strides, m.dataType.rawValue, m[5])
    show("and back", MLShapedArray<Float>(m))
    show("converted", MLShapedArray<Double>(converting: m))
    print("collections", try MLMultiArray([1, 2, 3]).dataType.rawValue, try MLMultiArray([1.5, 2]).dataType.rawValue, try MLMultiArray([Float(1)]).dataType.rawValue)
    m.withUnsafeMutableBufferPointer(ofType: Float.self) { p, s in p[0] = 42; print("pointer", p.count, s) }
    print("bytes", m.withUnsafeBytes { $0.count }, m[0])
    print("buffer", (try? UnsafeBufferPointer<Float>(m))?.count ?? -1, (try? UnsafeBufferPointer<Double>(m))?.count ?? -1)
    print("as [Float]", c.scalars, [Float](c[1].scalars))
}
extension MLShapedArraySlice { var asArray: MLShapedArray<Scalar> { MLShapedArray(converting: self) } }

func coding() throws {
    let e = JSONEncoder()
    e.outputFormatting = .sortedKeys
    let a = MLShapedArray<Float>(scalars: [1, 2.5, 3, 4], shape: [2, 2])
    let d = try e.encode(a)
    print("json", String(decoding: d, as: UTF8.self))
    print("back", try JSONDecoder().decode(MLShapedArray<Float>.self, from: d) == a)
    print("slice", String(decoding: try e.encode(a[1]), as: UTF8.self))
    print("transposed", String(decoding: try e.encode(a.transposed()), as: UTF8.self))
    for bad in ["{}", #"{"scalarType":65568,"scalars":"AACAPwAAIEA=","shape":[2,2],"strides":[2,1]}"#, #"{"scalarType":65600,"scalars":"AACAPwAAIEA=","shape":[2],"strides":[1]}"#, #"{"shape":[3],"scalars":[1,2]}"#] {
        do { show("decoded", try JSONDecoder().decode(MLShapedArray<Float>.self, from: Data(bad.utf8))) } catch let e as DecodingError {
            switch e {
            case .keyNotFound(let k, _): print("no key", k.stringValue)
            case .dataCorrupted: print("corrupted")
            case .typeMismatch: print("another type")
            default: print("another error")
            }
        }
    }
}

func values() {
    let v: [MLSendableFeatureValue] = [.init(4), .init(2.5), .init("s"), .init(["a", "b"]), .init(["k": 1.5]), .init([3: 2]), .init(MLShapedArray<Float>(scalars: [1, 2], shape: [2])), .init(Float(1.5)), .init(Float16(1.5))]
    for x in v {
        print("value", x.type.rawValue, x.isUndefined, x.isScalar, x.isShapedArray, x.integerValue ?? -1, x.doubleValue ?? -1, x.floatValue ?? -1, x.stringValue ?? "-", x.stringArrayValue ?? [],
              x.stringDictionaryValue ?? [:], x.integerDictionaryValue ?? [:], x.shapedArrayValue(of: Float.self)?.scalars ?? [], x == x, x == v[0])
        print("  again", MLSendableFeatureValue(MLFeatureValue(x)) == x)
    }
    print("feature value", MLFeatureValue(shapedArray: MLShapedArray<Int32>(scalars: [1, 2], shape: [2])).shapedArrayValue(of: Int32.self)?.scalars ?? [])
    var h = MLOptimizationHints()
    h.reshapeFrequency = .infrequent
    let c = MLModelConfiguration()
    c.optimizationHints = h
    print("hints", c.optimizationHints.reshapeFrequency, c.optimizationHints.specializationStrategy, c.optimizationHints == h)
    print("processor", MLComputeDevice.allComputeDevices.contains { if case .cpu = $0 { return true } else { return false } })
}

func models(_ folder: URL) async throws {
    let c = MLModelConfiguration()
    c.computeUnits = .cpuOnly
    let network = try await MLModel.compileModel(at: folder.appendingPathComponent("nn_innerProduct_2.mlmodel"))
    defer { try? FileManager.default.removeItem(at: network) }
    let m = try await MLModel.load(contentsOf: network, configuration: c)
    let x = MLShapedArray<Float>(repeating: 0, shape: [3, 6])
    let y = try await m.prediction(from: try MLDictionaryFeatureProvider(dictionary: ["x": MLFeatureValue(shapedArray: x)]))
    print("prediction", y.featureNames.sorted(), y.featureValue(for: "y")?.shapedArrayValue(of: Float.self)?.shape ?? [])
    do { _ = try await m.prediction(from: try MLDictionaryFeatureProvider(dictionary: [:])) } catch { print("error", (error as NSError).domain, (error as NSError).code) }
    do { _ = try await MLModel.load(contentsOf: URL(fileURLWithPath: "/nope.mlmodelc"), configuration: c) } catch { print("error", (error as NSError).domain, (error as NSError).code) }
    if case .neuralNetwork(let n) = try await MLModelStructure.load(contentsOf: network) {
        for l in n.layers { print("layer", l.name, l.type, l.inputNames, l.outputNames) }
    }
    let program = try await MLModel.compileModel(at: folder.appendingPathComponent("state.mlmodel"))
    defer { try? FileManager.default.removeItem(at: program) }
    let s = try await MLModel.load(contentsOf: program, configuration: c)
    let state = s.makeState()
    for name in s.modelDescription.stateDescriptionsByName.keys.sorted() {
        state.withMultiArray(for: name) { a in print("state", name, a.shape, a.dataType.rawValue, a[0]) }
        print("  constraint", s.modelDescription.stateDescriptionsByName[name]?.stateConstraint?.bufferShape ?? [])
    }
    if case .program(let p) = try await MLModelStructure.load(contentsOf: program) {
        for (name, f) in p.functions.sorted(by: { $0.key < $1.key }) {
            print("function", name, f.inputs.map(\.name), f.block.outputNames, f.block.operations.filter { $0.operatorName != "const" }.map(\.operatorName))
        }
    }
}

@main struct Test {
    static func main() async throws {
        setvbuf(stdout, nil, _IOLBF, 0)
        var info = Dl_info()
        dladdr(Unmanaged.passUnretained(MLModel.self as AnyObject).toOpaque(), &info)
        print("CoreML from", String(cString: info.dli_fname))
        try arrays()
        try coding()
        values()
        try await models(URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "."))
    }
}
