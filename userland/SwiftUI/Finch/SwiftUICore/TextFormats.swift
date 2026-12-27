// SPDX-License-Identifier: MIT OR Apache-2.0
//
// Fonts resolved to their properties, line heights, writing directions and the coding of
// attributed strings' SwiftUI attributes, to Apple's interface.

import Accessibility
public import CoreText
public import Foundation
public import UIFoundation_Private

// MARK: - Resolved fonts

@available(OpenSwiftUI_v7_0, *)
@available(macOS 10.15, *)
@_originallyDefinedIn(module: "SwiftUI", macOS 15.0)
extension Font {
    /// A font in an environment, and what it is.
    public struct Resolved: Hashable, @unchecked Sendable {
        public let ctFont: CTFont
        public let isBold: Bool
        public let isItalic: Bool
        public let pointSize: CGFloat
        public let weight: Font.Weight
        public let width: Font.Width
        public let leading: Font.Leading
        public let isMonospaced: Bool
        public let isLowercaseSmallCaps: Bool
        public let isUppercaseSmallCaps: Bool

        public var isSmallCaps: Bool { isLowercaseSmallCaps }

        public static func == (lhs: Font.Resolved, rhs: Font.Resolved) -> Bool { CFEqual(lhs.ctFont, rhs.ctFont) }
        public func hash(into hasher: inout Hasher) { hasher.combine(CFHash(ctFont)) }
    }

    // the descriptor is preferred inside the module
    @_disfavoredOverload
    public func resolve(in context: Font.Context) -> Font.Resolved {
        let descriptor: CTFontDescriptor = resolve(in: context)
        let resolvedTraits = resolveTraits(in: context)
        let font = CTFontCreateWithFontDescriptor(descriptor, 0, nil)
        let traits = CTFontGetSymbolicTraits(font)
        let asked = CTFontDescriptorGetSymbolicTraits(descriptor)
        let features = CTFontDescriptorCopyAttribute(descriptor, kCTFontFeatureSettingsAttribute) as? [[String: Any]] ?? []
        func has(_ type: Int, _ selector: Int) -> Bool {
            features.contains {
                ($0[kCTFontFeatureTypeIdentifierKey as String] as? Int) == type && ($0[kCTFontFeatureSelectorIdentifierKey as String] as? Int) == selector
            }
        }
        let design = (CTFontDescriptorCopyAttribute(descriptor, kCTFontTraitsAttribute) as? [String: Any])?[kCTFontUIFontDesignTrait as String] as? String
        // (the medium face of the smallest captions says it's regular, as Apple's)
        let weight = Float(resolvedTraits.weight == Font.Weight.medium.value && _finchIsPlainCaption ? 0 : resolvedTraits.weight)
        return Font.Resolved(
            ctFont: font,
            isBold: weight >= 0.3 || asked.contains(.boldTrait) || (traits.contains(.boldTrait) && !_finchIsPlainCaption),
            isItalic: traits.contains(.italicTrait) || asked.contains(.italicTrait),
            pointSize: CTFontGetSize(font),
            weight: Font.Weight(value: CGFloat(weight)),
            width: Font.Width(resolvedTraits.width ?? 0),
            leading: traits.contains(.init(rawValue: 1 << 15)) || asked.contains(.init(rawValue: 1 << 15)) ? .tight
                : traits.contains(.init(rawValue: 1 << 16)) || asked.contains(.init(rawValue: 1 << 16)) ? .loose : .standard,
            isMonospaced: traits.contains(.monoSpaceTrait) || asked.contains(.monoSpaceTrait)
                || design == kCTFontUIFontDesignMonospaced as String,
            isLowercaseSmallCaps: has(kLowerCaseType, kLowerCaseSmallCapsSelector),
            // (as Apple's: small capitals for lowercase letters count as both, for uppercase as none)
            isUppercaseSmallCaps: has(kLowerCaseType, kLowerCaseSmallCapsSelector))
    }
}


// MARK: - Line height, direction and alignment

@available(OpenSwiftUI_v7_0, *)
@available(macOS 10.15, *)
@_originallyDefinedIn(module: "SwiftUI", macOS 15.0)
extension Text {
    /// What a paragraph's direction comes from: its text, or the layout around.
    public struct WritingDirectionStrategy: Hashable, Sendable {
        enum Storage: Hashable { case layoutBased, contentBased }
        var storage: Storage?

        public static let layoutBased = WritingDirectionStrategy(storage: .layoutBased)
        public static let contentBased = WritingDirectionStrategy(storage: .contentBased)
        public static let `default` = WritingDirectionStrategy(storage: nil)
    }

    /// Which side a paragraph's leading side is: the layout's, or its own direction's.
    public struct AlignmentStrategy: Hashable, Sendable {
        enum Storage: Hashable { case layoutBased, writingDirectionBased }
        var storage: Storage?

        public static let layoutBased = AlignmentStrategy(storage: .layoutBased)
        public static let writingDirectionBased = AlignmentStrategy(storage: .writingDirectionBased)
        public static let `default` = AlignmentStrategy(storage: nil)
    }
}

private struct WritingDirectionStrategyKey: EnvironmentKey {
    static var defaultValue: Text.WritingDirectionStrategy { .default }
}

private struct TextAlignmentStrategyKey: EnvironmentKey {
    static var defaultValue: Text.AlignmentStrategy { .default }
}

@available(macOS 26.0, *)
private struct LineHeightKey: EnvironmentKey {
    static var defaultValue: AttributedString.LineHeight? { nil }
}

extension EnvironmentValues {
    var _finchWritingDirectionStrategy: Text.WritingDirectionStrategy {
        get { self[WritingDirectionStrategyKey.self] }
        set { self[WritingDirectionStrategyKey.self] = newValue }
    }

    var _finchTextAlignmentStrategy: Text.AlignmentStrategy {
        get { self[TextAlignmentStrategyKey.self] }
        set { self[TextAlignmentStrategyKey.self] = newValue }
    }
}

@available(OpenSwiftUI_v7_0, *)
@available(macOS 10.15, *)
@_originallyDefinedIn(module: "SwiftUI", macOS 15.0)
extension EnvironmentValues {
    @available(macOS 26.0, *)
    public var lineHeight: AttributedString.LineHeight? {
        get { self[LineHeightKey.self] }
        set { self[LineHeightKey.self] = newValue }
    }
}

@available(OpenSwiftUI_v7_0, *)
@available(macOS 10.15, *)
@_originallyDefinedIn(module: "SwiftUI", macOS 15.0)
extension View {
    @available(macOS 26.0, *)
    nonisolated public func lineHeight(_ lineHeight: AttributedString.LineHeight?) -> some View {
        environment(\.lineHeight, lineHeight)
    }

    nonisolated public func writingDirection(strategy: Text.WritingDirectionStrategy) -> some View {
        environment(\._finchWritingDirectionStrategy, strategy)
    }

    nonisolated public func multilineTextAlignment(strategy: Text.AlignmentStrategy) -> some View {
        environment(\._finchTextAlignmentStrategy, strategy)
    }
}

@available(macOS 26.0, *)
extension AttributedString.LineHeight {
    /// Sets a paragraph's line height for text of `pointSize`. CoreText doesn't publish what a line
    /// height is, but codes it: a name, with a number for those that have one.
    func _finchApply(to style: NSMutableParagraphStyle, pointSize: CGFloat) {
        let named: [(AttributedString.LineHeight, CGFloat)] = [(.normal, 1.2), (.tight, 1), (.loose, 1.5)]
        var height: CGFloat?
        if let (_, factor) = named.first(where: { $0.0 == self }) {
            height = pointSize * factor
        } else if self != .variable, let value = Self.number(in: self) {
            // told apart by making each kind anew with the number
            if self == .exact(points: value) {
                height = value
            } else if self == .leading(increase: value) {
                height = pointSize + value
            } else if self == .multiple(factor: value) {
                height = pointSize * value
            }
        }
        if let height {
            style.minimumLineHeight = height
            style.maximumLineHeight = height
        }
    }

    private static func number(in value: Any) -> CGFloat? {
        if let number = value as? CGFloat { return number }
        if let number = value as? Double { return CGFloat(number) }
        return Mirror(reflecting: value).children.lazy.compactMap { number(in: $0.value) }.first
    }
}

/// What the environment's newer text settings make of a paragraph's style.
func _finchAdjust(_ style: NSMutableParagraphStyle, environment: EnvironmentValues, pointSize: CGFloat?) {
    if #available(macOS 26.0, *), let lineHeight = environment.lineHeight, let pointSize {
        lineHeight._finchApply(to: style, pointSize: pointSize)
    }
    if environment._finchWritingDirectionStrategy.storage == .layoutBased {
        style.baseWritingDirection = environment.layoutDirection == .rightToLeft ? .rightToLeft : .leftToRight
    }
    if environment._finchTextAlignmentStrategy.storage == .writingDirectionBased, environment.multilineTextAlignment == .leading {
        style.horizontalAlignment = .natural
    }
}

// MARK: - Interpolation

@available(OpenSwiftUI_v2_0, *)
@available(macOS 10.15, *)
@_originallyDefinedIn(module: "SwiftUI", macOS 15.0)
extension LocalizedStringKey.StringInterpolation {
    /// A colour's name, as CoreGraphics describes it for accessibility.
    @_semantics("swiftui.localized.appendInterpolation_@_specifier")
    public mutating func appendInterpolation(accessibilityName color: Color) {
        appendInterpolation(AXNameFromColor(color.resolve(in: EnvironmentValues()).cgColor))
    }
}

// MARK: - Coding attributes

/// What a colour or font is made of. The providers are private to the files that make them.
private func _finchProviderFields(_ value: Any) -> [String: Any] {
    guard let box = Mirror(reflecting: value).children.first?.value else { return [:] }
    guard let provider = Mirror(reflecting: box).children.first?.value else { return [:] }
    return Dictionary(Mirror(reflecting: provider).children.map { ($0.label ?? "", $0.value) }) { a, _ in a }
}

/// A colour in an attributed string's code: a system colour by name, any other as its values.
private struct CodedColor: Codable {
    var color: Color

    private enum Keys: String, CodingKey { case tag, value }
    private static let system: [(String, SystemColorType)] = [
        ("red", .red), ("orange", .orange), ("yellow", .yellow), ("green", .green), ("teal", .teal), ("mint", .mint),
        ("cyan", .cyan), ("blue", .blue), ("indigo", .indigo), ("purple", .purple), ("pink", .pink), ("brown", .brown),
        ("gray", .gray), ("primary", .primary), ("secondary", .secondary), ("tertiary", .tertiary),
        ("quaternary", .quaternary), ("quinary", .quinary),
    ]

    init(_ color: Color) { self.color = color }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: Keys.self)
        var tag = container.nestedContainer(keyedBy: _FinchCodingKey.self, forKey: .tag)
        let fields = _finchProviderFields(color)
        if let type = color.provider.as(SystemColorType.self), let name = Self.system.first(where: { $0.1 == type })?.0 {
            _ = tag.nestedContainer(keyedBy: _FinchCodingKey.self, forKey: .init("system"))
            var value = container.nestedContainer(keyedBy: _FinchCodingKey.self, forKey: .value)
            _ = value.nestedContainer(keyedBy: _FinchCodingKey.self, forKey: .init(name))
        } else if color == .accentColor {
            _ = tag.nestedContainer(keyedBy: _FinchCodingKey.self, forKey: .init("accent"))
            _ = container.nestedContainer(keyedBy: _FinchCodingKey.self, forKey: .value)
        } else if let base = fields["base"] as? Color, let opacity = fields["opacity"] as? Double {
            _ = tag.nestedContainer(keyedBy: _FinchCodingKey.self, forKey: .init("opacity"))
            var value = container.nestedContainer(keyedBy: _FinchCodingKey.self, forKey: .value)
            try value.encode(CodedColor(base), forKey: .init("base"))
            try value.encode(opacity, forKey: .init("opacity"))
        } else {
            let resolved = color.resolve(in: EnvironmentValues())
            _ = tag.nestedContainer(keyedBy: _FinchCodingKey.self, forKey: .init("constant"))
            var value = container.nestedContainer(keyedBy: _FinchCodingKey.self, forKey: .value)
            try value.encode(resolved.linearRed, forKey: .init("red"))
            try value.encode(resolved.linearGreen, forKey: .init("green"))
            try value.encode(resolved.linearBlue, forKey: .init("blue"))
            try value.encode(resolved.opacity, forKey: .init("opacity"))
        }
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: Keys.self)
        let tag = try container.nestedContainer(keyedBy: _FinchCodingKey.self, forKey: .tag).allKeys.first?.stringValue
        let value = try container.nestedContainer(keyedBy: _FinchCodingKey.self, forKey: .value)
        switch tag {
        case "system":
            if let name = value.allKeys.first?.stringValue, let type = Self.system.first(where: { $0.0 == name })?.1 {
                color = Color(provider: type)
                return
            }
        case "constant":
            func component(_ name: String) throws -> Float { try value.decode(Float.self, forKey: .init(name)) }
            color = Color(Color.Resolved(linearRed: try component("red"), linearGreen: try component("green"),
                                         linearBlue: try component("blue"), opacity: try component("opacity")))
            return
        case "accent":
            color = .accentColor
            return
        case "opacity":
            color = try value.decode(CodedColor.self, forKey: .init("base")).color
                .opacity(try value.decode(Double.self, forKey: .init("opacity")))
            return
        default: break
        }
        throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Unknown color"))
    }
}

/// A line's style in code: AppKit's underline style and a colour.
private struct CodedLineStyle: Codable {
    var style: Int
    var color: CodedColor?

    init(_ line: Text.LineStyle) {
        style = line.nsUnderlineStyleValue
        color = line.color.map(CodedColor.init)
    }

    var line: Text.LineStyle {
        var line = Text.LineStyle(color: color?.color)
        line.nsUnderlineStyleValue = style
        return line
    }
}

/// A font in code. Finch codes the fonts of a text style or a system or named font of a size,
/// made bold or italic or not; others can't be.
private struct CodedFont: Codable {
    var font: Font

    private enum Keys: String, CodingKey { case tag, value }

    init(_ font: Font) { self.font = font }

    private static func isEmpty(_ value: KeyedDecodingContainer<_FinchCodingKey>, _ key: String) -> Bool {
        (try? value.nestedContainer(keyedBy: _FinchCodingKey.self, forKey: .init(key)).allKeys.isEmpty) ?? true
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: Keys.self)
        var tag = container.nestedContainer(keyedBy: _FinchCodingKey.self, forKey: .tag)
        if let style = Font.TextStyle.allCases.first(where: { Font.system($0) == font || Self.named($0) == font }) {
            _ = tag.nestedContainer(keyedBy: _FinchCodingKey.self, forKey: .init("style"))
            var value = container.nestedContainer(keyedBy: _FinchCodingKey.self, forKey: .value)
            try value.encode(style, forKey: .init("style"))
            _ = value.nestedContainer(keyedBy: _FinchCodingKey.self, forKey: .init("design"))
            _ = value.nestedContainer(keyedBy: _FinchCodingKey.self, forKey: .init("weight"))
            return
        }
        let parts = Self.parts(font)
        if let modifier = parts.modifier, let base = parts.base {
            var outer = tag.nestedContainer(keyedBy: _FinchCodingKey.self, forKey: .init("staticModifier"))
            var first = outer.nestedContainer(keyedBy: _FinchCodingKey.self, forKey: .init("_0"))
            var `do` = first.nestedContainer(keyedBy: _FinchCodingKey.self, forKey: .init("do"))
            var second = `do`.nestedContainer(keyedBy: _FinchCodingKey.self, forKey: .init("_0"))
            _ = second.nestedContainer(keyedBy: _FinchCodingKey.self, forKey: .init(modifier))
            try container.encode(CodedFont(base), forKey: .value)
            return
        }
        if let size = parts.size {
            _ = tag.nestedContainer(keyedBy: _FinchCodingKey.self, forKey: .init(parts.name == nil ? "system" : "named"))
            var value = container.nestedContainer(keyedBy: _FinchCodingKey.self, forKey: .value)
            try value.encode(size, forKey: .init("size"))
            if let name = parts.name {
                try value.encode(name, forKey: .init("name"))
                try value.encodeIfPresent(parts.style, forKey: .init("textStyle"))
            } else {
                _ = value.nestedContainer(keyedBy: _FinchCodingKey.self, forKey: .init("design"))
                var weight = value.nestedContainer(keyedBy: _FinchCodingKey.self, forKey: .init("weight"))
                try weight.encodeIfPresent(parts.weight?.value, forKey: .init("value"))
            }
            return
        }
        throw EncodingError.invalidValue(font, .init(codingPath: encoder.codingPath,
                                                     debugDescription: "Finch can't encode this font"))
    }

    private static func named(_ style: Font.TextStyle) -> Font {
        switch style {
        case .largeTitle: .largeTitle
        case .title: .title
        case .title2: .title2
        case .title3: .title3
        case .headline: .headline
        case .subheadline: .subheadline
        case .callout: .callout
        case .footnote: .footnote
        case .caption: .caption
        case .caption2: .caption2
        default: .body
        }
    }

    /// What a font is made of.
    private static func parts(_ font: Font) -> (name: String?, size: CGFloat?, style: Font.TextStyle?, weight: Font.Weight?,
                                                base: Font?, modifier: String?) {
        let fields = _finchProviderFields(font)
        if let base = fields["base"] as? Font {
            let modifier = base.bold() == font ? "bold" : base.italic() == font ? "italic" : nil
            return (nil, nil, nil, nil, base, modifier)
        }
        guard fields["style"] == nil else { return (nil, nil, nil, nil, nil, nil) }
        // a design is part of the font Finch wouldn't code
        if let design = fields["design"] as? Font.Design, design != .default { return (nil, nil, nil, nil, nil, nil) }
        return (fields["name"] as? String, fields["size"] as? CGFloat, fields["textStyle"] as? Font.TextStyle,
                fields["weight"] as? Font.Weight, nil, nil)
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: Keys.self)
        let tags = try container.nestedContainer(keyedBy: _FinchCodingKey.self, forKey: .tag)
        switch tags.allKeys.first?.stringValue {
        case "staticModifier":
            let base = try container.decode(CodedFont.self, forKey: .value).font
            let name = try tags.nestedContainer(keyedBy: _FinchCodingKey.self, forKey: .init("staticModifier"))
                .nestedContainer(keyedBy: _FinchCodingKey.self, forKey: .init("_0"))
                .nestedContainer(keyedBy: _FinchCodingKey.self, forKey: .init("do"))
                .nestedContainer(keyedBy: _FinchCodingKey.self, forKey: .init("_0")).allKeys.first?.stringValue
            switch name {
            case "bold": font = base.bold(); return
            case "italic": font = base.italic(); return
            case "monospaced": font = base.monospaced(); return
            case "monospacedDigit": font = base.monospacedDigit(); return
            default: break
            }
        case "style":
            let value = try container.nestedContainer(keyedBy: _FinchCodingKey.self, forKey: .value)
            if Self.isEmpty(value, "design"), Self.isEmpty(value, "weight") {
                font = Self.named(try value.decode(Font.TextStyle.self, forKey: .init("style")))
                return
            }
        case "system":
            let value = try container.nestedContainer(keyedBy: _FinchCodingKey.self, forKey: .value)
            if Self.isEmpty(value, "design") {
                let weight = try? value.nestedContainer(keyedBy: _FinchCodingKey.self, forKey: .init("weight"))
                    .decodeIfPresent(CGFloat.self, forKey: .init("value"))
                font = .system(size: try value.decode(CGFloat.self, forKey: .init("size")),
                               weight: weight.map { Font.Weight(value: $0) })
                return
            }
        case "named":
            let value = try container.nestedContainer(keyedBy: _FinchCodingKey.self, forKey: .value)
            let name = try value.decode(String.self, forKey: .init("name"))
            let size = try value.decode(CGFloat.self, forKey: .init("size"))
            if let style = try value.decodeIfPresent(Font.TextStyle.self, forKey: .init("textStyle")) {
                font = .custom(name, size: size, relativeTo: style)
            } else {
                font = .custom(name, fixedSize: size)
            }
            return
        default: break
        }
        throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Unknown font"))
    }
}

@available(OpenSwiftUI_v7_0, *)
@available(macOS 10.15, *)
@_originallyDefinedIn(module: "SwiftUI", macOS 15.0)
extension AttributeScopes.SwiftUIAttributes.FontAttribute: CodableAttributedStringKey {
    public static func decode(from decoder: any Decoder) throws -> Font { try CodedFont(from: decoder).font }
    public static func encode(_ value: Font, to encoder: any Encoder) throws { try CodedFont(value).encode(to: encoder) }
}

@available(OpenSwiftUI_v7_0, *)
@available(macOS 10.15, *)
@_originallyDefinedIn(module: "SwiftUI", macOS 15.0)
extension AttributeScopes.SwiftUIAttributes.ForegroundColorAttribute: CodableAttributedStringKey {
    public static func decode(from decoder: any Decoder) throws -> Value { try CodedColor(from: decoder).color }
    public static func encode(_ value: Value, to encoder: any Encoder) throws { try CodedColor(value).encode(to: encoder) }
}

@available(OpenSwiftUI_v7_0, *)
@available(macOS 10.15, *)
@_originallyDefinedIn(module: "SwiftUI", macOS 15.0)
extension AttributeScopes.SwiftUIAttributes.BackgroundColorAttribute: CodableAttributedStringKey {
    public static func decode(from decoder: any Decoder) throws -> Value { try CodedColor(from: decoder).color }
    public static func encode(_ value: Value, to encoder: any Encoder) throws { try CodedColor(value).encode(to: encoder) }
}

@available(OpenSwiftUI_v7_0, *)
@available(macOS 10.15, *)
@_originallyDefinedIn(module: "SwiftUI", macOS 15.0)
extension AttributeScopes.SwiftUIAttributes.StrikethroughStyleAttribute: CodableAttributedStringKey {
    public static func decode(from decoder: any Decoder) throws -> Value { try CodedLineStyle(from: decoder).line }
    public static func encode(_ value: Value, to encoder: any Encoder) throws { try CodedLineStyle(value).encode(to: encoder) }
}

@available(OpenSwiftUI_v7_0, *)
@available(macOS 10.15, *)
@_originallyDefinedIn(module: "SwiftUI", macOS 15.0)
extension AttributeScopes.SwiftUIAttributes.UnderlineStyleAttribute: CodableAttributedStringKey {
    public static func decode(from decoder: any Decoder) throws -> Value { try CodedLineStyle(from: decoder).line }
    public static func encode(_ value: Value, to encoder: any Encoder) throws { try CodedLineStyle(value).encode(to: encoder) }
}

// MARK: - CoreText's attributes in SwiftUI's scope

// (Computed: the scope is older than the attributes. Apps name them by key path, which reads nothing.)
@available(macOS 26.0, *)
extension AttributeScopes.SwiftUIAttributes {
    /// A property for accessing a paragraph's text alignment attribute.
    public var alignment: AttributeScopes.CoreTextAttributes.TextAlignmentAttribute { fatalError("attributes have no values") }

    /// A property for accessing a paragraph's line height attribute.
    public var lineHeight: AttributeScopes.CoreTextAttributes.LineHeightAttribute { fatalError("attributes have no values") }
}
