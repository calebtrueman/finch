// SPDX-License-Identifier: MIT OR Apache-2.0
//
// SwiftUI's modifiers about search, focus, badges, dialogs, dragging, files and text: what
// they put in the environment, the values of their options, that they leave a view's size
// alone, split views' panes, button paddings, previews, and selections of attributed text
// through edits. The same lines with Apple's and Finch's; nothing is shown on the screen.
import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor func wait(_ seconds: Double) { RunLoop.main.run(until: Date(timeIntervalSinceNow: seconds)) }

@MainActor var windows: [NSWindow] = []

/// Puts the view in a window that is never shown.
@MainActor @discardableResult
func host(_ view: some View, width: CGFloat = 200, height: CGFloat = 100) -> NSWindow {
    let hosting = NSHostingView(rootView: AnyView(view))
    hosting.sizingOptions = []
    hosting.frame = CGRect(x: 0, y: 0, width: width, height: height)
    let window = NSWindow(contentRect: hosting.frame, styleMask: [.borderless], backing: .buffered, defer: true)
    window.contentView = NSView(frame: hosting.frame)
    window.contentView!.addSubview(hosting)
    windows.append(window)
    hosting.layoutSubtreeIfNeeded()
    wait(0.05)
    return window
}

@MainActor func size(_ name: String, _ view: some View) {
    let size = NSHostingView(rootView: view).fittingSize
    print("size of \(name): \(size.width) x \(size.height)")
}

/// What a value of the environment is inside a modifier.
struct Reading<Value>: View {
    var name: String
    @Environment var value: Value
    var text: (Value) -> String

    init(_ name: String, _ path: KeyPath<EnvironmentValues, Value>, text: @escaping (Value) -> String = { "\($0)" }) {
        self.name = name
        _value = Environment(path)
        self.text = text
    }

    var body: some View {
        Color.red.frame(width: 10, height: 10).onAppear { print("\(name): \(text(value))") }
    }
}

@MainActor var paneSizes: [String: CGSize] = [:]

struct Pane: View {
    var name: String
    var body: some View {
        GeometryReader { proxy in
            Color.red.onChange(of: proxy.size, initial: true) { paneSizes[name] = $1 }
        }
    }
}

@MainActor func panes(_ name: String, _ view: some View, width: CGFloat, height: CGFloat) {
    paneSizes = [:]
    host(view, width: width, height: height)
    print("panes of \(name): \(paneSizes.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value.width) x \($0.value.height)" })")
}

struct Actions: View {
    @Environment(\.refresh) var refresh
    @Environment(\.rename) var rename

    var body: some View {
        Color.red.frame(width: 10, height: 10).onAppear {
            print("actions: refresh \(refresh != nil), rename \(rename != nil)")
            guard let refresh else { return }
            rename?()
            Task { await refresh(); print("refreshed") }
        }
    }
}

struct Stored: View {
    @AppStorage("value") var value = 1
    var body: some View {
        Color.red.frame(width: 10, height: 10).onAppear {
            print("stored: \(value)")
            value += 1
        }
    }
}

struct Searched: View {
    @State var text = ""
    @State var isPresented = false
    var body: some View {
        Reading("searching at first", \.isSearching)
            .searchable(text: $text, isPresented: $isPresented)
            .searchSuggestions { Text("x").searchCompletion("x") }
    }
}

final class Model: ObservableObject { var number = 3 }

struct Previewed: PreviewProvider {
    static var previews: some View {
        Text("a").previewDisplayName("first").previewDevice("Mac")
        Text("b").previewLayout(.sizeThatFits).previewInterfaceOrientation(.landscapeLeft)
    }
}

struct Grouped: PreviewProvider {
    static var previews: some View { Group { Text("a"); Text("b") } }
}

// MARK: - Attributed selections

func offset(_ index: AttributedString.Index, _ text: AttributedString) -> Int {
    text.characters.distance(from: text.startIndex, to: index)
}

func index(_ text: AttributedString, _ offset: Int) -> AttributedString.Index {
    text.characters.index(text.startIndex, offsetBy: offset)
}

func describe(_ selection: AttributedTextSelection, _ text: AttributedString) -> String {
    switch selection.indices(in: text) {
    case let .insertionPoint(index): "at \(offset(index, text))"
    case let .ranges(ranges): "\(ranges.ranges.map { "\(offset($0.lowerBound, text))-\(offset($0.upperBound, text))" })"
    }
}

func describe(_ attributes: AttributeContainer) -> String {
    "\(attributes.link?.absoluteString ?? "-") \(attributes.kern.map { "\($0)" } ?? "-")"
}

func describe(_ text: AttributedString) -> String {
    text.runs.map { "\(String(text[$0.range].characters))(\(describe($0.attributes)))" }.joined()
}

func selections() {
    var middle = AttributedString("brave "), end = AttributedString("world")
    middle.kern = 3
    end.kern = 5
    end.link = URL(string: "a:b")
    let full = AttributedString("hello ") + middle + end
    var kerned = AttributeContainer()
    kerned.kern = 9
    let all: [(String, AttributedTextSelection)] = [
        ("point", .init(insertionPoint: index(full, 8))), ("range", .init(range: index(full, 3) ..< index(full, 14))),
        ("two", .init(ranges: RangeSet([index(full, 1) ..< index(full, 3), index(full, 7) ..< index(full, 14)]))),
        ("end", .init()), ("nothing", .init(ranges: RangeSet())),
        ("typing", .init(insertionPoint: index(full, 3), typingAttributes: kerned)),
    ]
    for (name, selection) in all {
        print("\(name): \(describe(selection, full)), in another \(describe(selection, "abc")), types \(describe(selection.typingAttributes(in: full)))"
            + ", has \(selection.attributes(in: full).map(describe)), \"\(String(full[selection].characters))\"")
        guard name != "nothing" else { continue } // Apple's traps when it edits by no ranges
        func edit(_ edit: String, _ body: (inout AttributedString, inout AttributedTextSelection) -> Void) {
            var text = full, moved = selection
            body(&text, &moved)
            print("\(name) \(edit): \(describe(text)) \(describe(moved, text)), types \(describe(moved.typingAttributes(in: text)))")
        }
        edit("characters") { $0.replaceSelection(&$1, withCharacters: "XY") }
        edit("attributed") { text, selection in
            var new = AttributedString("PQR")
            new.kern = 1
            text.replaceSelection(&selection, with: new)
        }
        edit("deleted") { $0.replaceSelection(&$1, withCharacters: "") }
        edit("attributes") { $0.transformAttributes(in: &$1) { $0.kern = ($0.kern ?? 0) + 1 } }
        edit("inserted") { $0.transform(updating: &$1) { $0.insert(AttributedString("__"), at: $0.startIndex) } }
        edit("removed") { $0.transform(updating: &$1) { $0.removeSubrange(index($0, 2) ..< index($0, 9)) } }
        edit("new") { $0.transform(updating: &$1) { $0 = AttributedString("new") } }
    }
    print("same: \(AttributedTextSelection(insertionPoint: index(full, 3)) == .init(range: index(full, 3) ..< index(full, 3)))"
        + " \(all[5].1 == .init(insertionPoint: index(full, 3))) \(AttributedTextSelection() == .init(ranges: RangeSet()))")
}

MainActor.assumeIsolated {
    printImage()
    _ = NSApplication.shared
    let box = Color.red.frame(width: 30, height: 20)

    // options
    print("drops: \(DropOperation.Set([.copy, .move])) \(DropOperation.Set.alias.rawValue) \(DropOperation.Set.delete.rawValue) \(DropOperation.Set())")
    print("phases: \(DropSession.Phase.entering) \(DropSession.Phase.ended(.copy)) \(DropSession.Phase.dataTransferCompleted) \(DragSession.Phase.initial)")
    print("previews of drags: \(DragDropPreviewsFormation.pile) \(DragDropPreviewsFormation.none)")
    print("formatting: \(TextInputFormattingControlPlacement.Set.all.rawValue) \(TextInputFormattingControlPlacement.Set.default.rawValue)")
    print("resizing: \(FrameResizeDirection.Set.all.rawValue) \(FrameResizePosition.allCases.map(\.rawValue))")
    print("files: \(FileDialogBrowserOptions.enumeratePackages.rawValue) \(FileDialogBrowserOptions.includeHiddenFiles.rawValue)"
        + " \(FileDialogBrowserOptions.displayFileExtensions.rawValue)")
    print("suggestions: \(SearchSuggestionsPlacement.Set.menu.rawValue) \(SearchSuggestionsPlacement.Set.content.rawValue)"
        + " \(SearchSuggestionsPlacement.automatic == .menu)")
    print("feedback: \(SensoryFeedback.impact == .impact(weight: .medium)) \(SensoryFeedback.impact(flexibility: .soft) == .impact(flexibility: .rigid))")
    let word = "hello"
    print("selection: \(TextSelection(range: word.startIndex ..< word.endIndex).isInsertion) \(TextSelection(insertionPoint: word.startIndex).isInsertion)"
        + " \(TextSelection(ranges: RangeSet()).isInsertion)")

    // the environment by default, and within modifiers
    let values = EnvironmentValues()
    print("defaults: \(values.isSearching) \(values.searchSuggestionsPlacement == .menu) \(values.badgeProminence == .standard)"
        + " \(values.refresh == nil) \(values.rename == nil) \(values.isScrollEnabled) \(values.textSelectionAffinity)"
        + " \(values.disableAutocorrection as Any) \(values.labelReservedIconWidth as Any) \(values.findContext as Any)"
        + " \(values.writingToolsBehavior as Any) \(values.documentConfiguration as Any) \(values.tabBarPlacement as Any)")
    host(Reading("prominence", \.badgeProminence) { "\($0 == .increased)" }.badgeProminence(.increased))
    host(Reading("autocorrection", \.disableAutocorrection).autocorrectionDisabled())
    host(Reading("icon width", \.labelReservedIconWidth).labelReservedIconWidth(30))
    host(Reading("icon spacing", \.labelIconToTitleSpacing).labelIconToTitleSpacing(3))
    host(Reading("affinity", \.textSelectionAffinity).textSelectionAffinity(.upstream))
    host(Reading("find disabled", \.findContext).findDisabled())
    host(Reading("replace disabled", \.findContext).replaceDisabled())
    host(Reading("writing tools", \.writingToolsBehavior).writingToolsBehavior(.limited))
    host(Reading("scrolling", \.isScrollEnabled).scrollDisabled(true))
    host(Reading("scrolling again", \.isScrollEnabled).scrollDisabled(false).scrollDisabled(true))
    host(Reading("indicators", \.verticalScrollIndicatorVisibility) { "\($0 == .hidden) \($0 == .never)" }.scrollIndicators(.never, axes: .vertical))
    host(Reading("other indicators", \.horizontalScrollIndicatorVisibility) { "\($0 == .automatic)" }.scrollIndicators(.never, axes: .vertical))
    host(Reading("menu order", \.menuOrder) { "\($0 == .automatic) \($0 == .fixed)" }.menuOrder(.fixed))
    host(Actions().refreshable { print("refreshing") }.renameAction { print("renaming") })
    host(Actions())
    host(Searched())
    let store = UserDefaults(suiteName: "org.finch.swiftui-modifiers-test")!
    store.set(7, forKey: "value")
    host(Stored().defaultAppStorage(store))
    print("store: \(store.integer(forKey: "value"))")
    store.removePersistentDomain(forName: "org.finch.swiftui-modifiers-test")

    // modifiers that take no room
    size("badge", box.badge(3))
    size("badge in a stack", VStack { box.badge("x"); box })
    size("presentation", box.presentationBackground(.red).presentationCornerRadius(3).presentationContentInteraction(.scrolls))
    size("window", box.containerBackground(.blue, for: .window).toolbar(removing: .title).windowMinimizeBehavior(.disabled))
    size("rows", box.moveDisabled(true).deleteDisabled(true).typeSelectEquivalent("a"))
    size("pointer", box.pointerStyle(.link).pointerVisibility(.hidden))
    size("mirrored", box.layoutDirectionBehavior(.mirrors))
    size("dragged", box.draggable("a").dropDestination(for: String.self) { _, _ in true })
    size("alternate", box.modifierKeyAlternate(.option) { box.frame(width: 90) })
    size("focus", box.focusSection().onMoveCommand { _ in }.onCommand(Selector(("x:"))) {})
    size("object", box.focusedObject(Model()).focusedSceneObject(Model()))
    size("dialog", box.dialogIcon(nil).dialogSeverity(.critical).fileDialogMessage("a").fileDialogDefaultDirectory(nil))
    size("files", box.fileImporter(isPresented: .constant(false), allowedContentTypes: [.text]) { _ in }.fileMover(isPresented: .constant(false), file: nil) { _ in })
    size("find", box.findNavigator(isPresented: .constant(false)))
    size("feedback", box.sensoryFeedback(.alignment, trigger: 1))
    size("gestures", box.gesture(MagnifyGesture().simultaneously(with: RotateGesture())))
    size("searched", box.searchable(text: .constant("")))
    for (name, control) in [("mini", ControlSize.mini), ("small", .small), ("regular", .regular), ("large", .large), ("extra large", .extraLarge)] {
        size("\(name) bordered button", Button {} label: { box }.buttonStyle(.bordered).controlSize(control))
        size("\(name) glass button", Button {} label: { box }.buttonStyle(.glass).controlSize(control))
    }
    size("prominent glass button", Button {} label: { box }.buttonStyle(.glassProminent))

    // the Touch Bar's (Macs without one lay a view out as if it had none)
    size("a touch bar", box.touchBar { Button("One") {}.touchBarItemPresence(.required("one")).touchBarCustomizationLabel(Text("One")) })
    size("a named touch bar", box.touchBar(TouchBar(id: "bar") { box.touchBarItemPresence(.default("a")).touchBarItemPrincipal(); box.touchBarItemPresence(.optional("b")) }))
    size("a touch bar over several views", VStack(spacing: 7) { Group { box; box; box }.touchBar { Text("One") } })
    size("an item's presence", box.touchBarItemPresence(.optional("b")).touchBarItemPrincipal(false).padding(3))

    // split views
    panes("two", HSplitView { Pane(name: "a"); Pane(name: "b") }, width: 201, height: 100)
    panes("limited", HSplitView { Pane(name: "a").frame(minWidth: 50, maxWidth: 60); Pane(name: "b").frame(minWidth: 40) }, width: 201, height: 100)
    panes("three", VSplitView { Pane(name: "a").frame(minHeight: 50); Pane(name: "b"); Pane(name: "c") }, width: 201, height: 302)
    size("a split view", HSplitView { box; box })

    // previews
    for preview in Previewed._allPreviews + Grouped._allPreviews {
        print("preview \(preview.id): \(preview.displayName ?? "-") \(preview.device?.rawValue ?? "-") \(preview.layout) \(preview.interfaceOrientation.id)")
    }
    print("orientations: \(InterfaceOrientation.allCases.map(\.id))")

    selections()
}
