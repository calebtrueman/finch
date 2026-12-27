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
    print("scenes")
    scenes()
    print("previews")
    print(" ", type(of: Preview("Name", traits: .modifier(Tinted()), .sizeThatFitsLayout) { Text("a") }))
}
