// SPDX-License-Identifier: MIT OR Apache-2.0
// Quick Look's preview replies with closures that throw.
@_exported import QuickLookUI
import CoreGraphics
import Foundation
import PDFKit
import UniformTypeIdentifiers

/// What a throwing closure makes, or nil with its error where Objective-C looks for it.
private func made<T>(_ error: NSErrorPointer, _ body: () throws -> T) -> T? {
    do { return try body() } catch let thrown {
        error?.pointee = thrown as NSError
        return nil
    }
}

extension QLPreviewReply {
    public var stringEncoding: String.Encoding {
        get { String.Encoding(rawValue: __stringEncoding) }
        set(newEncoding) { __stringEncoding = newEncoding.rawValue }
    }

    public convenience init(contextSize: CGSize, isBitmap: Bool, drawUsing closure: @escaping (CGContext, QLPreviewReply) throws -> Void) {
        self.init(__contextSize: contextSize, isBitmap: isBitmap) { context, reply, error in made(error) { try closure(context, reply) } != nil }
    }

    public convenience init(forPDFWithPageSize defaultPageSize: CGSize, createDocumentUsing closure: @escaping (QLPreviewReply) throws -> PDFDocument)
    {
        self.init(__forPDFWithPageSize: defaultPageSize) { reply, error in made(error) { try closure(reply) } }
    }

    public convenience init(
        dataOfContentType contentType: UTType, contentSize: CGSize, createDataUsing closure: @escaping (QLPreviewReply) throws -> Data
    ) {
        self.init(__dataOfContentType: contentType, contentSize: contentSize) { reply, error in made(error) { try closure(reply) } }
    }
}
