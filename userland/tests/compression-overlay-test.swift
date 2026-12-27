// SPDX-License-Identifier: MIT OR Apache-2.0
// Compression's Swift overlay: the algorithms, and filters fed and drained in pieces.
import Compression
import Foundation

func attempt<T>(_ body: () throws -> T) -> String {
    do { return "\(try body())" } catch { return "threw \(error)" }
}

func roundTrip(_ algorithm: Algorithm, _ input: Data, piece: Int, capacity: Int) -> String {
    attempt {
        var packed = Data()
        var ends = 0
        let output = try OutputFilter(.compress, using: algorithm, bufferCapacity: capacity) {
            if let data = $0 { packed.append(data) } else { ends += 1 }
        }
        for start in stride(from: 0, to: input.count, by: piece) { try output.write(input[start..<min(start + piece, input.count)]) }
        try output.finalize()
        try output.finalize()
        let late = attempt { try output.write(Data([1])) }
        var position = 0
        let source = try InputFilter<Data>(.decompress, using: algorithm, bufferCapacity: capacity) { length in
            defer { position = min(position + length, packed.count) }
            return packed[position..<min(position + length, packed.count)]
        }
        var unpacked = Data()
        var reads = 0
        while let data = try source.readData(ofLength: piece) {
            unpacked.append(data)
            reads += 1
            if reads > 100_000 { break }
        }
        var written = Data()
        let back = try OutputFilter(.decompress, using: algorithm) { if let data = $0 { written.append(data) } }
        try back.write(packed)
        try back.finalize()
        return "smaller \(packed.count < input.count) ends \(ends) late \(late) same \(unpacked == input) \(written == input)"
    }
}

@main struct CompressionOverlayTest {
    static func main() {
        var image = Dl_info()
        dladdr(unsafeBitCast(FilterError.self as Any.Type, to: UnsafeRawPointer.self), &image)
        print("image", String(cString: image.dli_fname))
        print(
            "algorithms", Algorithm.allCases, Algorithm.allCases.map(\.rawValue.rawValue), Algorithm(rawValue: COMPRESSION_BROTLI) as Any,
            Algorithm(rawValue: compression_algorithm(1)) as Any)
        print(
            "operations", FilterOperation.compress.rawValue.rawValue, FilterOperation.decompress.rawValue.rawValue,
            FilterOperation(rawValue: COMPRESSION_STREAM_DECODE) as Any)
        let text = Data((0..<40_000).map { UInt8(97 + $0 / 7 % 13) })
        // (Not LZBitmap, which Finch's libcompression lacks.)
        for algorithm in Algorithm.allCases where algorithm != .lzbitmap {
            for (piece, capacity) in [(40_000, 65536), (1000, 512), (77, 4096)] {
                print(algorithm, piece, capacity, roundTrip(algorithm, text, piece: piece, capacity: capacity))
            }
            print(algorithm, "nothing", roundTrip(algorithm, Data(), piece: 10, capacity: 64).replacingOccurrences(of: "smaller false ", with: ""))
            print(
                algorithm, "garbage",
                attempt { () -> String in
                    let filter = try OutputFilter(.decompress, using: algorithm) { _ in }
                    try filter.write(Data([1, 2, 3, 4, 5, 6, 7, 8, 9]))
                    return "taken"
                })
        }
        print("errors", FilterError.invalidData == .invalidData, FilterError.invalidState)
    }
}
