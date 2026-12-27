// SPDX-License-Identifier: MIT OR Apache-2.0
//
// Images, colours and attributed text on the pasteboard and in drags, to Apple's interface: images
// as PNG and JPEG, colours as AppKit's pasteboard colours, attributed text as RTFD and RTF.

public import CoreTransferable
public import Foundation
import AppKit
import UIFoundation_Private
@_spi(ForOpenSwiftUIOnly)
public import SwiftUICore
import UniformTypeIdentifiers

private struct TransferError: Error {}

@available(OpenSwiftUI_v4_0, *)
extension Image: Transferable {
    @MainActor
    private func bitmap(_ type: NSBitmapImageRep.FileType) throws -> Data {
        let renderer = ImageRenderer(content: self)
        guard let image = renderer.cgImage, let data = NSBitmapImageRep(cgImage: image).representation(using: type, properties: [:])
        else { throw TransferError() }
        return data
    }

    private static func image(_ data: Data) throws -> Image {
        guard let image = NSImage(data: data) else { throw TransferError() }
        return Image(nsImage: image)
    }

    public static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(contentType: .png) { image in try await image.bitmap(.png) } importing: { try image($0) }
        DataRepresentation(contentType: .jpeg) { image in try await image.bitmap(.jpeg) } importing: { try image($0) }
    }
}

@available(OpenSwiftUI_v4_0, *)
extension Color: Transferable {
    public static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(contentType: UTType(importedAs: "com.apple.cocoa.pasteboard.color")) { color in
            guard let data = NSColor(color).pasteboardPropertyList(forType: .color) as? Data else { throw TransferError() }
            return data
        } importing: { data in
            guard let color = NSColor(pasteboardPropertyList: data, ofType: .color) else { throw TransferError() }
            return Color(nsColor: color)
        }
    }
}

@available(OpenSwiftUI_v7_0, *)
extension AttributedTextFormatting {
    /// Attributed text on the pasteboard, with the fonts and colours it has in an environment.
    public struct Transferable: CoreTransferable.Transferable, Sendable {
        /// The text as it was given, or as another program wrote it.
        fileprivate enum Storage: @unchecked Sendable {
            case semantic(AttributedString, EnvironmentValues)
            case platform(NSAttributedString)
        }

        fileprivate var storage: Storage

        public init(text: AttributedString, in environment: EnvironmentValues) { storage = .semantic(text, environment) }

        fileprivate init(_ text: NSAttributedString?) throws {
            guard let text else { throw TransferError() }
            storage = .platform(text)
        }

        fileprivate var platform: NSAttributedString {
            switch storage {
            case let .semantic(text, environment): _finchPlatformText(text, in: environment)
            case let .platform(text): text
            }
        }

        public static var transferRepresentation: some TransferRepresentation {
            DataRepresentation(contentType: .rtfd) { text in
                let platform = text.platform
                guard let data = platform.rtfd(from: NSRange(location: 0, length: platform.length), documentAttributes: [:])
                else { throw TransferError() }
                return data
            } importing: { try Transferable(NSAttributedString(rtfd: $0, documentAttributes: nil)) }
            DataRepresentation(contentType: .rtf) { text in
                let platform = text.platform
                guard let data = platform.rtf(from: NSRange(location: 0, length: platform.length), documentAttributes: [:])
                else { throw TransferError() }
                return data
            } importing: { try Transferable(NSAttributedString(rtf: $0, documentAttributes: nil)) }
        }
    }
}

@available(OpenSwiftUI_v7_0, *)
extension AttributedString {
    /// The transferred text, with SwiftUI's attributes for AppKit's.
    public init(transferable: AttributedTextFormatting.Transferable, in environment: EnvironmentValues) throws {
        let platform: NSAttributedString
        switch transferable.storage {
        case let .semantic(text, _): self = text; return
        case let .platform(text): platform = text
        }
        self.init()
        platform.enumerateAttributes(in: NSRange(location: 0, length: platform.length)) { attributes, range, _ in
            var run = AttributedString((platform.string as NSString).substring(with: range))
            func color(_ key: NSAttributedString.Key) -> Color? { (attributes[key] as? NSColor).map { Color(nsColor: $0) } }
            func line(_ key: NSAttributedString.Key, _ colorKey: NSAttributedString.Key) -> Text.LineStyle? {
                guard let value = attributes[key] as? Int, value != 0,
                      var style = Text.LineStyle(_nsUnderlineStyle: NSUnderlineStyle(rawValue: value)) else { return nil }
                style.color = color(colorKey)
                return style
            }
            run.swiftUI.font = (attributes[.font] as? NSFont).map { Font($0 as CTFont) }
            run.swiftUI.foregroundColor = color(.foregroundColor)
            run.swiftUI.backgroundColor = color(.backgroundColor)
            run.swiftUI.underlineStyle = line(.underlineStyle, .underlineColor)
            run.swiftUI.strikethroughStyle = line(.strikethroughStyle, .strikethroughColor)
            run.swiftUI.kern = (attributes[.kern] as? CGFloat).flatMap { $0 == 0 ? nil : $0 }
            run.swiftUI.baselineOffset = (attributes[.baselineOffset] as? CGFloat).flatMap { $0 == 0 ? nil : $0 }
            run.link = attributes[.link] as? URL ?? (attributes[.link] as? String).flatMap { URL(string: $0) }
            if #available(macOS 26.0, *), let paragraph = attributes[.paragraphStyle] as? NSParagraphStyle {
                run.swiftUI.alignment = switch paragraph.alignment {
                case .center: .center
                case .right: .right
                case .left: .left
                default: nil
                }
            }
            append(run)
        }
    }
}
