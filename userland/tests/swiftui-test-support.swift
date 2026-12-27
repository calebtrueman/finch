// SPDX-License-Identifier: MIT OR Apache-2.0
// What the SwiftUI tests share: a view drawn by ImageRenderer, and its pixels compared with
// the ones measured from Apple's, in the .pixels file beside each test (--measure prints it).
import AppKit
import SwiftUI

func printImage() {
    setvbuf(stdout, nil, _IOLBF, 0)
    guard !measuring else { return }
    print("image: \(String(cString: class_getImageName(NSClassFromString("SwiftUI.AppDelegate") ?? NSObject.self) ?? _dyld_get_image_name(0)))")
}

struct Pixels {
    var width = 0, height = 0, data: [UInt8] = []

    @MainActor init<V: View>(_ view: V) {
        let renderer = ImageRenderer(content: view)
        renderer.scale = 1
        guard let image = renderer.cgImage else { return }
        width = image.width
        height = image.height
        data = [UInt8](repeating: 0, count: width * height * 4)
        let context = CGContext(data: &data, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    }

    subscript(x: Int, y: Int) -> [Int] {
        guard x < width, y < height else { return [-1, -1, -1, -1] }
        return (0..<4).map { Int(data[(y * width + x) * 4 + $0]) }
    }
}

/// A line's numbers.
func numbers(in line: String) -> [Double] {
    line.split { !"0123456789.-e".contains($0) }.compactMap { Double($0) }
}

let measuring = CommandLine.arguments.contains("--measure")
var tolerance = 6.0

/// Apple's measurements, by name: --measure's output, given as the argument.
let measured: [String: String] = {
    guard !measuring, let path = CommandLine.arguments.dropFirst().first,
          let text = try? String(contentsOfFile: path, encoding: .utf8) else { return [:] }
    return Dictionary(text.split(separator: "\n").compactMap { line in
        line.range(of: ": ").map { (String(line[..<$0.lowerBound]), String(line[$0.upperBound...])) }
    }, uniquingKeysWith: { $1 })
}()

/// Prints "ok" for values as Apple's within a tolerance, and the values themselves otherwise.
func compare(_ name: String, _ values: String, within tolerance: Double) {
    if measuring { return print("\(name): \(values)") }
    let got = numbers(in: values), expected = numbers(in: measured[name] ?? "")
    let close = got.count == expected.count && zip(got, expected).allSatisfy { abs($0 - $1) <= tolerance }
    print("\(name): \(close ? "ok" : "\(values), not \(measured[name] ?? "measured")")")
}

@MainActor func check<V: View>(_ name: String, _ view: V, _ points: [(Int, Int)], within tolerance: Double = tolerance) {
    let pixels = Pixels(view)
    compare(name, "\(pixels.width)x\(pixels.height) \(points.map { pixels[$0.0, $0.1] })", within: tolerance)
}
