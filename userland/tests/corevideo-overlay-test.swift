// SPDX-License-Identifier: MIT OR Apache-2.0
// CoreVideo's Swift half: pixel buffers, their attributes, pools, format descriptions,
// errors and times.
import CoreVideo
import Foundation
import IOSurface

typealias Creation = CVPixelBufferCreationAttributes

func text(_ raw: [String: any Sendable]) -> String {
    raw.sorted { $0.key < $1.key }.map { "\($0.key): \("\($0.value)".split(whereSeparator: \.isWhitespace).joined(separator: " "))" }.joined(separator: ", ")
}

func text(_ a: Creation?) -> String {
    guard let a else { return "nil" }
    return "\(a.pixelFormatType.rawValue) \(a.size) \(a.backing) \(a.compatibility.rawValue) \(a.planeAlignment as Any) \(a.bytesPerRowAlignment as Any) \(a.extendedPixels as Any)"
}

func attempt(_ name: String, _ body: () throws -> Void) {
    do { try body(); print(name, "ok") } catch { print(name, error) }
}

let bgra = CVPixelFormatType(rawValue: kCVPixelFormatType_32BGRA)
let yuv = CVPixelFormatType(rawValue: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange)

func attributes() {
    for compatibility: CVPixelFormatDescription.Compatibility in [[], .metalTexture, [.cgImage, .cgBitmapContext], .ioSurfaceCoreAnimation] {
        let a = Creation(pixelFormatType: bgra, size: .init(width: 64, height: 32), compatibility: compatibility, bytesPerRowAlignment: 32,
                         planeAlignment: 16, extendedPixels: .init(left: 1, right: 2, top: 3, bottom: 4))
        let client = CVPixelBufferAttributes(a)
        print("creation", compatibility.rawValue, a.backing, text(client.rawAttributes))
        print("  and back", text(Creation(client)), client.compatibility.rawValue)
    }
    var a = Creation(pixelFormatType: bgra, size: .init(width: 64, height: 32))
    for backing: Creation.Backing in [.ioSurface, .memory, .ioSurfaceWithProperties(["IOSurfaceName": "x"])] {
        a.backing = backing
        print("backing", text(CVPixelBufferAttributes(a).rawAttributes))
    }
    print("empty", text(CVPixelBufferAttributes().rawAttributes), text(Creation(CVPixelBufferAttributes())))
    var two = CVPixelBufferAttributes(pixelFormatTypes: [bgra, yuv], size: .init(width: 3, height: 4), compatibility: .cgImage)
    print("two", text(two.rawAttributes), text(Creation(two)))
    two.pixelFormatTypes = [yuv]
    print("one", text(two.rawAttributes), two.pixelFormatType as Any)
    two.pixelFormatTypes = nil
    print("none", text(two.rawAttributes), two.pixelFormatTypes as Any)

    let dictionaries: [[String: any Sendable]] = [
        ["PixelFormatType": bgra.rawValue, "Width": 5, "Height": 6, "foo": 1, "CGImageCompatibility": true],
        ["PixelFormatType": [bgra.rawValue], "Width": 5, "Height": 6, "IOSurfaceProperties": [String: Int](), "ExtendedPixelsLeft": 2],
        ["PixelFormatType": bgra.rawValue, "Width": 5, "Height": 6.0], ["PixelFormatType": bgra.rawValue, "Width": 5],
        ["PixelFormatType": "x", "Width": 5, "Height": 6], ["Width": 5, "Height": 6], ["PixelFormatType": bgra.rawValue, "IOSurfaceProperties": 4],
    ]
    for raw in dictionaries {
        let r = CVPixelBufferAttributes(rawAttributes: raw)
        print("raw", text(Creation(r)), "|", r.compatibility.rawValue, r.backing, r.size as Any, r.extendedPixels as Any, r.pixelFormatTypes as Any)
        if let creation = Creation(r) { print("  kept", text(CVPixelBufferAttributes(creation).rawAttributes)) }
    }
    var r = CVPixelBufferAttributes(rawAttributes: ["foo": 1])
    r.size = .init(width: 7, height: 8)
    r.planeAlignment = 64
    r.bytesPerRowAlignment = 128
    r.extendedPixels = .init(right: 2)
    r.backing = .ioSurface
    r.compatibility = .metalTexture
    r.pixelFormatType = yuv
    print("set", text(r.rawAttributes), r.planeAlignment as Any, r.bytesPerRowAlignment as Any)
    (r.size, r.planeAlignment, r.bytesPerRowAlignment, r.extendedPixels, r.pixelFormatType) = (nil, nil, nil, nil, nil)
    r.backing = .memory
    print("unset", text(r.rawAttributes))

    a.backing = .ioSurface
    let both = CVPixelBufferAttributes(pixelFormatTypes: [bgra, yuv], compatibility: .metalTexture, bytesPerRowAlignment: 12)
    let aligned = CVPixelBufferAttributes(bytesPerRowAlignment: 16, extendedPixels: .init(left: 3, right: 1))
    let padded = CVPixelBufferAttributes(extendedPixels: .init(left: 1, right: 2))
    print("merged", CVPixelBufferAttributes(merging: [CVPixelBufferAttributes(a), both, aligned, padded]).map { text($0.rawAttributes) } as Any)
    print("conflict", CVPixelBufferAttributes(merging: [CVPixelBufferAttributes(a), CVPixelBufferAttributes(pixelFormatTypes: [yuv])]) == nil,
          CVPixelBufferAttributes(merging: [CVPixelBufferAttributes(a), CVPixelBufferAttributes(size: .init(width: 1, height: 1))]) == nil)
    print("of all", CVPixelBufferAttributes(merging: []) != nil)

    var b = a
    print("equal", a == b)
    b.backing = .ioSurfaceWithProperties(["x": 1])
    var c = b
    print(a == b, b == c)
    c.backing = .ioSurfaceWithProperties(["x": 2])
    print(b == c)
}

func buffers() throws {
    var a = Creation(pixelFormatType: bgra, size: .init(width: 64, height: 32), extendedPixels: .init(left: 1, right: 1, top: 1, bottom: 1))
    a.backing = .memory
    var image = try CVMutablePixelBuffer(a)
    print("buffer", image.size, image.pixelFormatType, image.extendedPixels, image.planeCount, image.isPlanar, image.planeProperties.map(\.size))
    print("image", image.encodedSize, image.displaySize, image.cleanRect, image.originPosition, image.colorSpace as Any)
    print("creation", text(image.creationAttributes))
    print("compatible", image.isCompatibleWith(a), image.isCompatibleWith(CVPixelBufferAttributes(pixelFormatTypes: [yuv])),
          image.isCompatibleWith(CVPixelBufferAttributes()))
    print("surface", image.withUnsafeBackingIOSurfaceIfPresent { $0.width } as Any)
    image.accessUnsafeMutableRawPlaneBytes { planes in
        for plane in planes {
            print("plane", plane.bytes.count == plane.properties.bytesPerRow * plane.properties.size.height)
            for x in 0..<64 { plane.bytes.storeBytes(of: UInt32(x + 1), toByteOffset: x * 4, as: UInt32.self) }
        }
    }
    print("filled", image.fillExtendedPixels())
    image.accessUnsafeMutableRawPlaneBytes { planes in
        let first = planes[0].bytes.baseAddress!
        print("edges", (first - 4).load(as: UInt32.self), (first + 64 * 4).load(as: UInt32.self),
              (first - planes[0].properties.bytesPerRow + 8).load(as: UInt32.self))
    }
    let shared = CVReadOnlyPixelBuffer(image)
    print("shared", shared.accessUnsafeRawPlaneBytes { $0[0].bytes.load(fromByteOffset: 12, as: UInt32.self) }, shared.size)

    (a.pixelFormatType, a.backing, a.extendedPixels) = (yuv, .ioSurface, nil)
    var planar = try CVMutablePixelBuffer(a)
    print("planar", planar.size, planar.planeCount, planar.isPlanar, planar.planeProperties, planar.withUnsafeBackingIOSurfaceIfPresent { $0.planeCount } as Any)
    print("bytes", planar.accessUnsafeMutableRawPlaneBytes { $0.map(\.bytes.count) }, planar.fillExtendedPixels())
    print("creation", text(planar.creationAttributes))

    let surface = IOSurface(properties: [.width: 64, .height: 32, .bytesPerElement: 4, .pixelFormat: bgra.rawValue])!
    a.pixelFormatType = bgra
    let backed = try CVMutablePixelBuffer(unsafeBacking: surface, matching: a)
    print("backed", backed.size, backed.planeProperties, backed.withUnsafeBackingIOSurfaceIfPresent { $0 === surface } as Any)
    attempt("unknown format") { a.pixelFormatType = .init(rawValue: 1); _ = try CVMutablePixelBuffer(a) }
    a.pixelFormatType = bgra
    attempt("no size") { a.size = .zero; _ = try CVMutablePixelBuffer(a) }
    attempt("negative") { a.size = .init(width: -1, height: 2); _ = try CVMutablePixelBuffer(a) }
}

func pools() throws {
    var pool = try CVMutablePixelBuffer.Pool(pixelBufferAttributes: Creation(pixelFormatType: bgra, size: .init(width: 8, height: 8)))
    print("pool", text(pool.pixelBufferAttributes))
    let first = try pool.makeMutablePixelBuffer()
    print("first", first.size)
    attempt("over the threshold") { _ = try pool.makeMutablePixelBuffer(.init(allocationThreshold: 1)) }
    pool.flush()
    pool.flush(agedOutOnly: false)
    var made: CVPixelBufferPool?
    CVPixelBufferPoolCreate(nil, nil, ["PixelFormatType": bgra.rawValue, "Width": 5, "Height": 6] as CFDictionary, &made)
    pool = CVMutablePixelBuffer.Pool(unsafePool: made!)
    print("C pool", text(pool.pixelBufferAttributes))
    print("configurations", CVMutablePixelBuffer.Pool.Configuration() == .init(ageOutDuration: 1), CVMutablePixelBuffer.Pool.Configuration(minimumBufferCount: 2) == .init())
}

func show(_ f: CVPixelFormatDescription?) {
    guard let f else { print("no description"); return }
    func layout(_ x: CVPixelFormatDescription.PixelLayout) -> String {
        "\(x.blockSize) \(x.bitsPerBlock) \(x.bitsPerComponent as Any) \(x.blockAlignment) \(x.subsampling) \(x.blackBlock.map(Array.init) as Any) \(x.cgBitmapInfo?.rawValue as Any)"
    }
    print("description", f.pixelFormatType.rawValue, f.name, f.components.rawValue, f.componentRange as Any)
    switch f.planeConfiguration {
    case .nonPlanar(let x): print("  one", layout(x))
    case .planar(let xs): xs.forEach { print("  plane", layout($0)) }
    @unknown default: break
    }
}

func formats() throws {
    let registry = CVPixelFormatDescription.Registry.shared
    show(registry[bgra])
    show(registry[yuv])
    print("compressed", bgra.isCompressionAvailable, CVPixelFormatType(rawValue: kCVPixelFormatType_Lossless_32BGRA).isCompressionAvailable)
    let mine = CVPixelFormatDescription(pixelFormatType: .init(rawValue: 0x4669_6e63), name: "Finch", components: [.rgb, .alpha], componentRange: .full,
                                        planeConfiguration: .nonPlanar(.init(blockSize: .init(width: 2, height: 1), bitsPerBlock: 32, bitsPerComponent: 5, blackBlock: Data([1, 2, 3, 4]))))
    registry.register(mine)
    show(registry[mine.pixelFormatType])
    print("same", registry[mine.pixelFormatType] == mine)
    let raw = CVPixelFormatDescriptionCreateWithPixelFormatType(nil, mine.pixelFormatType.rawValue) as? [String: Any] ?? [:]
    print("dictionary", raw.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" })
    var buffer = try CVMutablePixelBuffer(Creation(pixelFormatType: mine.pixelFormatType, size: .init(width: 6, height: 4), extendedPixels: .init(left: 2, right: 2)))
    print("in it", buffer.planeProperties, buffer.fillExtendedPixels())
    let planar = CVPixelFormatDescription(pixelFormatType: .init(rawValue: 0x4669_6e64), name: "Finch 2", components: .yCbCr, componentRange: .wide,
                                          planeConfiguration: .planar([.init(bitsPerBlock: 8), .init(bitsPerBlock: 16, blockAlignment: .init(horizontal: 2, vertical: 4), subsampling: .init(horizontal: 2, vertical: 2), cgBitmapInfo: .byteOrder16Big)]))
    registry.register(planar)
    show(registry[planar.pixelFormatType])
}

func errorsAndTimes() {
    for code: CVReturn in [0, -6660, -6661, -6662, -6663, -6670, -6671, -6672, -6673, -6680, -6681, -6682, -6683, -6684, -6689, -6690, -6691, -6692, -50] {
        print("error", code, CVError(rawValue: code) as Any, CVError(rawValue: code)?.localizedDescription as Any)
    }
    attempt("check") { try CVError.check(0) }
    attempt("check") { try CVError.check(CVError.retry.rawValue) }
    print(CVError.invalidSize.errorDescription as Any, (CVError.unsupported as NSError).domain)
    print("sizes", CVImageSize(CGSize(width: 1.9, height: 2.2)), CVImageSize(CGSize(width: 1.9, height: 2.2), rounded: .up), CGSize(CVImageSize(width: 3, height: 4)))
    let stamp = CVTimeStamp(videoTime: CVTime(timeValue: 5, timeScale: 60), rateScaler: 2,
                            smpteTime: CVSMPTETime(subframes: 1, subframeDivisor: 2, counter: 3, type: .type30, hours: 4, minutes: 5, seconds: 6, frames: 7), topField: true)
    print("stamp", stamp.videoTime, stamp.videoTimeScale, stamp.rateScalar, stamp.flagOptions.rawValue, stamp.smpteTime.typeOptions.rawValue, stamp.smpteTime.flagOptions.rawValue, stamp.smpteTime.frames)
    print("times", CVTime.zero.timeScale, CVTime.indefinite.flagOptions == .isIndefinite)
}

@main
struct CoreVideoOverlayTest {
    static func main() throws {
        var image = Dl_info()
        dladdr(unsafeBitCast(CVReadOnlyPixelBuffer.self as Any.Type, to: UnsafeRawPointer.self), &image)
        print("CoreVideo in Swift:", image.dli_fname.map { String(cString: $0) } ?? "?")
        attributes()
        try buffers()
        try pools()
        try formats()
        errorsAndTimes()
    }
}
