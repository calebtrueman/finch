// SPDX-License-Identifier: MIT OR Apache-2.0
//
// Where and how a scene's windows open, to Apple's interface: placements, launch and
// restoration behaviours, roles, utility windows, and the buttons and menus about windows.

import AppKit
public import Foundation
public import SwiftUICore

// MARK: - Placements

@available(macOS 15.0, *)
public struct WindowPlacement: Equatable {
    var point: CGPoint?
    var anchor: UnitPoint?
    var width: CGFloat?
    var height: CGFloat?

    public init(_ position: CGPoint? = nil, size: CGSize? = nil) {
        point = position
        width = size?.width
        height = size?.height
    }

    public init(x: CGFloat? = nil, y: CGFloat? = nil, width: CGFloat? = nil, height: CGFloat? = nil) {
        if x != nil || y != nil { point = CGPoint(x: x ?? 0, y: y ?? 0) }
        self.width = width
        self.height = height
    }

    public init(_ position: UnitPoint, size: CGSize? = nil) {
        self.init(position, width: size?.width, height: size?.height)
    }

    public init(_ position: UnitPoint, width: CGFloat? = nil, height: CGFloat? = nil) {
        anchor = position
        self.width = width
        self.height = height
    }
}

@available(*, unavailable) extension WindowPlacement: Sendable {}

@available(macOS 15.0, *)
public struct DisplayProxy: Equatable {
    public let bounds: CGRect
    public let safeAreaInsets: EdgeInsets
    public let visibleRect: CGRect

    /// The screen in its own space, from its top left corner.
    @MainActor
    init(_ screen: NSScreen?) {
        let frame = screen?.frame ?? .zero, visible = screen?.visibleFrame ?? .zero
        bounds = CGRect(origin: .zero, size: frame.size)
        visibleRect = CGRect(x: visible.minX - frame.minX, y: frame.maxY - visible.maxY, width: visible.width, height: visible.height)
        safeAreaInsets = EdgeInsets(top: visibleRect.minY, leading: visibleRect.minX, bottom: frame.height - visibleRect.maxY,
                                    trailing: frame.width - visibleRect.maxX)
    }
}

@available(macOS 15.0, *)
public struct WindowPlacementContext {
    var _defaultDisplay: DisplayProxy
    public var defaultDisplay: DisplayProxy { _defaultDisplay }

    init(defaultDisplay: DisplayProxy) { _defaultDisplay = defaultDisplay }
}

@available(*, unavailable) extension WindowPlacementContext: Sendable {}

/// The content of a window about to open, to measure.
@available(macOS 15.0, *)
public struct WindowLayoutRoot {
    var measure: (ProposedViewSize) -> CGSize

    public func sizeThatFits(_ proposal: ProposedViewSize) -> CGSize { measure(proposal) }
}

@available(*, unavailable) extension WindowLayoutRoot: Sendable {}

@available(macOS 15.0, *)
public struct WindowIdealSize: Sendable {
    enum Kind { case automatic, fitToContent, maximum }
    var kind: Kind

    public static let automatic = WindowIdealSize(kind: .automatic)
    public static let fitToContent = WindowIdealSize(kind: .fitToContent)
    public static let maximum = WindowIdealSize(kind: .maximum)
}

// MARK: - Behaviours

@available(macOS 15.0, *)
public struct SceneLaunchBehavior: Sendable {
    enum Kind { case automatic, presented, suppressed }
    var kind: Kind

    public static let automatic = SceneLaunchBehavior(kind: .automatic)
    public static let presented = SceneLaunchBehavior(kind: .presented)
    public static let suppressed = SceneLaunchBehavior(kind: .suppressed)
}

@available(macOS 15.0, *)
public struct SceneRestorationBehavior: Sendable {
    var isDisabled: Bool

    public static let automatic = SceneRestorationBehavior(isDisabled: false)
    public static let disabled = SceneRestorationBehavior(isDisabled: true)
}

@available(macOS 15.0, *)
public struct WindowManagerRole: Sendable {
    enum Kind { case automatic, principal, associated }
    var kind: Kind

    public static let automatic = WindowManagerRole(kind: .automatic)
    public static let principal = WindowManagerRole(kind: .principal)
    public static let associated = WindowManagerRole(kind: .associated)
}

@available(macOS 14.0, *)
public struct DismissBehavior: Sendable {
    enum Role { case interactive, destructive }
    var role: Role

    public static let interactive = DismissBehavior(role: .interactive)
    public static let destructive = DismissBehavior(role: .destructive)
}

/// Work the system wakes an app for. Finch doesn't start apps for a finished URL session, so
/// the action runs with none.
@available(macOS 13.0, *)
public struct BackgroundTask<Request, Response>: Sendable {}

@available(macOS 13.0, *)
extension BackgroundTask {
    public static var urlSession: BackgroundTask<String, Void> { .init() }
    public static func urlSession(_ identifier: String) -> BackgroundTask<Void, Void> { .init() }
    public static func urlSession(matching: @escaping @Sendable (String) -> Bool) -> BackgroundTask<String, Void> { .init() }
}

@available(macOS 13.0, *)
extension Scene {
    @available(macOS 15.0, *)
    nonisolated public func defaultWindowPlacement(_ makePlacement: @escaping (_ content: WindowLayoutRoot, _ context: WindowPlacementContext)
        -> WindowPlacement) -> some Scene { _finchWindowOptions { $0.placement = makePlacement } }

    /// Where Zoom takes the window.
    @available(macOS 15.0, *)
    nonisolated public func windowIdealPlacement(_ makePlacement: @escaping (_ content: WindowLayoutRoot, _ context: WindowPlacementContext)
        -> WindowPlacement) -> some Scene { _finchWindowOptions { $0.idealPlacement = makePlacement } }

    @available(macOS 15.0, *)
    nonisolated public func windowIdealSize(_ idealSize: WindowIdealSize) -> some Scene { _finchWindowOptions { $0.idealSize = idealSize } }

    @available(macOS 15.0, *)
    nonisolated public func defaultLaunchBehavior(_ behavior: SceneLaunchBehavior) -> some Scene { _finchWindowOptions { $0.launch = behavior } }

    @available(macOS 15.0, *)
    nonisolated public func restorationBehavior(_ behavior: SceneRestorationBehavior) -> some Scene { _finchWindowOptions { $0.restoration = behavior } }

    @available(macOS 15.0, *)
    nonisolated public func windowManagerRole(_ role: WindowManagerRole) -> some Scene { _finchWindowOptions { $0.role = role } }

    nonisolated public func backgroundTask<D, R>(_ task: BackgroundTask<D, R>, action: @escaping @Sendable (D) async -> R) -> some Scene
        where D: Sendable, R: Sendable { self }

    /// A Mac's menu bar and Dock aren't the scene's to hide.
    nonisolated public func persistentSystemOverlays(_ preferredVisibility: Visibility) -> some Scene { self }

    nonisolated public func defaultAppStorage(_ store: UserDefaults) -> some Scene { transformEnvironment(\._finchDefaultStore) { $0 = store } }

    nonisolated public func dialogIcon(_ icon: Image?) -> some Scene { transformEnvironment(\._finchDialogOptions) { $0.icon = icon } }

    nonisolated public func dialogSeverity(_ severity: DialogSeverity) -> some Scene {
        transformEnvironment(\._finchDialogOptions) { $0.severity = severity }
    }

    nonisolated public func dialogSuppressionToggle(_ titleKey: LocalizedStringKey, isSuppressed: Binding<Bool>) -> some Scene {
        dialogSuppressionToggle(Text(titleKey), isSuppressed: isSuppressed)
    }

    @_disfavoredOverload
    nonisolated public func dialogSuppressionToggle(_ titleResource: LocalizedStringResource, isSuppressed: Binding<Bool>) -> some Scene {
        dialogSuppressionToggle(Text(titleResource), isSuppressed: isSuppressed)
    }

    @_disfavoredOverload
    nonisolated public func dialogSuppressionToggle<S>(_ title: S, isSuppressed: Binding<Bool>) -> some Scene where S: StringProtocol {
        dialogSuppressionToggle(Text(title), isSuppressed: isSuppressed)
    }

    nonisolated public func dialogSuppressionToggle(_ label: Text, isSuppressed: Binding<Bool>) -> some Scene {
        transformEnvironment(\._finchDialogOptions) { $0.suppression = (label, isSuppressed) }
    }

    nonisolated public func dialogSuppressionToggle(isSuppressed: Binding<Bool>) -> some Scene {
        transformEnvironment(\._finchDialogOptions) { $0.suppression = (nil, isSuppressed) }
    }
}

// MARK: - Utility windows

/// One floating window for the app's tools, shown and hidden from the View menu.
@available(macOS 15.0, *)
public struct UtilityWindow<Content>: Scene where Content: View {
    var title: Text
    var id: String
    var content: Content

    public init(_ title: Text, id: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.id = id
        self.content = content()
    }

    public init(_ titleKey: LocalizedStringKey, id: String, @ViewBuilder content: () -> Content) {
        self.init(Text(titleKey), id: id, content: content)
    }

    @_disfavoredOverload
    public init(_ titleResource: LocalizedStringResource, id: String, @ViewBuilder content: () -> Content) {
        self.init(Text(titleResource), id: id, content: content)
    }

    @_disfavoredOverload
    public init<S>(_ title: S, id: String, @ViewBuilder content: () -> Content) where S: StringProtocol {
        self.init(Text(title), id: id, content: content)
    }

    @MainActor
    @preconcurrency
    public var body: some Scene {
        let title = title, id = id
        return Window(title, id: id) { content }
            .commands {
                CommandGroup(before: .toolbar) {
                    Button { WindowVisibilityToggle<DefaultWindowVisibilityToggleLabel>.toggle(id) } label: { title }
                }
            }
            ._finchWindowOptions {
                $0.isUtility = true
                if $0.launch.kind == .automatic { $0.launch = .suppressed }
            }
    }
}

@available(*, unavailable) extension UtilityWindow: Sendable {}

@available(macOS 15.0, *)
public struct WindowVisibilityToggle<Label>: View where Label: View {
    var windowID: String
    var label: Label

    public init(windowID: String) where Label == DefaultWindowVisibilityToggleLabel {
        self.windowID = windowID
        label = DefaultWindowVisibilityToggleLabel(isOpen: MainActor.assumeIsolated { _FinchWindows.isOpen(id: windowID) })
    }

    @MainActor
    @preconcurrency
    public var body: some View {
        Button { Self.toggle(windowID) } label: { label }
    }

    @MainActor
    static func toggle(_ id: String) {
        if _FinchWindows.isOpen(id: id) { _FinchWindows.close(id: id) } else { _FinchWindows.open(id: id) }
    }
}

@available(*, unavailable) extension WindowVisibilityToggle: Sendable {}

@available(macOS 15.0, *)
public struct DefaultWindowVisibilityToggleLabel: View {
    var isOpen: Bool

    @MainActor
    @preconcurrency
    public var body: some View { Text(verbatim: isOpen ? "Hide Window" : "Show Window") }
}

@available(*, unavailable) extension DefaultWindowVisibilityToggleLabel: Sendable {}

@available(macOS 13.0, *)
public struct RenameButton<Label>: View where Label: View {
    var label: Label
    @Environment(\.rename) private var rename

    public init() where Label == SwiftUI.Label<Text, Image> { label = SwiftUI.Label("Rename", systemImage: "pencil") }

    @MainActor
    @preconcurrency
    public var body: some View {
        Button { rename?() } label: { label }.disabled(rename == nil)
    }
}

@available(*, unavailable) extension RenameButton: Sendable {}

// MARK: - Commands

@MainActor private func _finchSend(_ action: String, tag: Int = 0) {
    let item = NSMenuItem()
    item.tag = tag
    NSApp.sendAction(Selector((action)), to: nil, from: item)
}

/// A command that sends an AppKit action to the focused view.
private func _finchCommand(_ title: String, _ action: String, tag: Int = 0) -> some View {
    Button(action: { MainActor.assumeIsolated { _finchSend(action, tag: tag) } }, label: { Text(verbatim: title) })
}

@available(macOS 11.0, *)
public struct ToolbarCommands: Commands {
    public init() {}

    @MainActor
    @preconcurrency
    public var body: some Commands {
        CommandGroup(replacing: .toolbar) {
            _finchCommand("Show Toolbar", "toggleToolbarShown:").keyboardShortcut("t", modifiers: [.command, .option])
            _finchCommand("Customize Toolbar…", "runToolbarCustomizationPalette:")
        }
    }
}

@available(*, unavailable) extension ToolbarCommands: Sendable {}

@available(macOS 14.0, *)
public struct InspectorCommands: Commands {
    public init() {}

    @MainActor
    @preconcurrency
    public var body: some Commands {
        CommandGroup(after: .sidebar) {
            _finchCommand("Show Inspector", "toggleInspector:").keyboardShortcut("i", modifiers: [.command, .control])
        }
    }
}

@available(*, unavailable) extension InspectorCommands: Sendable {}

/// Taking photos with a nearby phone, which Finch doesn't have: no items, as Apple's with no
/// device near.
@available(macOS 12.0, *)
public struct ImportFromDevicesCommands: Commands {
    public init() {}

    @MainActor
    @preconcurrency
    public var body: some Commands { EmptyCommands() }
}

@available(*, unavailable) extension ImportFromDevicesCommands: Sendable {}

@available(macOS 13.0, *)
public struct PrintingCommands: Commands {
    public init() {}

    @MainActor
    @preconcurrency
    public var body: some Commands {
        CommandGroup(replacing: .printItem) {
            _finchCommand("Page Setup…", "runPageLayout:").keyboardShortcut("p", modifiers: [.command, .shift])
            _finchCommand("Print…", "print:").keyboardShortcut("p")
        }
    }
}

@available(macOS 11.0, *)
public struct TextEditingCommands: Commands {
    public init() {}

    @MainActor
    @preconcurrency
    public var body: some Commands {
        CommandGroup(replacing: .textEditing) {
            Menu("Find") {
                _finchCommand("Find…", "performTextFinderAction:", tag: 1).keyboardShortcut("f")
                _finchCommand("Find and Replace…", "performTextFinderAction:", tag: 12).keyboardShortcut("f", modifiers: [.command, .option])
                _finchCommand("Find Next", "performTextFinderAction:", tag: 2).keyboardShortcut("g")
                _finchCommand("Find Previous", "performTextFinderAction:", tag: 3).keyboardShortcut("g", modifiers: [.command, .shift])
                _finchCommand("Use Selection for Find", "performTextFinderAction:", tag: 7).keyboardShortcut("e")
                _finchCommand("Jump to Selection", "centerSelectionInVisibleArea:").keyboardShortcut("j")
            }
            Menu("Spelling and Grammar") {
                _finchCommand("Show Spelling and Grammar", "showGuessPanel:").keyboardShortcut(":")
                _finchCommand("Check Document Now", "checkSpelling:").keyboardShortcut(";")
                Divider()
                _finchCommand("Check Spelling While Typing", "toggleContinuousSpellChecking:")
                _finchCommand("Check Grammar With Spelling", "toggleGrammarChecking:")
                _finchCommand("Correct Spelling Automatically", "toggleAutomaticSpellingCorrection:")
            }
            Menu("Substitutions") {
                _finchCommand("Show Substitutions", "orderFrontSubstitutionsPanel:")
                Divider()
                _finchCommand("Smart Copy/Paste", "toggleSmartInsertDelete:")
                _finchCommand("Smart Quotes", "toggleAutomaticQuoteSubstitution:")
                _finchCommand("Smart Dashes", "toggleAutomaticDashSubstitution:")
                _finchCommand("Smart Links", "toggleAutomaticLinkDetection:")
                _finchCommand("Text Replacement", "toggleAutomaticTextReplacement:")
            }
            Menu("Transformations") {
                _finchCommand("Make Upper Case", "uppercaseWord:")
                _finchCommand("Make Lower Case", "lowercaseWord:")
                _finchCommand("Capitalize", "capitalizeWord:")
            }
            Menu("Speech") {
                _finchCommand("Start Speaking", "startSpeaking:")
                _finchCommand("Stop Speaking", "stopSpeaking:")
            }
        }
    }
}

@available(*, unavailable) extension TextEditingCommands: Sendable {}

@available(macOS 11.0, *)
public struct TextFormattingCommands: Commands {
    public init() {}

    @MainActor
    @preconcurrency
    public var body: some Commands {
        CommandMenu(Text(verbatim: "Format")) {
            Menu("Font") {
                _finchCommand("Show Fonts", "orderFrontFontPanel:").keyboardShortcut("t")
                // font traits by the font manager's tags
                _finchCommand("Bold", "addFontTrait:", tag: 2).keyboardShortcut("b")
                _finchCommand("Italic", "addFontTrait:", tag: 1).keyboardShortcut("i")
                _finchCommand("Underline", "underline:").keyboardShortcut("u")
                Divider()
                _finchCommand("Bigger", "modifyFont:", tag: 3).keyboardShortcut("+")
                _finchCommand("Smaller", "modifyFont:", tag: 4).keyboardShortcut("-")
                Divider()
                _finchCommand("Show Colors", "orderFrontColorPanel:").keyboardShortcut("c", modifiers: [.command, .shift])
                Divider()
                _finchCommand("Copy Style", "copyFont:").keyboardShortcut("c", modifiers: [.command, .option])
                _finchCommand("Paste Style", "pasteFont:").keyboardShortcut("v", modifiers: [.command, .option])
            }
            Menu("Text") {
                _finchCommand("Align Left", "alignLeft:").keyboardShortcut("{")
                _finchCommand("Center", "alignCenter:").keyboardShortcut("|")
                _finchCommand("Justify", "alignJustified:")
                _finchCommand("Align Right", "alignRight:").keyboardShortcut("}")
                Divider()
                _finchCommand("Show Ruler", "toggleRuler:")
                _finchCommand("Copy Ruler", "copyRuler:").keyboardShortcut("c", modifiers: [.command, .control])
                _finchCommand("Paste Ruler", "pasteRuler:").keyboardShortcut("v", modifiers: [.command, .control])
            }
        }
    }
}

@available(*, unavailable) extension TextFormattingCommands: Sendable {}
