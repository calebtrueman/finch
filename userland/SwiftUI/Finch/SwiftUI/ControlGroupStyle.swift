// SPDX-License-Identifier: MIT OR Apache-2.0
//
// Control group styles choose how related controls are shown together.

import SwiftUICore
import AppKit

@available(OpenSwiftUI_v3_0, *)
@MainActor
@preconcurrency
public protocol ControlGroupStyle {
    associatedtype Body: View
    @ViewBuilder func makeBody(configuration: Configuration) -> Body
    typealias Configuration = ControlGroupStyleConfiguration
}

@available(OpenSwiftUI_v3_0, *)
struct _FinchAnyControlGroupStyle {
    var makeBody: (ControlGroupStyleConfiguration) -> AnyView

    init<S: ControlGroupStyle>(_ style: S) {
        makeBody = { AnyView(style.makeBody(configuration: $0)) }
    }
}

@available(OpenSwiftUI_v3_0, *)
private struct _FinchControlGroupStylesKey: EnvironmentKey {
    static let defaultValue = [_FinchAnyControlGroupStyle(AutomaticControlGroupStyle())]
}

@available(OpenSwiftUI_v3_0, *)
extension EnvironmentValues {
    var _finchControlGroupStyles: [_FinchAnyControlGroupStyle] {
        get { self[_FinchControlGroupStylesKey.self] }
        set { self[_FinchControlGroupStylesKey.self] = newValue }
    }
}

@available(OpenSwiftUI_v3_0, *)
extension View {
    nonisolated public func controlGroupStyle<S>(_ style: S) -> some View where S: ControlGroupStyle {
        transformEnvironment(\._finchControlGroupStyles) {
            $0.append(_FinchAnyControlGroupStyle(style))
        }
    }
}

// MARK: - Segments

/// The measures of a control group's segments, by its control size, as Apple's.
struct _FinchSegmentMetrics {
    var height: CGFloat, text: CGFloat, image: CGFloat, radius: CGFloat

    init(_ size: ControlSize) {
        (height, text, image, radius) = switch size {
        case .mini: (16, 7, 1, 4)
        case .small: (20, 9, 3, 5)
        case .large: (28, 12, 6, 7)
        case .extraLarge: (36, 16, 10, 9)
        default: (24, 10, 4, 6)
        }
    }
}

/// Where a view that makes a whole segment of a control group says so.
private enum _FinchSegmentGuide: AlignmentID {
    static func defaultValue(in context: ViewDimensions) -> CGFloat { 0 }
    static let guide = HorizontalAlignment(_FinchSegmentGuide.self)
}

private enum _FinchSelectedSegmentGuide: AlignmentID {
    static func defaultValue(in context: ViewDimensions) -> CGFloat { 0 }
    static let guide = HorizontalAlignment(_FinchSelectedSegmentGuide.self)
}

/// A segment around its content: text has more room beside it than anything else, which is at least
/// as wide as the segment is high.
private struct _FinchSegment: Layout {
    var size: ControlSize
    var isSelected = false
    /// More room after it, for a menu's arrow.
    var trailing: CGFloat = 0

    private func isSegment(_ view: LayoutSubview) -> Bool {
        view.dimensions(in: .unspecified)[explicit: _FinchSegmentGuide.guide] != nil
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let metrics = _FinchSegmentMetrics(size)
        guard let view = subviews.first else { return CGSize(width: metrics.height, height: metrics.height) }
        let own = view.dimensions(in: .unspecified)
        let width = isSegment(view) ? own.width : own[explicit: .leadingText] != nil ? ceil(own.width) + 2 * metrics.text
            : max(metrics.height, own.width + 2 * metrics.image)
        return CGSize(width: max(width + trailing, proposal.width.map { $0 == .infinity ? 0 : $0 } ?? 0), height: metrics.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let view = subviews.first else { return }
        let size = ProposedViewSize(bounds.size)
        view.place(at: CGPoint(x: bounds.midX - trailing / 2, y: bounds.midY), anchor: .center,
                   proposal: isSegment(view) ? size : .unspecified)
    }

    func explicitAlignment(of guide: HorizontalAlignment, in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews,
                           cache: inout ()) -> CGFloat? {
        if guide == _FinchSegmentGuide.guide { return 0 }
        guard guide == _FinchSelectedSegmentGuide.guide else { return nil }
        return isSelected ? 0 : subviews.first?.dimensions(in: .unspecified)[explicit: guide]
    }
}

/// The segments beside each other, with lines between them, but none beside one that is on.
private struct _FinchSegmentRow: Layout {
    /// Whether all are as wide as the widest.
    var isEven: Bool
    var isFlexible: Bool

    struct IsLine: LayoutValueKey {
        static let defaultValue = false
    }

    private func widths(_ proposal: CGFloat?, _ segments: [LayoutSubview]) -> [CGFloat] {
        var widths = segments.map { $0.sizeThatFits(.unspecified).width }
        if isEven, let widest = widths.max() { widths = widths.map { _ in widest } }
        let total = widths.reduce(0, +) + CGFloat(max(0, widths.count - 1))
        if isFlexible, let proposal, proposal.isFinite, proposal > total, !widths.isEmpty {
            widths = widths.map { $0 + (proposal - total) / CGFloat(widths.count) }
        }
        return widths
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let segments = subviews.filter { !$0[IsLine.self] }, widths = widths(proposal.width, segments)
        return CGSize(width: widths.reduce(0, +) + CGFloat(max(0, widths.count - 1)),
                      height: segments.first?.sizeThatFits(.unspecified).height ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let segments = subviews.filter { !$0[IsLine.self] }, lines = subviews.filter { $0[IsLine.self] }
        let widths = widths(bounds.width, segments), count = widths.count
        let isOn = segments.map { $0.dimensions(in: .unspecified)[explicit: _FinchSelectedSegmentGuide.guide] != nil }
        var x = bounds.minX
        for index in 0..<count {
            segments[index].place(at: CGPoint(x: x, y: bounds.minY), proposal: ProposedViewSize(width: widths[index], height: bounds.height))
            x += widths[index]
            if index < count - 1, index < lines.count {
                let height = isOn[index] || isOn[index + 1] ? 0 : bounds.height * 0.6
                lines[index].place(at: CGPoint(x: x, y: bounds.midY - height / 2), proposal: ProposedViewSize(width: 1, height: height))
            }
            x += 1
        }
    }
}

private struct _FinchSegmentsRoot: _VariadicView_UnaryViewRoot {
    var isEven: Bool

    func body(children: _VariadicView.Children) -> some View {
        _FinchSegments(children: children, isEven: isEven)
    }
}

private struct _FinchSegments: View {
    var children: _VariadicView.Children
    var isEven: Bool
    @Environment(\.controlSize) private var controlSize
    @Environment(\.buttonSizing) private var sizing

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: _FinchSegmentMetrics(controlSize).radius, style: .continuous)
        _FinchSegmentRow(isEven: isEven, isFlexible: sizing.isFlexible) {
            ForEach(children) { child in
                // (what isn't a control is a segment that does nothing)
                _FinchSegment(size: controlSize) { child }.foregroundStyle(Color(nsColor: .disabledControlTextColor))
            }
            ForEach(0..<max(0, children.count - 1), id: \.self) { _ in
                Color.primary.opacity(0.12).layoutValue(key: _FinchSegmentRow.IsLine.self, value: true)
            }
        }
        .background(shape.fill(Color.primary.opacity(0.08)))
        .fixedSize(horizontal: !sizing.isFlexible, vertical: true)
    }
}

/// The controls of a group as the segments of one control.
private struct _FinchSegmented<Content: View>: View {
    var isEven = false
    var content: Content

    var body: some View {
        _VariadicView.Tree(_FinchSegmentsRoot(isEven: isEven)) {
            content.buttonStyle(_FinchSegmentButtonStyle())
                .toggleStyle(_FinchSegmentToggleStyle())
                .labelStyle(.iconOnly)
                .environment(\._finchMenuIsSegment, true)
        }
    }
}

/// A segment that is pressed: the button's label, on a darker background while the mouse is down.
struct _FinchSegmentButtonStyle: ButtonStyle {
    var isOn = false
    @Environment(\.controlSize) private var controlSize
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        _FinchSegment(size: controlSize, isSelected: isOn) { configuration.label }
            .lineLimit(1)
            .foregroundStyle(isEnabled ? Color.primary : Color(nsColor: .disabledControlTextColor))
            .background(RoundedRectangle(cornerRadius: _FinchSegmentMetrics(controlSize).radius, style: .continuous)
                .fill(Color.primary.opacity((isOn ? 0.14 : 0) * (isEnabled ? 1 : 0.5) + (configuration.isPressed ? 0.1 : 0))))
            .contentShape(Rectangle())
    }
}

private struct _FinchSegmentToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: { configuration.label }
            .buttonStyle(_FinchSegmentButtonStyle(isOn: configuration.isOn))
    }
}

/// A menu in a control group: its title and an arrow, under the button that opens it.
struct _FinchMenuSegment: View {
    var title: Text?
    @Environment(\.controlSize) private var controlSize
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.menuIndicatorVisibility) private var indicator

    var body: some View {
        _FinchSegment(size: controlSize, trailing: indicator == .hidden ? 0 : 13) { title ?? Text(verbatim: "") }
            .lineLimit(1)
            .overlay(alignment: .trailing) {
                if indicator != .hidden {
                    Path { path in
                        path.move(to: CGPoint(x: 0, y: 0))
                        path.addLine(to: CGPoint(x: 4, y: 4))
                        path.addLine(to: CGPoint(x: 8, y: 0))
                    }
                    .stroke(style: StrokeStyle(lineWidth: 1.3, lineCap: .round, lineJoin: .round))
                    .frame(width: 8, height: 4).padding(.trailing, 7)
                }
            }
            .foregroundStyle(isEnabled ? Color.primary : Color(nsColor: .disabledControlTextColor))
    }
}

private struct _FinchMenuIsSegmentKey: EnvironmentKey {
    static var defaultValue: Bool { false }
}

extension EnvironmentValues {
    /// Whether menus are segments of a control group.
    var _finchMenuIsSegment: Bool {
        get { self[_FinchMenuIsSegmentKey.self] }
        set { self[_FinchMenuIsSegmentKey.self] = newValue }
    }
}

// MARK: - The styles

@available(OpenSwiftUI_v3_0, *)
@MainActor @preconcurrency
public struct AutomaticControlGroupStyle: ControlGroupStyle {
    @usableFromInline init() {}

    public func makeBody(configuration: Configuration) -> some View {
        _FinchSegmented(content: configuration.content)
    }
}

@available(macOS 14.0, *)
@MainActor @preconcurrency
public struct PaletteControlGroupStyle: ControlGroupStyle {
    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        _FinchSegmented(isEven: true, content: configuration.content)
    }
}

@available(OpenSwiftUI_v3_0, *)
@MainActor @preconcurrency
public struct NavigationControlGroupStyle: ControlGroupStyle {
    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        _FinchSegmented(content: configuration.content)
    }
}

@available(macOS 13.3, *)
@MainActor @preconcurrency
public struct MenuControlGroupStyle: ControlGroupStyle {
    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        Menu { configuration.content } label: {
            if configuration._hasLabel { configuration.label }
            else { Image(systemName: "ellipsis") }
        }
    }
}

@available(macOS 13.3, *)
@MainActor @preconcurrency
public struct CompactMenuControlGroupStyle: ControlGroupStyle {
    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        Menu { configuration.content } label: {
            if configuration._hasLabel { configuration.label }
            else { Image(systemName: "ellipsis") }
        }
        .menuStyle(.borderlessButton)
    }
}

@available(OpenSwiftUI_v3_0, *)
extension ControlGroupStyle where Self == AutomaticControlGroupStyle {
    public static var automatic: AutomaticControlGroupStyle { AutomaticControlGroupStyle() }
}

@available(macOS 14.0, *)
extension ControlGroupStyle where Self == PaletteControlGroupStyle {
    public static var palette: PaletteControlGroupStyle { PaletteControlGroupStyle() }
}

@available(OpenSwiftUI_v3_0, *)
extension ControlGroupStyle where Self == NavigationControlGroupStyle {
    public static var navigation: NavigationControlGroupStyle { NavigationControlGroupStyle() }
}

@available(macOS 13.3, *)
extension ControlGroupStyle where Self == MenuControlGroupStyle {
    public static var menu: MenuControlGroupStyle { MenuControlGroupStyle() }
}

@available(macOS 13.3, *)
extension ControlGroupStyle where Self == CompactMenuControlGroupStyle {
    public static var compactMenu: CompactMenuControlGroupStyle { CompactMenuControlGroupStyle() }
}

@MainActor
protocol _FinchLabeledControlGroupContent {
    var _finchLabel: AnyView { get }
    var _finchContent: AnyView { get }
}

extension LabeledControlGroupContent: _FinchLabeledControlGroupContent {
    var _finchLabel: AnyView { AnyView(label) }
    var _finchContent: AnyView { AnyView(content) }
}
