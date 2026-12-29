// SPDX-License-Identifier: MIT OR Apache-2.0
// What a hosting view tells its content and AppKit: the user's accessibility display options, and
// when a change of them is seen; where the first and last lines of text are; which menu commands
// are valid; an app's scenes in a hosting representation.
import AppKit
import SwiftUI

/// The options as the workspace gives them, which the test sets.
nonisolated(unsafe) var optionsAreOn = false

struct Options: View {
    @Environment(\.accessibilityReduceMotion) var a
    @Environment(\.accessibilityReduceTransparency) var b
    @Environment(\.accessibilityDifferentiateWithoutColor) var c
    @Environment(\.accessibilityInvertColors) var d
    @Environment(\.colorSchemeContrast) var e
    @Environment(\.accessibilityShowButtonShapes) var f

    var body: some View { let _ = print("    options", a, b, c, d, e, f); Color.clear }
}

final class Item: NSObject, NSValidatedUserInterfaceItem {
    let action: Selector?, tag = 0
    init(_ action: String) { self.action = NSSelectorFromString(action) }
}

struct Focused<Content: View>: View {
    @FocusState var isFocused: Bool
    var content: Content
    var body: some View { content.focused($isFocused).onAppear { isFocused = true } }
}

/// Views that are animatable themselves: SwiftUI gives their bodies the values on the way.
nonisolated(unsafe) var seen: [Double] = []
struct Meter: View, Animatable {
    var value: Double
    nonisolated var animatableData: Double { get { value } set { value = newValue } }
    var body: some View { let _ = seen.append(value); Color.clear }
}
final class Switch: ObservableObject { @Published var isOn = false }
struct Metered: View {
    @ObservedObject var model: Switch
    var body: some View { Meter(value: model.isOn ? 1 : 0) }
}
struct Mixed: View, @preconcurrency Animatable, ShapeStyle {
    var width: Double
    var animatableData: Double { get { width } set { width = newValue } }
    var body: some View { Color.clear.frame(width: width, height: 7) }
    func resolve(in environment: EnvironmentValues) -> Color { .red }
}

/// Which points along the middle of a button press it.
struct Backed: ButtonStyle { func makeBody(configuration: Configuration) -> some View { configuration.label.background(.blue) } }
struct Bare: ButtonStyle { func makeBody(configuration: Configuration) -> some View { configuration.label } }
/// A window that stays off the screen with a title bar too.
final class Unseen: NSWindow {
    override func constrainFrameRect(_ frame: NSRect, to screen: NSScreen?) -> NSRect { frame }
}

/// Across a button from the left, what it is pressed at, in a window with or without a title bar.
@MainActor func pressed(_ name: String, titled: Bool = false, _ button: (@escaping () -> Void) -> some View) {
    var count = 0, row = ""
    let window = Unseen(contentRect: NSRect(x: -5000, y: -5000, width: titled ? 200 : 100, height: 60), styleMask: titled ? .titled : .borderless,
                        backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.alphaValue = 0
    let view = NSHostingView(rootView: button { count += 1 }.frame(width: 100, height: 60).frame(maxWidth: .infinity, alignment: .leading))
    window.contentView = view
    window.orderFrontRegardless()
    turn(view)
    for x in stride(from: 2, to: 100, by: 8) {
        count = 0
        func event(_ type: NSEvent.EventType) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: 30), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
        }
        // a control may wait for the end of the press in its own loop
        NSApp.postEvent(event(.leftMouseUp), atStart: false)
        window.sendEvent(event(.leftMouseDown))
        if let up = NSApp.nextEvent(matching: .leftMouseUp, until: Date(), inMode: .default, dequeue: true) { window.sendEvent(up) }
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02))
        row += count == 0 ? "." : "\(count)"
    }
    window.orderOut(nil)
    print("  \(name): \(row)")
}

@MainActor func turn(_ view: NSView) {
    for _ in 0..<3 {
        view.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.03))
    }
}

@MainActor func host<Content: View>(_ content: Content, width: CGFloat = 200, height: CGFloat = 100) -> NSHostingView<Content> {
    let view = NSHostingView(rootView: content)
    view.frame = NSRect(x: 0, y: 0, width: width, height: height)
    let window = NSWindow(contentRect: view.frame, styleMask: .borderless, backing: .buffered, defer: true)
    window.isReleasedWhenClosed = false
    window.contentView = view
    turn(view)
    return view
}

@MainActor func displayOptions() {
    print("display options")
    for name in ["ReduceMotion", "ReduceTransparency", "DifferentiateWithoutColor", "InvertColors", "IncreaseContrast"] {
        let answer: @convention(block) (AnyObject) -> Bool = { _ in optionsAreOn }
        method_setImplementation(class_getInstanceMethod(NSWorkspace.self, NSSelectorFromString("accessibilityDisplayShould" + name))!,
                                 imp_implementationWithBlock(answer))
    }
    print("  off")
    let view = host(Options())
    optionsAreOn = true
    print("  on, silently")
    turn(view)
    print("  told")
    NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: NSWorkspace.shared)
    turn(view)
    print("  a new view")
    let another = host(Options())
    print("  the view's own")
    let own = host(Options().environment(\._accessibilityReduceMotion, false))
    print("  rendered as an image")
    _ = ImageRenderer(content: Options().frame(width: 5, height: 5)).cgImage
    print("  off again")
    optionsAreOn = false
    NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: NSWorkspace.shared)
    for view in [view, another, own] { turn(view) }
}

@MainActor func text<Content: View>(_ name: String, _ content: Content, width: CGFloat = 200, height: CGFloat = 100) {
    let view = host(content, width: width, height: height)
    // (whole points: the fonts aren't the same)
    func say(_ value: CGFloat) -> String { value < 1e-100 && value > 0 ? "none" : String(format: "%.0f", value) }
    print("  \(name): center", view.firstTextLineCenter.map(say) ?? "nil", "first", say(view.firstBaselineOffsetFromTop), "last", say(view.lastBaselineOffsetFromBottom))
}

let commands = ["copy:", "cut:", "paste:", "delete:", "selectAll:", "undo:", "print:", "performClose:", "nonsense:"]

@MainActor func menus<Content: View>(_ name: String, _ content: Content) {
    let view = host(content)
    print("  \(name):", commands.filter { view.validateUserInterfaceItem(Item($0)) })
}

/// Which commands keys and AppKit's own command methods come to, with the keyboard in the view.
@MainActor func keys<Content: View>(_ name: String, _ content: Content, by selectors: Bool = false) {
    let view = host(content)
    print("  \(name)")
    func said(_ what: String, _ action: () -> Void) {
        heard = []
        action()
        if !heard.isEmpty { print("    \(what):", heard.joined(separator: " ")) }
    }
    if selectors {
        for name in ["cancelOperation:", "moveUp:", "moveDown:", "moveLeft:", "moveRight:", "moveUpAndModifySelection:", "delete:", "deleteBackward:",
                     "deleteForward:", "deleteWordBackward:", "insertNewline:", "nonsense:"] {
            let selector = NSSelectorFromString(name)
            said(name + (view.responds(to: selector) ? " (responds)" : "")) { view.doCommand(by: selector) }
        }
    }
    let modifiers: [(String, NSEvent.ModifierFlags)] = [("", []), ("shift ", .shift), ("option ", .option), ("command ", .command)]
    for (prefix, flags) in modifiers {
        for (name, code, characters) in [("escape", 53, "\u{1b}"), ("up", 126, "\u{F700}"), ("left", 123, "\u{F702}"), ("delete", 51, "\u{7f}"),
                                         ("forward delete", 117, "\u{F728}"), ("a", 0, "a"), ("return", 36, "\r")] as [(String, UInt16, String)] {
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: view.window!.windowNumber,
                                         context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!
            said(prefix + name) { view.window!.sendEvent(event) }
        }
    }
}

nonisolated(unsafe) var heard: [String] = []

struct Shown: View {
    @Environment(\.supportsMultipleWindows) var multiple
    @Environment(\.isUserAuthenticationEnabled) var authentication
    @Environment(\.remoteDeviceIdentifier) var device
    var body: some View { let _ = print("    multiple windows", multiple, "authentication", authentication, "device", device == nil); Color.clear }
}

/// SwiftUI scenes in an app that isn't SwiftUI's.
@MainActor func scenes() {
    func windows() -> [String] { NSApp.windows.compactMap { $0.identifier?.rawValue } }
    _ = host(Shown())
    let scenes = NSHostingSceneRepresentation {
        Window("Extra", id: "extra") { Shown() }
        Settings { Text("settings") }
    }
    print("  made", windows(), scenes.environment.supportsMultipleWindows)
    NSApp.addSceneRepresentation(scenes)
    print("  added", windows(), scenes.environment.supportsMultipleWindows)
}

@Observable final class Width {
    var width = 1.0
}

struct Wide: View {
    var model: Width
    var height = 10.0
    var body: some View { Color.red.frame(width: 10 * model.width, height: height) }
}

nonisolated(unsafe) var observed = 0

/// Who is told that a renderer's image would be another now.
@MainActor func renderers() {
    for isEnabled in [false, true] {
        let model = Width(), renderer = ImageRenderer(content: Wide(model: model))
        print("  observation", renderer.isObservationEnabled, "then", isEnabled)
        renderer.isObservationEnabled = isEnabled
        var willChange = 0
        let sink = renderer.objectWillChange.sink { willChange += 1 }
        func after(_ what: String, reading read: () -> Void, _ change: () -> Void) {
            (observed, willChange) = (0, 0)
            withObservationTracking(read) { observed += 1 }
            change()
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))
            print("    \(what): observed \(observed), will change \(willChange)")
        }
        after("the model, not yet rendered", reading: {}) { model.width = 2 }
        after("the model", reading: { _ = renderer.cgImage }) { model.width = 3 }
        renderer.content = Wide(model: model, height: 20)
        print("    other content:", renderer.cgImage?.height ?? 0)
        after("nothing", reading: { _ = renderer.cgImage }) {}
        after("the proposed size", reading: { _ = renderer.cgImage }) { renderer.proposedSize = .init(width: 5, height: 5) }
        sink.cancel()
    }
}

/// An AppKit view that takes the keyboard.
struct Keyed: NSViewRepresentable {
    final class View: NSView {
        override var acceptsFirstResponder: Bool { true }
    }

    func makeNSView(context: Context) -> View { View() }
    func updateNSView(_ view: View, context: Context) {}
}

struct Changing: View {
    var width: Width
    var body: some View {
        let width = width.width
        Keyed().frame(width: 20, height: 20).onDeleteCommand(perform: width > 1 ? { print("  deleted at", width) } : nil)
    }
}

struct Deleting: View {
    @State private var names = ["a", "b", "c"]
    @Bindable var chosen: Chosen
    var body: some View {
        List(selection: $chosen.name) {
            ForEach(names, id: \.self) { Text($0) }.onDelete { print("  delete", Array($0)); names.remove(atOffsets: $0) }
        }
    }
}

@Observable final class Chosen { var name: String? }

/// The commands around an AppKit view are the ones there are now.
@MainActor func changingCommands() {
    func inWindow(_ content: some View, _ use: (NSWindow, NSView, () -> Void) -> Void) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 200), styleMask: .titled, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let view = NSHostingView(rootView: content)
        window.contentView = view
        func settle() {
            for _ in 0..<3 {
                view.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
            }
        }
        settle()
        func all(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(all) }
        // (Apple's list has it in a table view, in scroll views that take it too)
        guard let focused = all(view).last(where: { $0.acceptsFirstResponder && $0 !== view }) else { return print("  nothing takes the keyboard") }
        window.makeFirstResponder(focused)
        use(window, focused, settle)
    }
    func delete(_ window: NSWindow, _ view: NSView) {
        view.interpretKeyEvents([NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                            characters: "\u{7f}", charactersIgnoringModifiers: "\u{7f}", isARepeat: false, keyCode: 51)!])
    }
    let width = Width()
    inWindow(Changing(width: width)) { window, view, settle in
        for step in 1...3 {
            width.width = Double(step)
            settle()
            delete(window, view)
        }
    }
    let chosen = Chosen()
    inWindow(Deleting(chosen: chosen)) { window, view, settle in
        for name in ["b", "a"] {
            chosen.name = name
            settle()
            delete(window, view)
            settle()
        }
    }
}

/// A page of a tab view, which counts how often it is made and comes and goes.
struct Page: View {
    nonisolated(unsafe) static var made = 0, came = 0, went = 0

    var body: some View {
        let _ = Page.made += 1
        Text("page").onAppear { Page.came += 1 }.onDisappear { Page.went += 1 }
    }
}

struct Pages: View {
    var width: Width
    @State private var custom = TabViewCustomization()

    var body: some View {
        TabView {
            Tab("Home", image: "none") { Page() }.customizationID("home")
            TabSection("Section") { Tab("Inner", image: "none") { Text("inner") } }
        }
        .tabViewStyle(.sidebarAdaptable)
        .tabViewCustomization($custom)
        .tabViewSidebarBottomBar { Button("Hide") { custom[tab: "home"].sidebarVisibility = .hidden } }
        .environment(\.controlSize, width.width > 1 ? .small : .regular)
    }
}

/// A tab's page is the same view when what is around it changes.
@MainActor func pages() {
    let width = Width(), window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 250), styleMask: .titled, backing: .buffered, defer: true)
    window.isReleasedWhenClosed = false
    let view = NSHostingView(rootView: Pages(width: width))
    window.contentView = view
    for step in 0..<4 {
        if step > 0 { width.width = Double(step) }
        for _ in 0..<3 {
            view.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        }
        print("  made \(Page.made), came \(Page.came), went \(Page.went)")
    }
}

/// A hosting view a nib has, by its class.
final class FromNib: NSHostingView<Text> {
    required init(rootView: Text) { super.init(rootView: rootView) }
    required init?(coder: NSCoder) { super.init(coder: coder, rootView: Text("from a nib")) }
}

@MainActor func decoded() throws {
    let data = try NSKeyedArchiver.archivedData(withRootObject: NSView(frame: NSRect(x: 5, y: 6, width: 70, height: 80)), requiringSecureCoding: false)
    let unarchiver = try NSKeyedUnarchiver(forReadingFrom: data)
    unarchiver.requiresSecureCoding = false
    unarchiver.setClass(FromNib.self, forClassName: "NSView")
    guard let view = unarchiver.decodeObject(forKey: NSKeyedArchiveRootObjectKey) as? FromNib else { return print("  not decoded") }
    print("  ", view.frame, view.fittingSize == NSHostingView(rootView: Text("from a nib")).fittingSize, view.fittingSize.width > 0)
}

struct Tinted: PreviewModifier {
    func body(content: Content, context: Void) -> some View { content.tint(.red) }
}

MainActor.assumeIsolated {
    _ = NSApplication.shared
    printImage()
    displayOptions()
    print("priorities", [NSLayoutConstraint.Orientation.horizontal, .vertical].map { axis in
        let view = NSHostingView(rootView: Text("a"))
        return [view.contentCompressionResistancePriority(for: axis).rawValue, view.contentHuggingPriority(for: axis).rawValue]
    })
    let flexible = host(ScrollView { Color.red.frame(idealWidth: 400, maxWidth: .infinity, minHeight: 10) })
    print("a flexible view keeps its window's size", flexible.frame.size, flexible.fittingSize)
    print("lines of text")
    text("text", Text("Text"))
    text("large", Text("Text").font(.largeTitle))
    text("three lines", Text("One\nTwo\nThree"))
    text("no text", Color.red)
    text("a stack", VStack(spacing: 0) { Color.red.frame(height: 20); Text("a"); Text("b") })
    text("beside", HStack { Text("a").font(.title); Text("b") })
    text("padded", Text("a").padding(.top, 30))
    text("a small view", Text("Text"), width: 50, height: 10)
    text("at the top", Text("a").frame(maxHeight: .infinity, alignment: .top))
    text("with a guide", Text("a").alignmentGuide(.firstTextBaseline) { _ in 3 })
    print("commands")
    menus("none", Text("a"))
    menus("nothing focused", Text("a").focusable().onDeleteCommand {})
    menus("focused", Focused(content: Text("a").focusable()).onCopyCommand { [] }.onDeleteCommand {})
    menus("no action", Focused(content: Text("a").focusable()).onDeleteCommand(perform: nil))
    menus("by selector", Focused(content: Text("a").focusable()).onCommand(#selector(NSResponder.selectAll(_:))) {}.onCommand(NSSelectorFromString("nonsense:")) {})
    menus("copyable", Focused(content: Text("a").focusable()).copyable(["a"]))
    print("commands by keys")
    let text = Focused(content: Text("a").focusable())
    keys("exit", text.onExitCommand { heard.append("exit") }, by: true)
    keys("move", text.onMoveCommand { heard.append("move \($0)") }, by: true)
    keys("delete", text.onDeleteCommand { heard.append("delete") }, by: true)
    keys("by selector", text.onCommand(NSSelectorFromString("moveUpAndModifySelection:")) { heard.append("selection") }
        .onCommand(NSSelectorFromString("nonsense:")) { heard.append("nonsense") }.onMoveCommand { heard.append("move \($0)") }, by: true)
    keys("the innermost", text.onExitCommand { heard.append("inner") }.onExitCommand { heard.append("outer") })
    keys("no action inside", text.onExitCommand(perform: nil).onExitCommand { heard.append("outer") })
    keys("disabled", text.onExitCommand { heard.append("exit") }.disabled(true))
    keys("the keyboard elsewhere", VStack { text; Text("b").onExitCommand { heard.append("exit") } })
    keys("nothing focused", Text("a").focusable().onExitCommand { heard.append("exit") }.onMoveCommand { heard.append("move \($0)") })
    keys("pressed first", text.onKeyPress { heard.append("press \($0.key.character.unicodeScalars.first!.value)"); return .ignored }
        .onMoveCommand { heard.append("move \($0)") })
    print("scenes")
    scenes()
    print("commands that change")
    changingCommands()
    print("a tab's page")
    pages()
    print("from a nib")
    do { try decoded() } catch { print("  \(error)") }
    print("image renderers")
    renderers()
    print("previews")
    print(" ", type(of: Preview("Name", traits: .modifier(Tinted()), .sizeThatFitsLayout) { Text("a") }))
    print("where buttons are pressed")
    let square = Rectangle().frame(width: 20, height: 20), roomy = square.padding(20), two = HStack(spacing: 30) { square; square }
    pressed("plain") { Button(action: $0) { roomy }.buttonStyle(.plain) }
    pressed("borderless") { Button(action: $0) { roomy }.buttonStyle(.borderless) }
    pressed("link") { Button(action: $0) { roomy }.buttonStyle(.link) }
    pressed("bordered") { Button(action: $0) { roomy }.buttonStyle(.bordered) }
    pressed("default") { Button(action: $0) { roomy } }
    pressed("plain with a shape") { Button(action: $0) { roomy.contentShape(Rectangle()) }.buttonStyle(.plain) }
    pressed("plain with two") { Button(action: $0) { two }.buttonStyle(.plain) }
    pressed("borderless with two") { Button(action: $0) { two }.buttonStyle(.borderless) }
    pressed("plain text") { Button(action: $0) { Text("a      b") }.buttonStyle(.plain) }
    pressed("its own style with a background") { Button(action: $0) { roomy }.buttonStyle(Backed()) }
    pressed("its own style") { Button(action: $0) { two }.buttonStyle(Bare()) }
    print("under a title bar")
    pressed("plain", titled: true) { Button(action: $0) { roomy }.buttonStyle(.plain) }
    pressed("borderless", titled: true) { Button(action: $0) { roomy }.buttonStyle(.borderless) }
    pressed("link", titled: true) { Button(action: $0) { roomy }.buttonStyle(.link) }
    pressed("bordered", titled: true) { Button(action: $0) { square }.buttonStyle(.bordered) }
    pressed("prominent", titled: true) { Button(action: $0) { square }.buttonStyle(.borderedProminent) }
    pressed("default", titled: true) { Button(action: $0) { square } }
    pressed("plain text", titled: true) { Button(action: $0) { Text("a      b") }.buttonStyle(.plain) }
    pressed("its own style", titled: true) { Button(action: $0) { two }.buttonStyle(Bare()) }
    print("animatable views")
    print(" ", NSHostingView(rootView: Mixed(width: 9)).fittingSize)
    for isAnimated in [false, true] {
        let model = Switch(), view = host(Metered(model: model))
        let window = NSWindow(contentRect: NSRect(x: -5000, y: -5000, width: 200, height: 100), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.contentView = view
        window.orderFrontRegardless()
        turn(view)
        seen = []
        if isAnimated { withAnimation(.linear(duration: 0.3)) { model.isOn = true } } else { model.isOn = true }
        let end = Date(timeIntervalSinceNow: 20)
        while seen.last != 1, Date() < end { view.needsDisplay = true; turn(view); view.displayIfNeeded() }
        print("  from 0 to", seen.last ?? -1, "in order", seen == seen.sorted(), "on the way", seen.contains { $0 > 0 && $0 < 1 })
        window.orderOut(nil)
    }
}
