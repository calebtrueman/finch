// SPDX-License-Identifier: MIT OR Apache-2.0
// Images and colours named by Xcode's generated asset symbols, and the forms images,
// colours and sounds are sent and received in (Transferable).
import AppKit
import CoreTransferable
import DeveloperToolsSupport
import UniformTypeIdentifiers

// MARK: - Assets

/// The name and bundle a resource stands for, which its public interface doesn't tell.
private func nameAndBundle(of resource: Any) -> (name: String, bundle: Bundle) {
  var name: String?, bundle: Bundle?
  func look(_ value: Any, _ depth: Int) {
    for child in Mirror(reflecting: value).children {
      if child.label == "name" { name = name ?? child.value as? String }
      if child.label == "bundle" { bundle = bundle ?? child.value as? Bundle }
      if depth < 3 && (name == nil || bundle == nil) { look(child.value, depth + 1) }
    }
  }
  look(resource, 0)
  guard let name, let bundle else { fatalError("No asset is named by \(resource)") }
  return (name, bundle)
}

@available(macOS 14.0, *)
extension NSImage {
  convenience public init(resource: ImageResource) {
    let (name, bundle) = nameAndBundle(of: resource)
    guard let found = bundle.image(forResource: name) else { fatalError("No image named \(name) in \(bundle)") }
    self.init(size: found.size)
    addRepresentations(found.representations)
    isTemplate = found.isTemplate
    capInsets = found.capInsets
    resizingMode = found.resizingMode
    alignmentRect = found.alignmentRect
    accessibilityDescription = found.accessibilityDescription
  }
}

@available(macOS 14.0, *)
extension NSColor {
  convenience public init(resource: ColorResource) {
    let (name, bundle) = nameAndBundle(of: resource)
    self.init(assetNamed: name, bundle: bundle)
  }

  private convenience init!(assetNamed name: String, bundle: Bundle) { self.init(named: name, bundle: bundle) }
}

// MARK: - Transferring

private struct UnreadableContent : Error {}

@available(macOS 14.0, *)
extension NSImage : Transferable {
  public static var transferRepresentation: some TransferRepresentation {
    DataRepresentation(exportedContentType: .pdf) { image in
      guard let rep = image.representations.lazy.compactMap({ $0 as? NSPDFImageRep }).first else { throw UnreadableContent() }
      return rep.pdfRepresentation
    }
    .exportingCondition { image in image.representations.contains { $0 is NSPDFImageRep } }
    DataRepresentation(exportedContentType: .tiff) { image in
      guard let data = image.tiffRepresentation else { throw UnreadableContent() }
      return data
    }
    DataRepresentation(exportedContentType: .png) { image in
      guard let rep = image.representations.lazy.compactMap({ $0 as? NSBitmapImageRep }).first,
            let data = rep.representation(using: .png, properties: [:]) else { throw UnreadableContent() }
      return data
    }
    .exportingCondition { image in image.representations.contains { $0 is NSBitmapImageRep } }
    DataRepresentation(importedContentType: .image) { data in
      guard let image = Self(data: data) else { throw UnreadableContent() }
      return image
    }
  }
}

@available(macOS 14.0, *)
extension NSColor : Transferable {
  public static var transferRepresentation: some TransferRepresentation {
    DataRepresentation(contentType: UTType(importedAs: NSPasteboard.PasteboardType.color.rawValue)) { color in
      try NSKeyedArchiver.archivedData(withRootObject: color, requiringSecureCoding: true)
    } importing: { data in
      guard let color = try NSKeyedUnarchiver.unarchivedObject(ofClass: Self.self, from: data) else { throw UnreadableContent() }
      return color
    }
  }
}

/// (sent as an archive, received as the audio itself, as Apple's)
@available(macOS 14.0, *)
extension NSSound : Transferable {
  public static var transferRepresentation: some TransferRepresentation {
    DataRepresentation(contentType: .audio) { sound in
      try NSKeyedArchiver.archivedData(withRootObject: sound, requiringSecureCoding: true)
    } importing: { data in
      guard let sound = Self(data: data) else { throw UnreadableContent() }
      return sound
    }
  }
}

// MARK: - Previews

/// What a preview shows: made when something asks for it (DeveloperToolsSupport.swift keeps it).
private struct _PreviewContent : @unchecked Sendable {
  let make: @MainActor () -> NSObject
}

// Preview's own initializer for the frameworks that make previews.
@_silgen_name("$s21DeveloperToolsSupport7PreviewV4name7contentACSSSg_s8Sendable_pSgtcfC")
private func _makePreview(_ name: __owned String?, _ content: __owned (any Sendable)?) -> Preview

@available(macOS 14.0, *)
extension Preview {
  @MainActor public init(_ name: String? = nil, traits: PreviewTrait<Preview.ViewTraits>..., body: @escaping @MainActor () -> NSView) {
    self = _makePreview(name, _PreviewContent(make: { body() }))
  }

  @MainActor public init(_ name: String? = nil, traits: PreviewTrait<Preview.ViewTraits>..., body: @escaping @MainActor () -> NSViewController) {
    self = _makePreview(name, _PreviewContent(make: { body() }))
  }
}
