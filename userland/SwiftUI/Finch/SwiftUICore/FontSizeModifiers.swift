// SPDX-License-Identifier: MIT OR Apache-2.0
//
// Size modifiers keep the selected font and adjust only its resolved point size.

public import CoreFoundation
import CoreText
import Foundation

private enum _FinchFontSizeChange: Hashable {
    case fixed(CGFloat)
    case scaled(CGFloat)
}

private struct _FinchFontSizeProvider: FontProvider {
    var base: Font
    var change: _FinchFontSizeChange

    func resolve(in context: Font.Context) -> CTFontDescriptor {
        let descriptor = base.resolve(in: context)
        let traits = base.resolveTraits(in: context)
        let size: CGFloat
        switch change {
        case let .fixed(value):
            size = value
        case let .scaled(factor):
            size = traits.pointSize * factor
        }
        let attributes = [kCTFontSizeAttribute: size] as CFDictionary
        return CTFontDescriptorCreateCopyWithAttributes(descriptor, attributes)
    }

    func resolveTraits(in context: Font.Context) -> Font.ResolvedTraits {
        var traits = base.resolveTraits(in: context)
        switch change {
        case let .fixed(value):
            traits.pointSize = value
        case let .scaled(factor):
            traits.pointSize *= factor
        }
        return traits
    }
}

extension Font {
    /// What a property of the font's provider, or of one it was made from, is.
    private func _finchProperty<T>(_ name: String, as type: T.Type) -> T? {
        guard let box = Mirror(reflecting: self).children.first?.value,
              let provider = Mirror(reflecting: box).children.first?.value else { return nil }
        let children = Mirror(reflecting: provider).children
        if let value = children.first(where: { $0.label == name })?.value as? T { return value }
        return (children.first { $0.label == "base" }?.value as? Font)?._finchProperty(name, as: type)
    }

    var _finchIsPlainCaption: Bool {
        _finchProperty("style", as: Font.TextStyle.self) == .caption2 && _finchProperty("weight", as: Font.Weight?.self) == Font.Weight?.none
    }

    /// The weight bold makes it: the smaller text styles are semibold, as Apple's emphasized ones.
    var _finchBoldWeight: CGFloat {
        switch _finchProperty("style", as: Font.TextStyle.self) {
        case .body, .callout, .subheadline, .footnote, .caption, .caption2: Font.Weight.semibold.value
        default: Font.Weight.bold.value
        }
    }
}

/// A font without a modifier, as the modifier turned off makes it: whichever was last put on
/// goes, the weight of a style that is bold itself stays.
private struct _FinchFontRemoving {
    var modifier: (Font) -> Font

    func callAsFunction(_ font: Font) -> Font {
        guard let box = Mirror(reflecting: font).children.first?.value,
              let provider = Mirror(reflecting: box).children.first?.value,
              let base = Mirror(reflecting: provider).children.first(where: { $0.label == "base" })?.value as? Font
        else { return font }
        return modifier(base) == font ? base : font
    }
}

@available(OpenSwiftUI_v7_0, *)
extension Font {
    public func italic(_ isActive: Bool) -> Font { isActive ? italic() : _FinchFontRemoving { $0.italic() }(self) }
    public func smallCaps(_ isActive: Bool) -> Font { isActive ? smallCaps() : _FinchFontRemoving { $0.smallCaps() }(self) }
    public func lowercaseSmallCaps(_ isActive: Bool) -> Font {
        isActive ? lowercaseSmallCaps() : _FinchFontRemoving { $0.lowercaseSmallCaps() }(self)
    }
    public func uppercaseSmallCaps(_ isActive: Bool) -> Font {
        isActive ? uppercaseSmallCaps() : _FinchFontRemoving { $0.uppercaseSmallCaps() }(self)
    }
    public func bold(_ isActive: Bool) -> Font { isActive ? bold() : _FinchFontRemoving { $0.bold() }(self) }
    public func monospaced(_ isActive: Bool) -> Font { isActive ? monospaced() : _FinchFontRemoving { $0.monospaced() }(self) }

    public func pointSize(_ size: CGFloat) -> Font {
        Font(provider: _FinchFontSizeProvider(base: self, change: .fixed(size)))
    }

    public func scaled(by factor: CGFloat) -> Font {
        Font(provider: _FinchFontSizeProvider(base: self, change: .scaled(factor)))
    }
}

@available(OpenSwiftUI_v7_0, *)
@available(macOS 10.15, *)
@_originallyDefinedIn(module: "SwiftUI", macOS 15.0)
extension Font {
    /// The font text has without one of its own.
    public static var `default`: Font { .body }
}
