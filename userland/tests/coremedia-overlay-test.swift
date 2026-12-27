// SPDX-License-Identifier: MIT OR Apache-2.0
// CoreMedia's Swift overlay: extension values, tags, block buffers, sample buffers and
// their properties, buffer queues, clocks and attachments, times.
import CoreAudio
import CoreMedia
import CoreVideo
import Foundation
import simd

typealias V = CMFormatDescription.Extensions.Value
typealias RO = CMReadOnlyDataBlockBuffer
typealias MU = CMMutableDataBlockBuffer
typealias S = CMSampleBuffer

/// Prints what the body gives, times and names shortened.
func test(_ name: String, _ body: () throws -> Any) {
    do { print(name, short("\(try body())")) } catch { print(name, "threw", error) }
}

func short(_ text: String) -> String {
    text.replacingOccurrences(
        of: #"__C\.CMTime\(value: ([-0-9]*), timescale: ([0-9]*), flags: __C\.CMTimeFlags\(rawValue: ([0-9]*)\), epoch: 0\)"#, with: "$1/$2 f$3",
        options: .regularExpression
    )
    .replacingOccurrences(of: "(extension in CoreMedia):__C.", with: "").replacingOccurrences(of: "__C.", with: "")
}

func p(_ n: String, _ v: V) {
    let r = v.propertyListRepresentation
    print(n, "\(r)".split(whereSeparator: \.isWhitespace).joined(separator: " "), CFCopyTypeIDDescription(CFGetTypeID(r as CFTypeRef))!)
}

func pcm() throws -> CMFormatDescription {
    try CMFormatDescription(
        audioStreamBasicDescription: .init(
            mSampleRate: 44100, mFormatID: kAudioFormatLinearPCM, mFormatFlags: 12, mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4,
            mChannelsPerFrame: 2, mBitsPerChannel: 16, mReserved: 0))
}

func aac() throws -> CMFormatDescription {
    try CMFormatDescription(
        audioStreamBasicDescription: .init(
            mSampleRate: 44100, mFormatID: kAudioFormatMPEG4AAC, mFormatFlags: 0, mBytesPerPacket: 0, mFramesPerPacket: 1024, mBytesPerFrame: 0,
            mChannelsPerFrame: 2, mBitsPerChannel: 0, mReserved: 0))
}

func tm(_ x: Int64) -> CMTime { CMTime(value: x, timescale: 600) }

func ti(_ x: Int64) -> CMSampleTimingInfo { .init(duration: tm(10), presentationTimeStamp: tm(x), decodeTimeStamp: .invalid) }

let d = RO(Data([0, 1, 2, 3, 4, 5, 6, 7, 8, 9]))

func pb() throws -> CVReadOnlyPixelBuffer {
    CVReadOnlyPixelBuffer(
        try CVMutablePixelBuffer(
            CVPixelBufferCreationAttributes(pixelFormatType: .init(rawValue: kCVPixelFormatType_32BGRA), size: .init(width: 8, height: 8))))
}

func data(_ n: Int = 5) throws -> CMReadySampleBuffer<RO> {
    .init(
        dataBuffer: d, formatDescription: try pcm(),
        sampleProperties: .init(sampleCount: n, sizes: .uniform(2), timings: .sequential(startingAt: ti(0))))
}

func desc(_ b: CMReadySampleBuffer<some S.Content>) -> String {
    "\(b.contentType) \(b.presentationTimeStamp.value) \(b.duration.value) \(b.decodeTimeStamp.isValid) \(b.outputPresentationTimeStamp.value) \(b.outputDuration.value)"
}

func adata(_ sz: S.SizePerSample? = [2, 3, 5], _ tim: S.TimingPerSample? = .sequential(startingAt: ti(0)), _ at: [S.SampleAttachments]? = nil) throws
    -> CMReadySampleBuffer<RO>
{ .init(dataBuffer: d, formatDescription: try aac(), sampleProperties: .init(sampleCount: 3, sizes: sz, timings: tim, attachments: at)) }

let e0 = RO()

// MARK: Format descriptions

func extensionValues() throws {
    p("num", .number(5))
    p("numd", .number(2.5))
    p("numu8", .number(UInt8(3)))
    p("numf", .number(Float(1.5)))
    p("cg", .number(CGFloat(1.5)))
    p("str", .string("x"))
    p("data", .data(Data([1, 2]) as CFData))
    p("clap", .cleanAperture(width: 10, height: 20.5, horizontalOffet: 0, verticalOffset: 1))
    p("clapr", .cleanAperture(width: (10, 1), height: (41, 2), horizontalOffet: (0, 1), verticalOffset: (1, 3)))
    p("fd", .fieldDetail(.temporalTopFirst))
    p("par", .pixelAspectRatio(horizontalSpacing: 4, verticalSpacing: 3))
    p("prim", .colorPrimaries(.p3_D65))
    p("m2", .mpeg2VideoProfile(.xf))
    p("vend", .vendor(.apple))
    p("vend", .vendor("abcd"))
    p("alpha", .alphaChannelMode(.straightAlpha))
    p("qtcol", .qtTextColor(red: 0.5, green: 1, blue: 0, alpha: 0.25))
    p("3gcol", .mobile3GPPTextColor(red: 0.5, green: 1, blue: 0, alpha: 0.25))
    p("ft", .fontTable([1: "Helvetica", 3: "Times"]))
    p(
        "qtstyle",
        .qtTextDefaultStyle(
            startChar: 0, height: 12, ascent: 10, localFontID: 1, fontFace: [.bold, .italic], fontSize: 14,
            foregroundColor: .qtTextColor(red: 1, green: 1, blue: 1, alpha: 1), defaultFontName: "Foo"))
    p(
        "qtstyle",
        .qtTextDefaultStyle(
            startChar: 0, height: 12, ascent: 10, localFontID: 1, fontFace: .all, fontSize: 14,
            foregroundColor: .qtTextColor(red: 1, green: 1, blue: 1, alpha: 1), defaultFontName: nil))
    p(
        "3gstyle",
        .mobile3GPPTextDefaultStyle(
            startChar: 1, endChar: 2, localFontID: 1, fontFace: .underline, fontSize: 14,
            foregroundColor: .mobile3GPPTextColor(red: 1, green: 1, blue: 1, alpha: 1)))
    p("rect", .textRect(top: 1, left: 2, bottom: 3, right: 4))
    p("flags", .textDisplayFlags([.scrollIn, .fillTextRegion]))
    p("flags0", .textDisplayFlags([]))
    p("just", .textJustification(.centered))
    p("srn", .sourceReferenceName(value: "n", langCode: 0))
    p("log", .logTransferFunction(.appleLog))
    p("hero", .heroEye(.left))
    p("proj", .projectionKind(.rectilinear))
    p("vp", .viewPackingKind(.sideBySide))
    let td: V.TextDisplayFlags = .init(rawValue: 0x1e0)
    print(
        td.scrollDirection.rawValue, V.FontFace.all.rawValue, V.TextJustification.right.rawValue, V.TextJustification.top.rawValue,
        V.TextJustification.bottom.rawValue)
    typealias CCV = V.ContentColorVolume
    let ccv = CCV(
        colorPrimaries: .init(x: .init(green: 1, blue: 2, red: 3), y: .init(green: -4, blue: 5, red: 6)), minimumLuminance: 7, averageLuminance: 9)
    p("ccv", ccv.rawValue)
    print(CCV(rawValue: ccv.rawValue) == ccv, CCV(rawValue: .number(1)) as Any)
    p("ccv0", CCV().rawValue)
    print(CCV(rawValue: CCV().rawValue) as Any, CCV(rawValue: .data(Data(count: 3) as CFData)) as Any)
    p("ccv1", CCV(maximumLuminance: 0x0102_0304).rawValue)
    print(
        CMFormatDescription.MediaType.video, CMFormatDescription.MediaType.video.rawValue, CMFormatDescription.MediaType(string: "abcd"),
        CMFormatDescription.MediaSubType(rawValue: 1), CMFormatDescription.MediaSubType(rawValue: 0x20), CMFormatDescription.MediaSubType.dv)
    var e = CMFormatDescription.Extensions()
    print(e.count, e == .init(base: nil))
    e[.depth] = .number(24)
    e["foo" as CFString] = "bar" as CFString
    print(e.count, e[.depth] as Any, e["foo" as CFString] as Any, e[.version] as Any)
    for (k, v) in e.sorted(by: { ($0.key as String) < ($1.key as String) }) { print(k, v) }
    print(e.startIndex == e.endIndex, e.startIndex < e.endIndex)
    e[.depth] = nil
    print(e.count)
    print(V.number(1) == .number(1), V.number(1) == .string("1"), V.number(1) == .number(1.0))
}

func tags() throws {
    print(CMTag.mediaType(.video))
    print(
        CMTag.trackID(5), CMTag.pixelFormat(kCVPixelFormatType_32BGRA), CMTag.packingType(.sideBySide), CMTag.stereoView([.leftEye, .rightEye]),
        CMTag.stereoViewInterpretation([]), CMTag.projectionType(.equirectangular), CMTag.videoLayerID(-1), CMTag.channelID(3),
        CMTag.mediaSubType(.h264))
    let tag: CMTag = CMTag.mediaType(.video)
    print(
        tag.rawCategory, tag.rawTagValue, tag == CMTag(rawCategory: tag.rawCategory, rawTagValue: tag.rawTagValue),
        tag.value(onlyIfMatching: .mediaType) as Any, tag.value(onlyIfMatching: .trackID) as Any)
    print(
        CMTag(rawCategory: 1, rawTagValue: .float64(1.5)), CMTag(rawCategory: 0x6162_6364, rawTagValue: .flags(3)),
        CMTag(rawCategory: 0x6162_6364, rawTagValue: .osType(0x6162_6364)))
    print(
        CMTag.stereoView(.leftEye).rawTagValue, CMTag.packingType(.none).rawTagValue, CMTag.trackID(5).rawTagValue, CMTag.pixelFormat(5).rawTagValue,
        CMTag.projectionType(.rectangular).rawTagValue, CMTag.mediaSubType(.h264).rawTagValue, CMTag.channelID(3).rawTagValue)
    let tags: [CMTag] = [.mediaType(.video), .trackID(1), .trackID(2)]
    print(
        tags.filter(matchingCategory: .trackID).count, tags.firstValue(matchingCategory: .trackID) as Any,
        tags.first(matchingCategory: .channelID) as Any)
    let bad = CMTag(rawCategory: 0x7472_616B, rawTagValue: .osType(4))
    print(bad.value(onlyIfMatching: .trackID) as Any, CMTypedTag<CMPersistentTrackID>.Category.trackID.rawCategory)

    test("fourcc") {
        (CMFormatDescription.MediaSubType(rawValue: 0xABCD_EF01).description, CMFormatDescription.MediaSubType(rawValue: 0x7f61_6263).description)
    }
}

// MARK: Data

func blockBuffers() {
    test("slice") {
        let s = d[2..<5]
        return (s.startIndex, s.endIndex, s.count, Array(s), s.indices, s[2])
    }
    test("regions") {
        let c = d + RO(Data([7, 8]))
        return (
            c.count, c.isContiguous, c.regions.map { ($0.startIndex, $0.endIndex, $0.count, Array($0)) }, Array(c),
            c.withContiguousStorageIfAvailable { (p: UnsafeRawBufferPointer) in p.count } as Any,
            d.withContiguousStorageIfAvailable { (p: UnsafeRawBufferPointer) in p.count } as Any
        )
    }
    test("copy big") {
        let m = MU(count: 2)
        var o = [UInt8](repeating: 7, count: 4)
        o.withUnsafeMutableBytes { m.copyBytes(to: $0) }
        return o
    }
    test("abl") {
        let l = AudioBufferList.allocate(maximumBuffers: 2)
        var a: [UInt8] = [1, 2, 3]
        var b: [UInt8] = [4, 5]
        return a.withUnsafeMutableBytes { a in
            b.withUnsafeMutableBytes { b in
                l[0] = AudioBuffer(mNumberChannels: 1, mDataByteSize: 3, mData: a.baseAddress)
                l[1] = AudioBuffer(mNumberChannels: 1, mDataByteSize: 2, mData: b.baseAddress)
                let m = MU(copying: l.unsafePointer)
                return Array(RO(m))
            }
        }
    }
    test("pool") {
        let p = MU.MemoryPool()
        let m = p.makeBlockBuffer(count: 9)
        p.flush()
        return (m.count, m.isContiguous)
    }
    test("append ref") {
        var m = MU(count: 3)
        m.replaceAll(repeating: 1)
        var n = MU(count: 4)
        n.replaceAll(repeating: 2)
        m.append(referenceOf: n, range: 1..<3)
        return Array(RO(m))
    }
    test("subBlockCapacity") {
        let m = MU(subBlockCapacity: 4)
        return (m.count, m.withUnsafeBlockRegions { $0.count })
    }
    test("ro set") {
        var b = d
        b += RO(Data([1]))
        let c = d
        return (b.count, c.count)
    }
    test("e regions") { e0.regions.count }
    test("e contig") { e0.isContiguous }
    test("e storage") { e0.withContiguousStorageIfAvailable { (p: UnsafeRawBufferPointer) in p.count } as Any }
    test("e array") { Array(e0) }
    test("set idx") {
        var m = MU(count: 6)
        m.replaceAll(repeating: 3)
        m[1] = 9
        return m[1]
    }
    test("repl rep") {
        var m = MU(count: 6)
        m.replaceAll(repeating: 3)
        m.replaceSubrange(4..<5, repeating: 0)
        return Array(RO(m))
    }
    test("mu regs") {
        var m = MU(count: 6)
        m.replaceAll(repeating: 3)
        return (m.withUnsafeBlockRegions { $0.map(\.count) }, m.isRangeContiguous(1..<3))
    }
    test("repl raw") {
        var m = MU(count: 3)
        let a: [UInt8] = [4, 5, 6]
        a.withUnsafeBytes { m.replaceAll(with: $0) }
        return Array(RO(m))
    }
    test("dispatch") {
        let x = DispatchData(bytes: [UInt8]([1, 2, 3]).withUnsafeBytes { $0 })
        return Array(RO(x))
    }
    test("dispatch2") {
        var x = DispatchData(bytes: [UInt8]([1, 2, 3]).withUnsafeBytes { $0 })
        x.append(DispatchData(bytes: [UInt8]([4, 5]).withUnsafeBytes { $0 }))
        return (Array(RO(x)), RO(x).regions.count)
    }
    test("append self") {
        var b = d
        b.append(referenceOf: d[2..<4])
        return (Array(b), b.regions.count)
    }
    test("slice pointer") { d[2..<5].withUnsafeBlockBuffer { ($0.dataLength, $0.startIndex) } }
    test("sub sub") {
        let s = d[2..<8][3..<5]
        return (s.startIndex, Array(s), s.withContiguousStorageIfAvailable { (p: UnsafeRawBufferPointer) in p.count } as Any)
    }
    test("slice append") {
        var s = d[2..<5]
        s += RO(Data([9]))
        return (s.startIndex, s.endIndex, Array(s))
    }
}

// MARK: Sample buffers

func sampleProperties() {
    test("props") {
        var p: S.SamplePropertiesCollection = [.init(size: 1, timing: ti(0)), .init(size: 1, timing: ti(10))]
        let a = (p.sizes as Any, p.timings as Any, p.attachments as Any, p.count)
        p[1].size = 4
        return (a, p.sizes as Any)
    }
    test("equal") {
        (
            S.SizePerSample.uniform(3) == [3, 3], S.SizePerSample.uniform(3) == [3], S.TimingPerSample.sequential(startingAt: ti(0)) == [ti(0)],
            [ti(0)] == S.TimingPerSample.distinct([ti(0)]),
            S.SamplePropertiesCollection(sampleCount: 2, sizes: .uniform(1), timings: nil)
                == S.SamplePropertiesCollection(sampleCount: 2, sizes: [1, 1], timings: nil)
        )
    }
    test("nil timing sub") { S.SamplePropertiesCollection(sampleCount: 2, sizes: nil, timings: nil)[0].timing }
    test("empty coll") {
        let p = S.SamplePropertiesCollection()
        return (p.count, p.sizes as Any, p.timings as Any, p.attachments as Any)
    }
    test("props set att") {
        var p: S.SamplePropertiesCollection = [.init(size: 1, timing: ti(0)), .init(timing: ti(10))]
        let a = p.sizes as Any
        p[0].attachments.doNotDisplay = true
        return (a, p[1].size as Any, p.attachments?.count as Any)
    }
    test("nil size all") {
        let p: S.SamplePropertiesCollection = [.init(timing: ti(0)), .init(timing: ti(11))]
        return (p.sizes as Any, p.timings as Any)
    }
    test("one") {
        let p: S.SamplePropertiesCollection = [.init(size: 3, timing: ti(0))]
        return (p.sizes as Any, p.timings as Any)
    }
    test("set size nil") {
        var p: S.SamplePropertiesCollection = [.init(size: 3, timing: ti(0)), .init(size: 3, timing: ti(10))]
        p[0].size = nil
        return p.sizes as Any
    }
    test("set timing same") {
        var p = S.SamplePropertiesCollection(sampleCount: 3, sizes: .uniform(1), timings: .sequential(startingAt: ti(0)))
        p[1].timing = ti(10)
        let a = p.timings as Any
        p.timings = nil
        return (a, p.timings as Any)
    }
}

func readySampleBuffers() {
    test("data") { desc(try data()) }
    test("size mismatch") {
        desc(
            CMReadySampleBuffer(
                dataBuffer: d, formatDescription: try pcm(), sampleProperties: .init(sampleCount: 3, sizes: .uniform(2), timings: nil)))
    }
    test("size too much") {
        desc(
            CMReadySampleBuffer(
                dataBuffer: d, formatDescription: try pcm(), sampleProperties: .init(sampleCount: 30, sizes: .uniform(2), timings: nil)))
    }
    test("split") { try data().splitSamples().map { (desc($0), Array($0.content)) } }
    test("mod") {
        var b = try data()
        let c = b
        b.outputPresentationTimeStamp = tm(77)
        b.sampleProperties[1].attachments.isNotSync = true
        return (
            desc(b), desc(c), b.sampleProperties[1].attachments.dictionaryRepresentation, c.sampleProperties[1].attachments.isNotSync,
            b.sampleProperties.attachments?.count as Any
        )
    }
    test("set timing") {
        var b = try data()
        b.sampleProperties[2].timing.presentationTimeStamp = tm(1000)
        return (b.sampleProperties.timings as Any, desc(b))
    }
    test("set content") {
        var b = try data()
        b.content = RO(Data([1, 2, 3, 4, 5, 6, 7, 8, 9, 10]))
        return (desc(b), Array(b.content))
    }
    test("set content sz") {
        var b = try data()
        b.content = RO(Data([1, 2]))
        return (desc(b), Array(b.content), b.totalSampleSize)
    }
    test("pcm") {
        let b = CMReadySampleBuffer(audioDataBuffer: RO(Data(count: 40)), formatDescription: try pcm(), sampleCount: 10, presentationTimeStamp: tm(5))
        return (
            desc(b), b.sampleCount, b.totalSampleSize, b.sampleProperties.sizes as Any, b.sampleProperties.timings as Any,
            b.audioStreamPacketDescriptions as Any
        )
    }
    test("marker") {
        var b = CMReadySampleBuffer<Never>(markerAt: tm(9))
        let s = (desc(b), b.markerTimeStamp.value, b.duration.isValid)
        b.markerTimeStamp = tm(10)
        b.duration = tm(4)
        return (s, desc(b), b.withUnsafeSampleBuffer { $0.numSamples })
    }
    test("dynamic") {
        let b = CMReadySampleBuffer<S.DynamicContent>(try data())
        return (
            desc(b), CMReadySampleBuffer<RO>(b) != nil, CMReadySampleBuffer<Never>(b) != nil, CMReadySampleBuffer<CVReadOnlyPixelBuffer>(b) != nil,
            CMReadySampleBuffer<[CMTaggedDynamicBuffer]>(b) != nil, "\(b.content)".prefix(30)
        )
    }
    test("reference") {
        let r = CMSampleDataReference(containerLocation: URL(fileURLWithPath: "/x"), byteOffset: 7)
        var b = CMReadySampleBuffer(
            sampleDataReference: r, formatDescription: try aac(),
            sampleProperties: .init(sampleCount: 2, sizes: [3, 4], timings: .sequential(startingAt: ti(1))))
        let c = b.content
        b.content = .init(containerLocation: URL(fileURLWithPath: "/y"), byteOffset: 8)
        return (desc(b), c, b.content, b.totalSampleSize, b.sampleProperties.sizes as Any)
    }
    test("fmt set") {
        var b = try data()
        b.formatDescription = try aac()
        return (b.formatDescription.mediaSubType, desc(b))
    }
    test("content types") {
        let s = try CMSampleBuffer(dataBuffer: nil, formatDescription: pcm(), numSamples: 1, sampleTimings: [ti(0)], sampleSizes: [4])
        let m = try CMSampleBuffer(dataBuffer: nil, formatDescription: nil, numSamples: 0, sampleTimings: [], sampleSizes: [])
        return (s.contentType, m.contentType)
    }
    test("data no sizes") {
        let b = CMReadySampleBuffer(
            dataBuffer: d, formatDescription: try aac(), sampleProperties: .init(sampleCount: 1, sizes: nil, timings: [ti(4)]))
        return (desc(b), b.totalSampleSize, b.sampleProperties.sizes as Any)
    }
    test("split aac") { try adata().splitSamples().map { (desc($0), Array($0.content), $0.sampleCount, $0.totalSampleSize) } }
    test("split aac uni") { try adata(.uniform(3)).splitSamples().map { (desc($0), Array($0.content)) } }
    test("split aac nosize") { try adata(nil).splitSamples().map { (desc($0), Array($0.content)) } }
    test("no timing") {
        let b = try adata([2, 3, 5], nil)
        return (desc(b), b.sampleProperties.timings as Any, b.outputSampleTimings as Any)
    }
    test("output offset") {
        var b = try adata()
        b.outputPresentationTimeStamp = tm(77)
        return (b.outputSampleTimings as Any, b.outputDecodeTimeStamp.isValid)
    }
    test("decoded") {
        let b = try adata([2, 3, 5], .sequential(presentationTimeOfFirstSample: tm(1), uniformDuration: tm(2), decodeTimeOfFirstSample: tm(0)))
        return (desc(b), b.sampleProperties[2].timing)
    }
    test("copyPCM") {
        let b = CMReadySampleBuffer(audioDataBuffer: d, formatDescription: try pcm(), sampleCount: 2, presentationTimeStamp: tm(5))
        let l = AudioBufferList.allocate(maximumBuffers: 1)
        let m = UnsafeMutableRawPointer.allocate(byteCount: 8, alignment: 8)
        l[0] = AudioBuffer(mNumberChannels: 2, mDataByteSize: 4, mData: m)
        try b.copyPCMData(fromRange: 1..<2, into: l.unsafeMutablePointer)
        return Array(UnsafeRawBufferPointer(start: m, count: 4))
    }
    test("pixel no fmt ext") {
        let b = CMReadySampleBuffer(pixelBuffer: try pb(), presentationTimeStamp: tm(9))
        return (b.withUnsafeSampleBuffer { ($0.numSamples, $0.dataReadiness, $0.sampleAttachments.count) })
    }
    test("pixel set dyn") {
        var b = CMReadySampleBuffer<S.DynamicContent>(CMReadySampleBuffer(pixelBuffer: try pb(), presentationTimeStamp: tm(9)))
        b.content = .pixelBuffer(try pb())
        return desc(b)
    }
    test("dyn set data") {
        var b = CMReadySampleBuffer<S.DynamicContent>(try data())
        b.content = .dataBuffer(RO(Data([1])))
        return desc(b)
    }
    test("dyn opt fmt") {
        let b = CMReadySampleBuffer<S.DynamicContent>(CMReadySampleBuffer<Never>(markerAt: tm(1)))
        return (b.formatDescription as Any, b.sampleCount, "\(b.content)")
    }
    test("notready ro") {
        let s = try CMSampleBuffer(
            dataBuffer: d.withUnsafeBlockBuffer { $0 }, formatDescription: pcm(), numSamples: 1, sampleTimings: [ti(0)], sampleSizes: [4],
            makeDataReadyHandler: { _ in 0 })
        return s.contentType
    }
    test("fmt") {
        let b = try data()
        return (b.formatDescription.mediaType, b.formatDescription.extensions.count)
    }
}

func fmt(_ id: UInt32) -> CMFormatDescription {
    try! CMFormatDescription(
        audioStreamBasicDescription: .init(
            mSampleRate: 44100, mFormatID: id, mFormatFlags: 12, mBytesPerPacket: 2, mFramesPerPacket: 1, mBytesPerFrame: 2, mChannelsPerFrame: 1,
            mBitsPerChannel: 16, mReserved: 0))
}
func sb(_ id: UInt32, _ n: Int, _ sizes: [Int], _ timings: [CMSampleTimingInfo]) -> S {
    let b = try! CMBlockBuffer(length: 10)
    try! b.assureBlockMemory()
    return try! S(dataBuffer: b, formatDescription: fmt(id), numSamples: n, sampleTimings: timings, sampleSizes: sizes)
}
func d(_ t: CMTime) -> String { t.isValid ? "\(t.value)/\(t.timescale)" : "inv" }
func d(_ b: S) -> String {
    "n\(b.numSamples) \(d(b.presentationTimeStamp)) \(d(b.duration)) out \(d(b.outputPresentationTimeStamp)) \(d(b.outputDuration)) size \(b.totalSampleSize) att \(CMSampleBufferGetSampleAttachmentsArray(b, createIfNecessary: false).map { "\(($0 as NSArray))".filter { !$0.isWhitespace } } ?? "nil")"
}
func out(_ b: S) -> String {
    "\((try? b.outputSampleTimingInfos())?.map { "\(d($0.presentationTimeStamp)) \(d($0.duration)) \(d($0.decodeTimeStamp))" } as Any)"
}

func sampleBuffers() {
    for (name, id) in [("pcm", kAudioFormatLinearPCM), ("aac", kAudioFormatMPEG4AAC)] {
        for sizes in [[2], [], [1, 2, 3, 2, 2]] {
            let b = sb(id, 5, sizes, [ti(5)])
            b.sampleAttachments[1][.init(rawValue: "a" as CFString)] = 7
            print(name, sizes, (try? b.singleSampleBuffers())?.map(d) as Any)
        }
    }
    let b = sb(kAudioFormatMPEG4AAC, 2, [2, 3], [ti(5)])
    b.sampleAttachments[0][.init(rawValue: "a" as CFString)] = 7
    b.attachments[.init(rawValue: "p" as CFString)] = .shouldPropagate(1)
    b.attachments[.init(rawValue: "np" as CFString)] = .shouldNotPropagate(1)
    func out(_ b: S) -> String {
        "\((try? b.outputSampleTimingInfos())?.map { "\(d($0.presentationTimeStamp)) \(d($0.duration)) \(d($0.decodeTimeStamp))" } as Any)"
    }
    print(d(b), out(b))
    let c = try! S(copying: b, withNewTiming: [ti(9)])
    print("copy timing", d(c), c.attachments.propagated.count, c.attachments.nonPropagated.count)
    let c2 = try! S(copying: b)
    print("copy", d(c2), c2.attachments.propagated.count, c2.attachments.nonPropagated.count)
    try! b.setOutputPresentationTimeStamp(tm(77))
    print(d(b), out(b))
    let c3 = try! S(copying: b, withNewTiming: [ti(9)])
    print("copy timing", d(c3), out(c3))
    let c4 = try! S(copying: b)
    print("copy", d(c4), out(c4))
    let e = sb(kAudioFormatMPEG4AAC, 2, [2, 3], [ti(0), ti(20)])
    print(out(e))
    try! e.setOutputPresentationTimeStamp(tm(77))
    print(out(e))
    let z = sb(kAudioFormatMPEG4AAC, 2, [2, 3], [ti(0)])
    try! z.setOutputPresentationTimeStamp(tm(0))
    print(out(z), d(z))
    z.attachments[.speedMultiplier] = .shouldPropagate(2.0)
    print("speed", out(z), d(z))
    z.attachments[.trimDurationAtStart] = .shouldPropagate(CMTimeCopyAsDictionary(tm(3), allocator: nil)!)
    print("trim", out(z), d(z))
    for n in [0, 1] {
        let m = try! S(dataBuffer: nil, formatDescription: nil, numSamples: n, sampleTimings: [ti(5)], sampleSizes: [])
        print("marker", d(m), out(m))
        let mm = try! S(copying: m, withNewTiming: [ti(9)])
        print(d(mm))
        try! m.setOutputPresentationTimeStamp(tm(1))
        print(d(m), out(m))
    }

}

// MARK: Multi-image video

/// Writes HEVC parameter sets.
struct W {
    var bits: [UInt8] = []
    mutating func u(_ v: Int, _ n: Int) { for i in stride(from: n - 1, through: 0, by: -1) { bits.append(UInt8((v >> i) & 1)) } }
    mutating func ue(_ v: Int) {
        let x = v + 1
        let n = Int.bitWidth - x.leadingZeroBitCount
        u(0, n - 1)
        u(x, n)
    }
    mutating func align(_ b: Int) { while bits.count % 8 != 0 { u(b, 1) } }
    var bytes: [UInt8] {
        var o: [UInt8] = []
        var z = 0
        var i = 0
        while i < bits.count {
            var b: UInt8 = 0
            for k in 0..<8 { b = b << 1 | (i + k < bits.count ? bits[i + k] : 0) }
            i += 8
            if z >= 2 && b <= 3 {
                o.append(3)
                z = 0
            }
            o.append(b)
            z = b == 0 ? z + 1 : 0
        }
        return o
    }
}
func ptl(_ w: inout W, _ full: Bool) {
    if full {
        w.u(0, 2)
        w.u(0, 1)
        w.u(1, 5)
        w.u(0x6000_0000, 32)
        w.u(0xb, 4)
        w.u(0, 43)
        w.u(0, 1)
    }
    w.u(90, 8)
}
func vps(layers: [Int], order: [Int], views: [Int], idlen: Int, present: Bool = true, split: Bool = false, aux: [Int]? = nil) -> [UInt8] {
    var w = W()
    w.u(0x4001, 16)
    w.u(0, 4)
    w.u(1, 1)
    w.u(1, 1)
    w.u(layers.count - 1, 6)
    w.u(0, 3)
    w.u(1, 1)
    w.u(0xffff, 16)
    ptl(&w, true)
    w.u(1, 1)
    w.ue(4)
    w.ue(2)
    w.ue(0)
    w.u(layers.max()!, 6)
    w.ue(0)
    w.u(0, 1)
    w.u(1, 1)
    w.align(1)
    if layers.count > 1 { ptl(&w, false) }
    w.u(split ? 1 : 0, 1)
    for i in 0..<16 { w.u(i == 1 || (i == 3 && aux != nil) ? 1 : 0, 1) }
    let dims = aux == nil ? 1 : 2
    for _ in 0..<(split ? dims - 1 : dims) { w.u(1, 3) }
    w.u(present ? 1 : 0, 1)
    for i in 1..<max(layers.count, 1) {
        if present { w.u(layers[i], 6) }
        if !split {
            w.u(order[i], 2)
            if let aux { w.u(aux[i], 2) }
        }
    }
    w.u(idlen, 4)
    if idlen > 0 { for v in views { w.u(v, idlen) } }
    w.u(0, 40)
    w.u(1, 1)
    w.align(0)
    return w.bytes
}
func sei(_ l: Int, _ r: Int, type: Int = 176) -> [UInt8] {
    var p = W()
    p.ue(31)
    p.u(0, 1)
    p.ue(0)
    p.ue(l)
    p.ue(r)
    p.u(0, 6)
    p.u(0, 1)
    p.u(0, 1)
    p.align(0)
    let b = p.bytes
    return [0x4e, 1, UInt8(type), UInt8(b.count)] + b + [0x80]
}
func hvcC(_ arrays: [(Int, [[UInt8]])]) -> Data {
    var d: [UInt8] = [1, 1, 0x60, 0, 0, 0, 0xb0, 0, 0, 0, 0, 0, 90, 0xf0, 0, 0xfc, 0xfd, 0xf8, 0xf8, 0, 0, 0xb, UInt8(arrays.count)]
    for (t, n) in arrays {
        d += [UInt8(t), 0, UInt8(n.count)]
        for x in n { d += [0, UInt8(x.count)] + x }
    }
    return Data(d)
}
func run(_ name: String, _ data: Data, lhvC: Bool = true, codec: CMVideoCodecType = kCMVideoCodecType_HEVC) {
    let atoms: [String: Any] = lhvC ? ["hvcC": data, "lhvC": Data([1, 0xf0, 0, 0xfc, 0xcb, 0])] : ["hvcC": data]
    var f: CMFormatDescription?
    CMVideoFormatDescriptionCreate(
        allocator: nil, codecType: codec, width: 64, height: 64,
        extensions: [kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms: atoms] as CFDictionary, formatDescriptionOut: &f)
    var a: CFArray?
    let r = __CMVideoFormatDescriptionCopyTagCollectionArray(f!, &a)
    let t = (a as? [AnyObject])?.map { c -> String in
        let c = c as! __CMTagCollection
        var tags = [__CMTag](repeating: __CMTag(), count: 8)
        var n = 0
        __CMTagCollectionGetTags(c, &tags, 8, &n)
        return "[" + tags.prefix(n).map { __CMTagCopyDescription(nil, $0)! as String }.joined(separator: " ") + "]"
    }
    print(name, r, t?.joined(separator: " ") ?? "nil")
}

func eyes() {
    let v = vps(layers: [0, 1], order: [0, 1], views: [0, 1], idlen: 1)
    run("plain", hvcC([(0xa0, [v]), (0xa7, [sei(0, 1)])]))
    run("no lhvC", hvcC([(0xa0, [v]), (0xa7, [sei(0, 1)])]), lhvC: false)
    run("swapped", hvcC([(0xa0, [v]), (0xa7, [sei(1, 0)])]))
    run("no sei", hvcC([(0xa0, [v])]))
    run("other sei", hvcC([(0xa0, [v]), (0xa7, [sei(0, 1, type: 5)])]))
    run("sei first", hvcC([(0xa7, [sei(0, 1)]), (0xa0, [v])]))
    run("no vps", hvcC([(0xa7, [sei(0, 1)])]))
    let v57 = vps(layers: [0, 3], order: [0, 1], views: [5, 7], idlen: 4)
    run("ids 5 7", hvcC([(0xa0, [v57]), (0xa7, [sei(7, 5)])]))
    run("unknown view", hvcC([(0xa0, [v57]), (0xa7, [sei(5, 9)])]))
    run("not present", hvcC([(0xa0, [vps(layers: [0, 1], order: [0, 1], views: [2, 3], idlen: 3, present: false)]), (0xa7, [sei(3, 2)])]))
    run("three", hvcC([(0xa0, [vps(layers: [0, 1, 2], order: [0, 1, 2], views: [0, 1, 2], idlen: 2)]), (0xa7, [sei(0, 2)])]))
    run("no lens", hvcC([(0xa0, [vps(layers: [0, 1], order: [0, 1], views: [], idlen: 0)]), (0xa7, [sei(0, 1)])]))
    run("same view", hvcC([(0xa0, [vps(layers: [0, 1], order: [0, 0], views: [0], idlen: 1)]), (0xa7, [sei(0, 0)])]))
    run("aux", hvcC([(0xa0, [vps(layers: [0, 1, 2], order: [0, 1, 0], views: [0, 1], idlen: 1, aux: [0, 0, 1])]), (0xa7, [sei(0, 1)])]))
    run("split", hvcC([(0xa0, [vps(layers: [0, 1], order: [0, 1], views: [0, 1], idlen: 1, split: true)]), (0xa7, [sei(0, 1)])]))
    run("one layer", hvcC([(0xa0, [vps(layers: [0], order: [0], views: [0], idlen: 1)]), (0xa7, [sei(0, 1)])]))
    run("hev1", hvcC([(0xa0, [v]), (0xa7, [sei(0, 1)])]), codec: 0x6865_7631)
    run("dvh1", hvcC([(0xa0, [v]), (0xa7, [sei(0, 1)])]), codec: 0x6476_6831)
    run("avc1", hvcC([(0xa0, [v]), (0xa7, [sei(0, 1)])]), codec: kCMVideoCodecType_H264)

}

// MARK: Queues, clocks and attachments

func marker(_ pts: Int64, _ size: Int = 4) throws -> CMSampleBuffer {
    try CMSampleBuffer(dataBuffer: nil, formatDescription: aac(), numSamples: 1, sampleTimings: [ti(pts)], sampleSizes: [size])
}

func queues() throws {
    let q = try CMBufferQueue(capacity: 3, handlers: .outputPTSSortedSampleBuffers)
    var fired = 0
    let token = try q.installTrigger(condition: .whenBufferCountBecomesGreaterThan(1)) { _ in fired += 1 }
    for pts in [30, 10, 20] as [Int64] { try q.enqueue(marker(pts)) }
    print(
        "queue", q.bufferCount, fired, q.testTrigger(token), d(q.duration), d(q.minPresentationTimeStamp), d(q.maxPresentationTimeStamp),
        d(q.endPresentationTimeStamp), q.totalSize)
    print("  order", q.buffers.map { ($0 as! CMSampleBuffer).presentationTimeStamp.value })
    test("  full") { try q.enqueue(marker(40)) }
    try q.removeTrigger(token)
    print(
        "  head", (q.head as! CMSampleBuffer).presentationTimeStamp.value, (q.dequeue() as! CMSampleBuffer).presentationTimeStamp.value,
        (q.dequeueIfDataReady() as! CMSampleBuffer).presentationTimeStamp.value)
    q.setValidationHandler { _, buffer in
        if (buffer as! CMSampleBuffer).presentationTimeStamp.value == 5 { throw CMBufferQueue.Error.invalidBuffer }
    }
    test("  invalid") { try q.enqueue(marker(5)) }
    try q.markEndOfData()
    print("  end", q.containsEndOfData, q.isAtEndOfData, q.isEmpty)
    var left: [Int64] = []
    try q.reset { left.append(($0 as! CMSampleBuffer).presentationTimeStamp.value) }
    print("  reset", left, q.isEmpty, q.containsEndOfData)

    let own = CMBufferQueue.Handlers {
        $0.getDuration { CMTime(value: CMTimeValue(($0 as! NSNumber).intValue), timescale: 10) }
        $0.compare { ($0 as! NSNumber).compare($1 as! NSNumber) == .orderedAscending ? .compareLessThan : .compareGreaterThan }
        $0.getSize { _ in 3 }
    }
    let numbers = try CMBufferQueue(capacity: 0, handlers: own)
    for n in [3, 1, 2] { try numbers.enqueue(n as NSNumber) }
    print(
        "  own handlers", numbers.buffers.map { ($0 as! NSNumber).intValue }, d(numbers.duration), numbers.totalSize,
        d(numbers.minPresentationTimeStamp))

    let simple = try CMSimpleQueue(capacity: 2)
    let memory = UnsafeRawPointer(bitPattern: 16)!
    try simple.enqueue(memory)
    print("simple", simple.count, simple.capacity, simple.fullness, simple.head == memory, simple.dequeue() == memory, simple.dequeue() == nil)
    try simple.enqueue(memory)
    try simple.enqueue(memory)
    test("  full") { try simple.enqueue(memory) }
}

func clocks() throws {
    let base = try CMTimebase(sourceClock: .hostTimeClock)
    try base.setTime(tm(600))
    print("timebase", base.rate, d(base.time), base.effectiveRate, base.source is CMClock, base.sourceTimebase == nil)
    try base.setRate(2)
    let child = try CMTimebase(sourceTimebase: base)
    print("  child", child.source is CMTimebase, child.effectiveRate, child.rate, child.ultimateSourceClock == .hostTimeClock)
    try child.setRateAndAnchorTime(rate: 0.5, anchorTime: tm(0), referenceTime: tm(0))
    print("  rate", child.rate, child.effectiveRate, try child.rate(relativeTo: CMClock.hostTimeClock), child.mightDrift(relativeTo: base))
    print("  long", CMTimebase.veryLongTimeInterval, CMTimebase.farFuture)

    let b = try marker(1)
    b.attachments[.forceKeyFrame] = .shouldPropagate(true)
    b.attachments[.init(rawValue: "mine" as CFString)] = .shouldNotPropagate("x")
    print(
        "attachments", b.attachments.propagated.count, b.attachments.nonPropagated.count, b.attachments[.forceKeyFrame]?.value as Any,
        b.attachments[.forceKeyFrame]?.mode as Any)
    let other = try marker(2)
    b.propagateAttachments(to: other)
    print("  propagated", other.attachments.propagated.count, other.attachments.nonPropagated.count)
    b.attachments.removeAll()
    print("  removed", b.attachments.propagated.count)
}

func formats() throws {
    var extensions = CMFormatDescription.Extensions()
    extensions[.pixelAspectRatio] = .pixelAspectRatio(horizontalSpacing: 4, verticalSpacing: 3)
    let video = try CMFormatDescription(videoCodecType: .h264, width: 640, height: 480, extensions: extensions)
    print(
        "video", video.mediaType, video.mediaSubType, video.dimensions, video.presentationDimensions(), video.nalUnitHeaderLength as Any,
        video.parameterSets.count, video.tagCollections as Any)
    print(
        "  equal", video == video, try video == CMFormatDescription(videoCodecType: .h264, width: 640, height: 480),
        video.equalTo(try CMFormatDescription(videoCodecType: .h264, width: 640, height: 480), extensionKeysToIgnore: [.pixelAspectRatio]))
    test("  no style") { try video.defaultStyle() }

    let layout = ManagedAudioChannelLayout(tag: kAudioChannelLayoutTag_Stereo)
    let audio = try CMFormatDescription(
        audioStreamBasicDescription: pcm().audioStreamBasicDescription!, layout: layout, magicCookie: Data([1, 2, 3]))
    print(
        "audio", audio.magicCookie as Any, audio.audioChannelLayout?.tag as Any, audio.audioFormatList.count,
        audio.mostCompatibleFormat?.mASBD.mFormatID as Any)
    let (equal, mask) = try audio.equalTo(pcm())
    print("  mask", equal, mask.rawValue)

    let code = try CMFormatDescription(
        timeCodeFormatType: .timeCode32, frameDuration: CMTime(value: 1001, timescale: 30000), frameQuanta: 30,
        flags: [.dropFrame, .twentyFourHourMax])
    print("time code", code.mediaType, d(code.frameDuration), code.frameQuanta, code.timeCodeFlags.rawValue)
    let metadata = try CMFormatDescription(boxedMetadataSpecifications: [
        [
            kCMMetadataFormatDescriptionMetadataSpecificationKey_Identifier as String: "mdta/org.example.x" as CFString,
            kCMMetadataFormatDescriptionMetadataSpecificationKey_DataType as String: kCMMetadataBaseDataType_UTF8,
        ]
    ])
    print("metadata", metadata.mediaType, metadata.mediaSubType, metadata.identifiers)
    print("muxed", try CMFormatDescription(muxedStreamType: .mpeg2Transport).mediaSubType)
}

// MARK: Times

func times() {
    print(
        "hash",
        Set([
            CMTime(value: 1, timescale: 2), CMTime(value: 2, timescale: 4), CMTime(value: 1, timescale: 3), .invalid, .zero,
            CMTime(value: 0, timescale: 7),
        ]).count,
        Set([CMTimeRange(start: tm(0), duration: tm(60)), CMTimeRange(start: .zero, duration: CMTime(value: 1, timescale: 10))]).count)
    for (value, scale) in [(20, 600), (7, 600), (5, 1_000_000_000), (.max / 2, 600), (-7, 700_000_000), (3, 2_147_483_647)] as [(Int64, Int32)] {
        let time = CMTime(value: value, timescale: scale)
        for by in [0.5, 1.5, -0.5, 1 / 3.0, 1e-12, 1e6, 1e12 + 0.5, .infinity, .nan, 0, 3] {
            print(value, scale, by, short("\(CMTimeMultiplyByFloat64(time, multiplier: by))"))
        }
        for (by, over) in [(1, 2), (2, 3), (3, 1), (-1, 5), (1, 2_000_000_000), (7, 4), (1, 0)] as [(Int32, Int32)] {
            print(value, scale, by, over, short("\(CMTimeMultiplyByRatio(time, multiplier: by, divisor: over))"))
        }
    }
}

@main
enum Main {
    static func main() throws {
        setvbuf(stdout, nil, _IOLBF, 0)
        var info = Dl_info()
        dladdr(unsafeBitCast(CMTag.self as AnyClass, to: UnsafeRawPointer.self), &info)
        print(String(cString: info.dli_fname))
        try extensionValues()
        try tags()
        blockBuffers()
        sampleProperties()
        readySampleBuffers()
        sampleBuffers()
        eyes()
        try queues()
        try clocks()
        try formats()
        times()
    }
}
