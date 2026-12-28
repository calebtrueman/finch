// SPDX-License-Identifier: MIT OR Apache-2.0
//
// List, to Apple's interface: on macOS, the content's views as rows on the control
// background, the selected rows highlighted with the accent colour. A row is selected by
// clicking it (with the Command key, added to or removed from a multiple selection), and is
// identified by its tag, or by its identity in a ForEach, as Apple's are. Hierarchical lists
// (OutlineGroup) aren't here yet. Rows of collections with onMove, onInsert or onDelete are
// dragged to other places, take drops between them, and are deleted by the Delete command.

import AppKit
import SwiftUICore

/// What a list selects: nothing, one value (which may be required), or a set.
struct _FinchListSelection<Value: Hashable> {
    var isSelected: (Value) -> Bool
    var select: (Value) -> Void
    var selectedValues: () -> [Value] = { [] }
    var selectForContextMenu: (Value) -> Void = { _ in }

    static var none: Self { Self(isSelected: { _ in false }, select: { _ in }) }

    init(isSelected: @escaping (Value) -> Bool, select: @escaping (Value) -> Void,
         selectedValues: @escaping () -> [Value] = { [] },
         selectForContextMenu: @escaping (Value) -> Void = { _ in }) {
        self.isSelected = isSelected
        self.select = select
        self.selectedValues = selectedValues
        self.selectForContextMenu = selectForContextMenu
    }

    init(_ binding: Binding<Value>) {
        self.init(isSelected: { binding.wrappedValue == $0 }, select: { binding.wrappedValue = $0 },
                  selectedValues: { [binding.wrappedValue] }, selectForContextMenu: { binding.wrappedValue = $0 })
    }

    init(_ binding: Binding<Value?>?) {
        guard let binding else {
            self = .none
            return
        }
        self.init(isSelected: { binding.wrappedValue == $0 }, select: { binding.wrappedValue = $0 },
                  selectedValues: { binding.wrappedValue.map { [$0] } ?? [] },
                  selectForContextMenu: { binding.wrappedValue = $0 })
    }

    init(_ binding: Binding<Set<Value>>?) {
        guard let binding else {
            self = .none
            return
        }
        self.init(isSelected: { binding.wrappedValue.contains($0) }, select: { value in
            // Command-click adds or removes a row; a click alone selects just that row
            if NSApp.currentEvent?.modifierFlags.contains(.command) == true {
                if binding.wrappedValue.contains(value) {
                    binding.wrappedValue.remove(value)
                } else {
                    binding.wrappedValue.insert(value)
                }
            } else {
                binding.wrappedValue = [value]
            }
        }, selectedValues: { Array(binding.wrappedValue) },
        selectForContextMenu: { binding.wrappedValue = [$0] })
    }
}

struct _FinchListSelectionSnapshot {
    var typeID: ObjectIdentifier
    var values: () -> [AnyHashable]
    var rowValue: AnyHashable?
    var selectRow: (AnyHashable) -> Void
}

private struct _FinchListSelectionSnapshotKey: EnvironmentKey {
    static var defaultValue: _FinchListSelectionSnapshot? { nil }
}

extension EnvironmentValues {
    var _finchListSelectionSnapshot: _FinchListSelectionSnapshot? {
        get { self[_FinchListSelectionSnapshotKey.self] }
        set { self[_FinchListSelectionSnapshotKey.self] = newValue }
    }
}

@available(OpenSwiftUI_v1_0, *)
@MainActor
@preconcurrency
public struct List<SelectionValue, Content>: View where SelectionValue: Hashable, Content: View {
    var selection: _FinchListSelection<SelectionValue>
    var content: Content

    nonisolated init(selection: _FinchListSelection<SelectionValue>, content: Content) {
        self.selection = selection
        self.content = content
    }

    @available(watchOS, unavailable)
    nonisolated public init(selection: Binding<Set<SelectionValue>>?, @ViewBuilder content: () -> Content) {
        self.init(selection: _FinchListSelection(selection), content: content())
    }

    nonisolated public init(selection: Binding<SelectionValue?>?, @ViewBuilder content: () -> Content) {
        self.init(selection: _FinchListSelection(selection), content: content())
    }

    @available(OpenSwiftUI_v4_0, *)
    @_disfavoredOverload
    nonisolated public init(selection: Binding<SelectionValue>, @ViewBuilder content: () -> Content) {
        self.init(selection: _FinchListSelection(selection), content: content())
    }

    @MainActor
    @preconcurrency
    public var body: some View {
        _VariadicView.Tree(_FinchListRoot(selection: selection)) {
            content
        }
    }
}

@available(*, unavailable)
extension List: Sendable {}

/// The rows, over the content as variadic children.
struct _FinchListRoot<Value: Hashable>: _VariadicView_UnaryViewRoot {
    var selection: _FinchListSelection<Value>

    /// Section headers and footers come marked, to draw as such.
    static var _viewListOptions: Int { _finchSectionedViewListOptions }

    func body(children: _VariadicView.Children) -> some View {
        _FinchListRows(children: children, selection: selection)
    }
}

/// The distances of a list style.
struct _FinchListMetrics {
    /// From the list's edges to its rows' content.
    var leading: CGFloat = 16, trailing: CGFloat = 16
    /// Above the first row and under the last.
    var margin: CGFloat = 10
    /// Between sections, with a header and without one.
    var sectionGap: CGFloat = 20, headerlessGap: CGFloat = 20
    /// The selected rows' backgrounds, from the edges, and their corners.
    var selectionInset: CGFloat = 10, selectionRadius: CGFloat = 8
    /// Around the list, for its border.
    var border: CGFloat = 0
    var hasSeparators = true
    /// The separators' end, from the edge.
    var separatorTrailing: CGFloat = 16

    init(_ style: _FinchListStyleAppearance) {
        switch style.kind {
        case .inset: break
        case .plain:
            (leading, trailing, margin, sectionGap, headerlessGap) = (8, 9, 0, 0, 0)
            (selectionInset, selectionRadius, separatorTrailing) = (0, 0, 0)
        case .bordered:
            (leading, trailing, margin, border) = (6, 6, 0, 1)
            (selectionInset, selectionRadius, separatorTrailing) = (0, 0, 6)
        case .sidebar:
            (sectionGap, headerlessGap, selectionRadius, hasSeparators) = (10, 13, 10, false)
        }
        if style.alternatesRowBackgrounds { hasSeparators = false }
    }
}

/// The rows as the list style in force draws them: inset (rounded selections, inset from the
/// edges, the default), plain (edge to edge), sidebar (on the sidebar's background, higher rows) or
/// bordered (in a border); with separators between rows, or alternating backgrounds if the style
/// asks for them.
struct _FinchListRows<Value: Hashable>: View {
    var children: _VariadicView.Children
    var selection: _FinchListSelection<Value>
    @State private var keys = _FinchListKeys.Anchor()
    @State private var hasFocus = false
    /// Where the sections' headers are in the content, by their places in it.
    @State private var headerTops: [Int: CGFloat] = [:]
    @Environment(\._finchListStyle) private var listStyle
    @Environment(\._finchAlternatesRows) private var alternatesRows
    @Environment(\.defaultMinListRowHeight) private var minRowHeight
    @Environment(\.sidebarRowSize) private var sidebarRowSize
    @Environment(\._finchScrollContentBackground) private var contentBackground
    @Environment(\.colorScheme) private var colorScheme

    private var style: _FinchListStyleAppearance {
        var style = listStyle
        if let alternatesRows { style.alternatesRowBackgrounds = alternatesRows }
        return style
    }

    private var metrics: _FinchListMetrics { _FinchListMetrics(style) }

    var body: some View {
        let metrics = metrics, parts = children.map { _FinchSectionPart($0) }
        let lastRow = parts.lastIndex(of: .row), pinsHeaders = style.kind != .sidebar
        _FinchClipScroll(content: VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(children.enumerated()), id: \.offset._finchPlace) { index, child in
                switch parts[index] {
                case .header:
                    let after = index == 0 && style.kind != .sidebar ? metrics.margin : 0
                    _FinchSeparatedRow(leading: style.kind == .plain ? 0 : metrics.leading, trailing: metrics.separatorTrailing, below: after,
                                       least: index == 0 ? metrics.margin : metrics.headerlessGap) {
                        _FinchListEdge(gap: index == 0 ? 0 : metrics.sectionGap, headerlessGap: index == 0 ? metrics.margin : metrics.headerlessGap,
                                       after: after,
                                       insets: style.kind == .sidebar ? EdgeInsets(top: index == 0 ? 13 : 3, leading: 14, bottom: 0, trailing: 14)
                                           : EdgeInsets(top: 4, leading: metrics.leading, bottom: 4, trailing: metrics.trailing),
                                       least: style.kind == .sidebar ? 19 : 20) {
                            child.font(.subheadline.weight(.semibold)).foregroundStyle(Color.secondary)
                        }
                        if let separator = separator(index, parts) { separator }
                    }
                    .modifier(_FinchPinnedHeader(isEnabled: pinsHeaders, index: index, tops: $headerTops, gap: index == 0 ? 0 : metrics.sectionGap,
                                                 below: after, least: index == 0 ? metrics.margin : metrics.headerlessGap,
                                                 background: Color(nsColor: .controlBackgroundColor)))
                    .modifier(_FinchDropBefore(row: dropRow(after: index, parts)))
                    .zIndex(pinsHeaders ? 1 : 0)
                case .footer:
                    if style.kind != .sidebar {
                        _FinchSeparatedRow(leading: style.kind == .plain ? 0 : metrics.leading, trailing: metrics.separatorTrailing, below: 0,
                                           isOver: index - 1 == lastRow) {
                            _FinchListEdge(gap: 0, headerlessGap: 0, after: 0,
                                           insets: EdgeInsets(top: 4, leading: metrics.leading, bottom: 4, trailing: metrics.trailing), least: 20) {
                                child.font(.subheadline).foregroundStyle(Color.secondary)
                            }
                            // (the last row's line is over its footer, if that has anything in it)
                            if let separator = separator(index - 1 == lastRow ? index - 1 : index, parts) { separator }
                        }
                    }
                case .row:
                    row(child, index: index, separator: index == lastRow ? nil : separator(index, parts))
                        .modifier(_FinchDropBefore(row: _FinchEditedRow(child).takesDrops ? nil : dropRow(after: index, parts)))
                }
            }
        }
        .padding(.top, parts.first == .header ? 0 : metrics.margin).padding(.bottom, metrics.margin)
        .coordinateSpace(.named(_FinchPinnedHeader.space)))
        .background(_FinchDropAtEnd(row: children.lazy.map { _FinchEditedRow($0) }.last { $0.takesDrops }))
        .padding(metrics.border)
        .background(background)
        .overlay(style.kind == .bordered ? Rectangle().strokeBorder(border, lineWidth: metrics.border) : nil)
        .background(_FinchListKeys(keys: keys, move: moveSelection, hasFocus: $hasFocus))
        .modifier(_FinchListDeletion(deletion: deletion))
        // (a list has no size of its own)
        .frame(minWidth: 0, idealWidth: 0, maxWidth: .infinity, minHeight: 0, idealHeight: 0, maxHeight: .infinity)
    }

    private var border: Color { colorScheme == .dark ? Color.white.opacity(0.3) : Color.black.opacity(0.2) }

    /// The row after a header or a row that takes no drops, if it takes them.
    private func dropRow(after index: Int, _ parts: [_FinchSectionPart]) -> _FinchEditedRow? {
        guard parts.indices.contains(index + 1), parts[index + 1] == .row else { return nil }
        let row = _FinchEditedRow(children[index + 1])
        return row.takesDrops ? row : nil
    }

    /// Selects the row above or below the selected ones.
    private func moveSelection(_ step: Int) {
        let values = children.compactMap { _FinchSectionPart($0) == .row ? _finchTag(of: $0, as: Value.self) : nil }
        let selected = values.indices.filter { selection.isSelected(values[$0]) }
        guard !values.isEmpty else { return }
        let next = step < 0 ? (selected.first ?? values.count) - 1 : (selected.last ?? -1) + 1
        if values.indices.contains(next) { selection.selectForContextMenu(values[next]) }
    }

    /// Deletes the selected rows of the collections that can delete theirs.
    private var deletion: (() -> Void)? {
        let rows = children.filter { child in
            child[OnDeleteTraitKey.self] != nil && !child[IsDeleteDisabledTraitKey.self]
                && _finchTag(of: child, as: Value.self).map(selection.isSelected) == true
        }
        guard !rows.isEmpty else { return nil }
        return {
            for (_, rows) in Dictionary(grouping: rows, by: { $0[DynamicViewContentIDTraitKey.self] }) {
                rows[0][OnDeleteTraitKey.self]?(IndexSet(rows.compactMap { $0[DynamicViewContentOffsetTraitKey.self] }))
            }
        }
    }

    private func isSelected(_ child: _VariadicView.Children.Element?) -> Bool {
        child.flatMap { _finchTag(of: $0, as: Value.self) }.map(selection.isSelected) ?? false
    }

    /// The colour of the line under a row, a header or a footer: none beside a selected row, or
    /// where a row hides it.
    private func separator(_ index: Int, _ parts: [_FinchSectionPart]) -> Color? {
        let own = children[index][_FinchListSeparatorsTraitKey.self]
        let next = parts.indices.contains(index + 1) && parts[index + 1] == .row ? children[index + 1] : nil
        let under = next?[_FinchListSeparatorsTraitKey.self]
        let asked = [parts[index] == .row ? own.bottom : .automatic, under?.top ?? .automatic]
        guard !asked.contains(.hidden), metrics.hasSeparators || asked.contains(.visible),
              !isSelected(children[index]), !isSelected(next) else { return nil }
        return (parts[index] == .row ? own.bottomTint : nil) ?? under?.topTint ?? Color(nsColor: .separatorColor)
    }

    @ViewBuilder
    private func row(_ child: _VariadicView.Children.Element, index: Int, separator: Color?) -> some View {
        let metrics = metrics
        let value = _finchTag(of: child, as: Value.self)
        let selected = value.map(selection.isSelected) ?? false
        let selectionSnapshot = _FinchListSelectionSnapshot(
            typeID: ObjectIdentifier(Value.self),
            values: { selection.selectedValues().map(AnyHashable.init) },
            rowValue: value.map(AnyHashable.init),
            selectRow: { row in
                if let value = row.base as? Value { selection.selectForContextMenu(value) }
            })
        let alternate = style.alternatesRowBackgrounds && index % 2 == 1
        let insets = child[_FinchListRowInsetsTraitKey.self].resolved(child[ListRowInsetsTraitKey.self])
        let badge = child[_FinchBadgeTraitKey.self]
        let rowBackground = child[ListRowBackgroundTraitKey.self]
        let shape = RoundedRectangle(cornerRadius: metrics.selectionRadius, style: .continuous)
        _FinchSeparatedRow(leading: style.kind == .plain ? 0 : metrics.leading, trailing: metrics.separatorTrailing) {
            HStack(spacing: 8) {
                child.environment(\._finchLabelLook, .list)
                    .environment(\._finchListLabelLook, labelLook)
                    .frame(maxWidth: badge == nil ? nil : .infinity, alignment: .leading)
                if let badge { _FinchBadgeView(badge: badge) }
            }
            .modifier(_FinchListRowFont(font: rowFont))
            .foregroundStyle(selected && hasFocus ? Color.white : Color.primary)
            .padding(insets)
            .frame(maxWidth: .infinity, minHeight: rowMinimumHeight, alignment: .leading)
            .padding(.leading, metrics.leading).padding(.trailing, metrics.trailing)
            if let separator { separator }
        }
        .background {
            ZStack {
                if let rowBackground, !selected { rowBackground }
                if selected {
                    shape.fill(Color(nsColor: hasFocus ? .selectedContentBackgroundColor : .unemphasizedSelectedContentBackgroundColor))
                        .padding(.horizontal, metrics.selectionInset)
                } else if alternate, rowBackground == nil {
                    shape.fill(Color.primary.opacity(0.04)).padding(.horizontal, metrics.selectionInset)
                }
            }
        }
        .contentShape(Rectangle())
        .modifier(_FinchRowEditing(row: _FinchEditedRow(child)))
        .environment(\._finchListSelectionSnapshot, selectionSnapshot)
        .onTapGesture {
            if let value, child[IsSelectionEnabledTraitKey.self] { selection.select(value) }
            keys.focus()
        }
        // for a ScrollViewReader: where the row is, by its id
        .modifier(_FinchScrollTargetModifier(id: child._finchExplicitID ?? AnyHashable(child.id)))
    }

    private var background: Color {
        if contentBackground == .hidden { return Color.clear }
        return switch style.kind {
        case .sidebar: Color(nsColor: .windowBackgroundColor)
        case .plain, .inset, .bordered: Color(nsColor: .controlBackgroundColor)
        }
    }

    private var rowMinimumHeight: CGFloat {
        guard style.kind == .sidebar else { return minRowHeight }
        let sidebarHeight: CGFloat = switch sidebarRowSize {
        case .small: 24
        case .medium: 32
        case .large: 40
        }
        return max(minRowHeight, sidebarHeight)
    }

    private var rowFont: Font? {
        guard style.kind == .sidebar else { return nil }
        return switch sidebarRowSize {
        case .small: .subheadline
        case .medium: nil
        case .large: .title3
        }
    }

    private var labelLook: _FinchListLabelLook {
        guard style.kind == .sidebar else { return .init(iconWidth: 16, spacing: 6) }
        return switch sidebarRowSize {
        case .small: .init(iconWidth: 22, spacing: 4)
        case .medium: .init(iconWidth: 26, spacing: 4)
        case .large: .init(iconWidth: 28, spacing: 4)
        }
    }
}

/// The Delete command of a list with selected rows that can be deleted.
private struct _FinchListDeletion: ViewModifier {
    var deletion: (() -> Void)?

    func body(content: Content) -> some View {
        let deletion = deletion
        content.transformEnvironment(\._finchCommands) { commands in
            if let deletion {
                commands.append(_FinchCommand(selectors: [#selector(NSText.delete(_:)), #selector(NSResponder.deleteBackward(_:)),
                                                          #selector(NSResponder.deleteForward(_:))], action: { _ in deletion() }))
            }
        }
    }
}

private struct _FinchListRowFont: ViewModifier {
    var font: Font?

    func body(content: Content) -> some View {
        content.transformEnvironment(\.font) { if let font { $0 = font } }
    }
}

/// A section's header or footer, or, if it is empty, the gap before the section.
private struct _FinchListEdge: Layout {
    var gap: CGFloat
    var headerlessGap: CGFloat
    var after: CGFloat
    var insets: EdgeInsets
    /// The least height between the insets, in the middle of which the content is.
    var least: CGFloat

    private func content(_ width: CGFloat?, _ subviews: Subviews) -> CGSize {
        let width = width.map { max(0, $0 - insets.leading - insets.trailing) }
        // (nothing takes no height if there is none, and has a size of its own otherwise)
        guard let view = subviews.first, view.sizeThatFits(ProposedViewSize(width: width, height: 0)).height > 0 else { return .zero }
        return view.sizeThatFits(ProposedViewSize(width: width, height: nil))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let size = content(proposal.width, subviews)
        guard size.height > 0 else { return CGSize(width: proposal.width ?? 0, height: headerlessGap) }
        return CGSize(width: proposal.width ?? size.width + insets.leading + insets.trailing,
                      height: gap + insets.top + max(least, size.height) + insets.bottom + after)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let size = content(bounds.width, subviews)
        subviews.first?.place(at: CGPoint(x: bounds.minX + insets.leading, y: bounds.minY + gap + insets.top + max(0, least - size.height) / 2), proposal: ProposedViewSize(size))
    }
}

/// A row with the line under it, from its text (or where a guide says, or, without text, from where
/// rows begin) to the row's end.
private struct _FinchSeparatedRow: Layout {
    var leading: CGFloat
    var trailing: CGFloat
    /// The space that belongs to the row but is under its line.
    var below: CGFloat = 0
    /// Whether the line is the one over the row.
    var isOver = false
    /// The height that a header or footer without anything in it has: there's no line then.
    var least: CGFloat = 0

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        subviews.first?.sizeThatFits(proposal) ?? .zero
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let row = subviews.first else { return }
        let size = ProposedViewSize(bounds.size)
        row.place(at: bounds.origin, proposal: size)
        guard subviews.count > 1 else { return }
        guard bounds.height > least else { return subviews[1].place(at: bounds.origin, proposal: .zero) }
        let guides = row.dimensions(in: size)
        let start = guides[explicit: .listRowSeparatorLeading] ?? guides[explicit: .leadingText] ?? leading, end = guides[explicit: .listRowSeparatorTrailing] ?? bounds.width - trailing
        subviews[1].place(at: CGPoint(x: bounds.minX + start, y: isOver ? bounds.minY - 1 : bounds.maxY - below - 1), proposal: ProposedViewSize(width: max(0, end - start), height: 1))
    }
}

/// Tells the views a control makes for what it is given apart, by their places. An id of its own
/// type, so that a scroll view's reader looking for a number doesn't find one of them.
struct _FinchPlace: Hashable { var index: Int }

extension Int {
    var _finchPlace: _FinchPlace { _FinchPlace(index: self) }
}

/// A section's header, which stays at the top of the list while its section scrolls under it, over
/// a background that shows a little of that, with a shadow's line under it.
private struct _FinchPinnedHeader: ViewModifier {
    static let space = "org.finch.list-content"

    var isEnabled: Bool
    var index: Int
    @Binding var tops: [Int: CGFloat]
    /// What of its height is over the header itself, and under it.
    var gap: CGFloat
    var below: CGFloat
    /// The height it has without anything in it: it isn't pinned then.
    var least: CGFloat
    var background: Color

    func body(content: Content) -> some View {
        if isEnabled {
            let gap = gap, top = tops[index]
            // it lets go where the next one takes over
            let length = top.flatMap { top in tops.filter { $0.key > index }.map(\.value).min().map { $0 - top } } ?? .infinity
            let pinned: @Sendable (GeometryProxy) -> CGFloat? = { proxy in
                let y = proxy.frame(in: .scrollView(axis: .vertical)).minY + gap
                return top != nil && y <= 0 && -y < length ? -y : nil
            }
            content
                .background {
                    VStack(spacing: 0) {
                        background.opacity(0.9)
                        VStack(spacing: 0) {
                            ForEach([(0.5, 0.004), (1.5, 0.012), (1, 0.027), (0.5, 0.06), (0.5, 0.13)], id: \.1) { height, opacity in
                                Color.black.opacity(opacity).frame(height: height)
                            }
                        }
                        .background(background.opacity(0.9))
                    }
                    .padding(.top, gap).padding(.bottom, below)
                    .visualEffect { effect, proxy in
                        effect.opacity((proxy.frame(in: .scrollView(axis: .vertical)).minY + gap) <= 0.01 ? 1 : 0)
                    }
                    .allowsHitTesting(false)
                }
                .visualEffect { effect, proxy in effect.offset(y: pinned(proxy) ?? 0) }
                .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .named(Self.space)) }) { frame in
                    tops[index] = frame.height > least ? frame.minY + gap : nil
                }
                .onDisappear { tops[index] = nil }
        } else {
            content
        }
    }
}

// MARK: - Labels in rows

/// The width of the icons' column in a list's rows, and the space after it.
struct _FinchListLabelLook: Equatable {
    var iconWidth: CGFloat
    var spacing: CGFloat
}

private struct _FinchListLabelLookKey: EnvironmentKey {
    static var defaultValue: _FinchListLabelLook? { nil }
}

extension EnvironmentValues {
    var _finchListLabelLook: _FinchListLabelLook? {
        get { self[_FinchListLabelLookKey.self] }
        set { self[_FinchListLabelLookKey.self] = newValue }
    }
}

/// A label without a style of its own: in a list's row, its icon in the middle of the icons' column.
/// (One view of its row: as several, its body would be made in the environment around the row.)
struct _FinchListLabel: UnaryView {
    @Environment(\._finchListLabelLook) private var look
    let configuration: LabelStyleConfiguration

    var body: some View {
        if let look {
            HStack(alignment: ._firstTextLineCenter, spacing: look.spacing) {
                configuration.icon.frame(width: look.iconWidth)
                configuration.title.multilineTextAlignment(.leading)
                    .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
            }
        } else {
            Label(configuration).labelStyle(.titleAndIcon)
        }
    }
}

// MARK: - What rows say

/// The insets a row asks for, an edge without one being as the list has it. As in Apple's lists on
/// macOS, the top inset is the bottom one too, and what is asked for the bottom changes nothing.
struct _FinchListRowInsets {
    var edges: Edge.Set = []
    var insets = EdgeInsets()

    func resolved(_ all: EdgeInsets?) -> EdgeInsets {
        var result = all ?? EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0)
        if edges.contains(.top) { result.top = insets.top }
        if edges.contains(.leading) { result.leading = insets.leading }
        result.bottom = result.top
        if edges.contains(.trailing) { result.trailing = insets.trailing }
        return result
    }
}

struct _FinchListRowInsetsTraitKey: _ViewTraitKey {
    static var defaultValue: _FinchListRowInsets { .init() }
}

/// Whether the lines over and under a row are shown, and their colours.
struct _FinchListSeparators {
    var top = Visibility.automatic, bottom = Visibility.automatic
    var topTint: Color?, bottomTint: Color?
}

struct _FinchListSeparatorsTraitKey: _ViewTraitKey {
    static var defaultValue: _FinchListSeparators { .init() }
}

// MARK: - Rows from data

@available(OpenSwiftUI_v1_0, *)
extension List {
    @available(OpenSwiftUI_v4_0, *)
    @_disfavoredOverload
    nonisolated public init<Data, RowContent>(_ data: Data, selection: Binding<SelectionValue>,
                                              @ViewBuilder rowContent: @escaping (Data.Element) -> RowContent)
        where Content == ForEach<Data, Data.Element.ID, RowContent>, Data: RandomAccessCollection, RowContent: View,
        Data.Element: Identifiable {
        self.init(selection: _FinchListSelection(selection), content: ForEach(data, content: rowContent))
    }

    @available(OpenSwiftUI_v4_0, *)
    @_disfavoredOverload
    nonisolated public init<Data, ID, RowContent>(_ data: Data, id: KeyPath<Data.Element, ID>, selection: Binding<SelectionValue>,
                                                  @ViewBuilder rowContent: @escaping (Data.Element) -> RowContent)
        where Content == ForEach<Data, ID, RowContent>, Data: RandomAccessCollection, ID: Hashable, RowContent: View {
        self.init(selection: _FinchListSelection(selection), content: ForEach(data, id: id, content: rowContent))
    }

    @_semantics("swiftui.requires_constant_range")
    nonisolated public init<RowContent>(_ data: Range<Int>, selection: Binding<Set<SelectionValue>>?,
                                        @ViewBuilder rowContent: @escaping (Int) -> RowContent)
        where Content == ForEach<Range<Int>, Int, HStack<RowContent>>, RowContent: View {
        self.init(selection: _FinchListSelection(selection), content: ForEach(data) { item in HStack { rowContent(item) } })
    }

    @available(OpenSwiftUI_v4_0, *)
    @_semantics("swiftui.requires_constant_range")
    @_disfavoredOverload
    nonisolated public init<RowContent>(_ data: Range<Int>, selection: Binding<SelectionValue>,
                                        @ViewBuilder rowContent: @escaping (Int) -> RowContent)
        where Content == ForEach<Range<Int>, Int, HStack<RowContent>>, RowContent: View {
        self.init(selection: _FinchListSelection(selection), content: ForEach(data) { item in HStack { rowContent(item) } })
    }

    // what apps built before rows lost their HStack still call

    @usableFromInline
    @_disfavoredOverload
    nonisolated init<Data, RowContent>(_ data: Data, selection: Binding<Set<SelectionValue>>?,
                                       @ViewBuilder rowContent: @escaping (Data.Element) -> RowContent)
        where Content == ForEach<Data, Data.Element.ID, HStack<RowContent>>, Data: RandomAccessCollection, RowContent: View,
        Data.Element: Identifiable {
        self.init(selection: _FinchListSelection(selection), content: ForEach(data) { item in HStack { rowContent(item) } })
    }

    @usableFromInline
    @_disfavoredOverload
    nonisolated init<Data, ID, RowContent>(_ data: Data, id: KeyPath<Data.Element, ID>, selection: Binding<Set<SelectionValue>>?,
                                           @ViewBuilder rowContent: @escaping (Data.Element) -> RowContent)
        where Content == ForEach<Data, ID, HStack<RowContent>>, Data: RandomAccessCollection, ID: Hashable, RowContent: View {
        self.init(selection: _FinchListSelection(selection), content: ForEach(data, id: id) { item in HStack { rowContent(item) } })
    }

    @usableFromInline
    @_disfavoredOverload
    nonisolated init<Data, RowContent>(_ data: Data, selection: Binding<SelectionValue?>?,
                                       @ViewBuilder rowContent: @escaping (Data.Element) -> RowContent)
        where Content == ForEach<Data, Data.Element.ID, HStack<RowContent>>, Data: RandomAccessCollection, RowContent: View,
        Data.Element: Identifiable {
        self.init(selection: _FinchListSelection(selection), content: ForEach(data) { item in HStack { rowContent(item) } })
    }

    @usableFromInline
    @_disfavoredOverload
    nonisolated init<Data, ID, RowContent>(_ data: Data, id: KeyPath<Data.Element, ID>, selection: Binding<SelectionValue?>?,
                                           @ViewBuilder rowContent: @escaping (Data.Element) -> RowContent)
        where Content == ForEach<Data, ID, HStack<RowContent>>, Data: RandomAccessCollection, ID: Hashable, RowContent: View {
        self.init(selection: _FinchListSelection(selection), content: ForEach(data, id: id) { item in HStack { rowContent(item) } })
    }

    @usableFromInline
    @_disfavoredOverload
    @_semantics("swiftui.requires_constant_range")
    nonisolated init<RowContent>(_ data: Range<Int>, selection: Binding<SelectionValue?>?,
                                 @ViewBuilder rowContent: @escaping (Int) -> RowContent)
        where Content == ForEach<Range<Int>, Int, HStack<RowContent>>, RowContent: View {
        self.init(selection: _FinchListSelection(selection), content: ForEach(data) { item in HStack { rowContent(item) } })
    }
}

@available(OpenSwiftUI_v1_0, *)
extension List where SelectionValue == Never {
    nonisolated public init(@ViewBuilder content: () -> Content) {
        self.init(selection: .none, content: content())
    }

    @usableFromInline
    @_disfavoredOverload
    nonisolated init<Data, RowContent>(_ data: Data, @ViewBuilder rowContent: @escaping (Data.Element) -> RowContent)
        where Content == ForEach<Data, Data.Element.ID, HStack<RowContent>>, Data: RandomAccessCollection, RowContent: View,
        Data.Element: Identifiable {
        self.init(selection: .none, content: ForEach(data) { item in HStack { rowContent(item) } })
    }

    @usableFromInline
    @_disfavoredOverload
    nonisolated init<Data, ID, RowContent>(_ data: Data, id: KeyPath<Data.Element, ID>,
                                           @ViewBuilder rowContent: @escaping (Data.Element) -> RowContent)
        where Content == ForEach<Data, ID, HStack<RowContent>>, Data: RandomAccessCollection, ID: Hashable, RowContent: View {
        self.init(selection: .none, content: ForEach(data, id: id) { item in HStack { rowContent(item) } })
    }

    @usableFromInline
    @_semantics("swiftui.requires_constant_range")
    @_disfavoredOverload
    nonisolated init<RowContent>(_ data: Range<Int>, @ViewBuilder rowContent: @escaping (Int) -> RowContent)
        where Content == ForEach<Range<Int>, Int, HStack<RowContent>>, RowContent: View {
        self.init(selection: .none, content: ForEach(data) { item in HStack { rowContent(item) } })
    }
}
