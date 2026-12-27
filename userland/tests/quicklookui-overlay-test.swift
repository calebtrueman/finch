// SPDX-License-Identifier: MIT OR Apache-2.0
// Quick Look's preview replies: what each kind keeps, and the closures that make their
// contents, called as Quick Look calls them.
import CoreGraphics
import Foundation
import PDFKit
import Quartz
import QuickLookUI
import UniformTypeIdentifiers

struct Refused: Error {}

typealias DataBlock = @convention(block) (QLPreviewReply, UnsafeMutablePointer<NSError?>?) -> NSData?
typealias DocumentBlock = @convention(block) (QLPreviewReply, UnsafeMutablePointer<NSError?>?) -> PDFDocument?
typealias DrawingBlock = @convention(block) (CGContext, QLPreviewReply, UnsafeMutablePointer<NSError?>?) -> Bool

func block<T>(_ reply: QLPreviewReply, _ name: String, _ type: T.Type) -> T { unsafeBitCast(reply.value(forKey: name) as AnyObject, to: type) }

func describe(_ name: String, _ reply: QLPreviewReply) {
    print(
        name, reply.value(forKey: "contentSize") as Any, (reply.value(forKey: "contentType") as? UTType)?.identifier as Any, reply.title as Any,
        reply.stringEncoding == .utf8, reply.attachments.count)
}

@main struct QuickLookUIOverlayTest {
    static func main() {
        let data = QLPreviewReply(dataOfContentType: .plainText, contentSize: CGSize(width: 30, height: 40)) { reply in
            reply.title = "Made"
            reply.stringEncoding = .isoLatin1
            return Data("contents".utf8)
        }
        describe("data", data)
        var error: NSError?
        print(
            block(data, "dataCreationBlock", DataBlock.self)(data, &error)?.length as Any, data.title as Any, data.stringEncoding == .isoLatin1,
            error == nil)
        data.attachments = ["a": QLPreviewReplyAttachment(data: Data([1, 2]), contentType: .png)]
        print(data.attachments["a"]!.data.count, data.attachments["a"]!.contentType.identifier)

        let refusing = QLPreviewReply(dataOfContentType: .html, contentSize: .zero) { _ in throw Refused() }
        print(block(refusing, "dataCreationBlock", DataBlock.self)(refusing, &error) == nil, error as? Refused != nil)

        error = nil
        let document = QLPreviewReply(forPDFWithPageSize: CGSize(width: 100, height: 200)) { _ in PDFDocument() }
        describe("document", document)
        print(block(document, "documentCreationBlock", DocumentBlock.self)(document, &error)?.pageCount as Any)

        let context = CGContext(
            data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let drawing = QLPreviewReply(contextSize: CGSize(width: 4, height: 4), isBitmap: true) { context, _ in
            if context.width != 4 { throw Refused() }
        }
        describe("drawing", drawing)
        print(block(drawing, "drawInContextBlock", DrawingBlock.self)(context, drawing, &error), error == nil)
        describe("file", QLPreviewReply(fileURL: URL(fileURLWithPath: "/tmp/finch.png")))
    }
}
