// SPDX-License-Identifier: MIT OR Apache-2.0
//
// Suggestions for a text field, listed in a panel under it while it is edited; one with a
// completion puts it in the field as it is clicked. A search field's are listed the same way.

import AppKit
public import SwiftUICore

/// The panel under a field, a child of its window.
@MainActor
final class _FinchSuggestionPanel {
    private var controller: NSHostingController<AnyView>?
    private var panel: NSPanel?

    func show(_ list: AnyView?, under field: NSTextField) {
        guard let list, field.currentEditor() != nil, let window = field.window, window.isVisible else {
            close()
            return
        }
        let controller = controller ?? NSHostingController(rootView: list)
        controller.rootView = list
        let size = controller.host.sizeThatFits(_ProposedSize(width: nil, height: nil))
        guard size.height > 1 else {
            close()
            return
        }
        let panel = panel ?? NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        if panel.contentViewController == nil {
            panel.contentViewController = controller
            panel.hasShadow = true
        }
        let below = window.convertToScreen(field.convert(field.bounds, to: nil))
        let width = max(size.width, below.width), height = min(size.height, 400)
        panel.setFrame(NSRect(x: below.minX, y: below.minY - height - 4, width: width, height: height), display: true)
        if self.panel == nil { window.addChildWindow(panel, ordered: .above) }
        self.panel = panel
        self.controller = controller
    }

    func close() {
        guard let panel else { return }
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
        self.panel = nil
        controller = nil
    }
}

private struct TextInputSuggestionsKey: EnvironmentKey {
    static var defaultValue: AnyView? { nil }
}

extension EnvironmentValues {
    var _finchTextSuggestions: AnyView? {
        get { self[TextInputSuggestionsKey.self] }
        set { self[TextInputSuggestionsKey.self] = newValue }
    }

    /// The suggestions as listed for a field: a completion in them is for the field.
    func _finchSuggestionList(complete: @escaping (String) -> Void) -> AnyView? {
        _finchTextSuggestions.map { suggestions in
            var search = _FinchSearchState()
            search.complete = { completion in (completion as? String).map(complete) }
            return AnyView(VStack(alignment: .leading, spacing: 4) { suggestions }
                .padding(6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(nsColor: .windowBackgroundColor))
                .environment(\._finchSearch, search))
        }
    }
}

@available(macOS 15.0, *)
extension View {
    nonisolated public func textInputSuggestions<S>(@ViewBuilder _ suggestions: () -> S) -> some View where S: View {
        environment(\._finchTextSuggestions, AnyView(suggestions()))
    }

    nonisolated public func textInputSuggestions<Data, Content>(_ data: Data, @ViewBuilder content: @escaping (Data.Element) -> Content) -> some View
        where Data: RandomAccessCollection, Content: View, Data.Element: Identifiable {
        environment(\._finchTextSuggestions, AnyView(ForEach(data, content: content)))
    }

    nonisolated public func textInputSuggestions<Data, ID, Content>(_ data: Data, id: KeyPath<Data.Element, ID>,
                                                                    @ViewBuilder content: @escaping (Data.Element) -> Content) -> some View
        where Data: RandomAccessCollection, ID: Hashable, Content: View {
        environment(\._finchTextSuggestions, AnyView(ForEach(data, id: id, content: content)))
    }

    nonisolated public func textInputCompletion(_ completion: String) -> some View {
        modifier(_FinchSearchCompletion(completion: completion))
    }
}
