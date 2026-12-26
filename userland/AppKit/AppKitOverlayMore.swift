// SPDX-License-Identifier: MIT OR Apache-2.0
// The smaller parts of AppKit's Swift overlay: frame-resize cursors' positions,
// @ViewLoading and @WindowLoading, palette menus, the screen's areas, old version numbers and OpenGL's options.
import AppKit
import OpenGL

// MARK: - Frame-resize cursors

@available(macOS 15.0, *)
extension NSCursor.FrameResizeDirection.Set {
  public func contains(_ member: NSCursor.FrameResizeDirection) -> Bool { contains(Self(member)) }

  @discardableResult
  public mutating func insert(_ newMember: __owned NSCursor.FrameResizeDirection) -> (inserted: Bool, memberAfterInsert: NSCursor.FrameResizeDirection) {
    let inserted = !contains(newMember)
    formUnion(Self(newMember))
    return (inserted, newMember)
  }

  @discardableResult
  public mutating func remove(_ member: NSCursor.FrameResizeDirection) -> NSCursor.FrameResizeDirection? {
    guard contains(member) else { return nil }
    subtract(Self(member))
    return member
  }

  @discardableResult
  public mutating func update(with newMember: __owned NSCursor.FrameResizeDirection) -> NSCursor.FrameResizeDirection? {
    insert(newMember).inserted ? nil : newMember
  }
}

@available(macOS 15.0, *)
extension NSCursor.FrameResizePosition : CaseIterable {
  public static var allCases: [NSCursor.FrameResizePosition] {
    [.top, .left, .bottom, .right, .topLeft, .topRight, .bottomLeft, .bottomRight]
  }
  public typealias AllCases = [NSCursor.FrameResizePosition]
}

@available(macOS 15.0, *)
extension NSCursor.FrameResizePosition {
  public static func leading(relativeTo layoutDirection: NSUserInterfaceLayoutDirection) -> Self { layoutDirection == .rightToLeft ? .right : .left }
  public static func trailing(relativeTo layoutDirection: NSUserInterfaceLayoutDirection) -> Self { layoutDirection == .rightToLeft ? .left : .right }
  public static func topLeading(relativeTo layoutDirection: NSUserInterfaceLayoutDirection) -> Self { layoutDirection == .rightToLeft ? .topRight : .topLeft }
  public static func topTrailing(relativeTo layoutDirection: NSUserInterfaceLayoutDirection) -> Self { layoutDirection == .rightToLeft ? .topLeft : .topRight }
  public static func bottomLeading(relativeTo layoutDirection: NSUserInterfaceLayoutDirection) -> Self { layoutDirection == .rightToLeft ? .bottomRight : .bottomLeft }
  public static func bottomTrailing(relativeTo layoutDirection: NSUserInterfaceLayoutDirection) -> Self { layoutDirection == .rightToLeft ? .bottomLeft : .bottomRight }
}

// MARK: - @ViewLoading

@available(macOS 13.3, *)
extension NSViewController {
  /// A property that loading the view sets: reading it loads the view first.
  @propertyWrapper public struct ViewLoading<Value> {
    private var _value: Value?

    @available(*, unavailable, message: "@NSViewController.ViewLoading can only be used on subclasses of NSViewController")
    public var wrappedValue: Value {
      get { fatalError() }
      set { fatalError() }
    }

    public init() { _value = nil }
    public init(wrappedValue: Value) { _value = wrappedValue }

    public static subscript<EnclosingSelf>(
      _enclosingInstance observed: EnclosingSelf,
      wrapped wrappedKeyPath: ReferenceWritableKeyPath<EnclosingSelf, Value>,
      storage storageKeyPath: ReferenceWritableKeyPath<EnclosingSelf, NSViewController.ViewLoading<Value>>
    ) -> Value where EnclosingSelf : NSViewController {
      get {
        MainActor.assumeIsolated { observed.loadViewIfNeeded() }
        guard let value = observed[keyPath: storageKeyPath]._value else {
          fatalError("The view of \(observed) was loaded, but the @ViewLoading property \(wrappedKeyPath) wasn't set")
        }
        return value
      }
      set { observed[keyPath: storageKeyPath]._value = newValue }
    }
  }
}

// MARK: - @WindowLoading

@available(macOS 13.3, *)
extension NSWindowController {
  /// A property that loading the window sets: reading it loads the window first.
  @propertyWrapper public struct WindowLoading<Value> {
    private var _value: Value?

    @available(*, unavailable, message: "@NSWindowController.WindowLoading can only be used on subclasses of NSWindowController")
    public var wrappedValue: Value {
      get { fatalError() }
      set { fatalError() }
    }

    public init() { _value = nil }
    public init(wrappedValue: Value) { _value = wrappedValue }

    public static subscript<EnclosingSelf>(
      _enclosingInstance observed: EnclosingSelf,
      wrapped wrappedKeyPath: ReferenceWritableKeyPath<EnclosingSelf, Value>,
      storage storageKeyPath: ReferenceWritableKeyPath<EnclosingSelf, NSWindowController.WindowLoading<Value>>
    ) -> Value where EnclosingSelf : NSWindowController {
      get {
        MainActor.assumeIsolated { _ = observed.window }
        guard let value = observed[keyPath: storageKeyPath]._value else {
          fatalError("The window of \(observed) was loaded, but the @WindowLoading property \(wrappedKeyPath) wasn't set")
        }
        return value
      }
      set { observed[keyPath: storageKeyPath]._value = newValue }
    }
  }
}

// MARK: - Menus

@available(macOS 14.0, *)
extension NSMenu {
  public static func palette(colors: [NSColor], titles: [String] = [], template: NSImage? = nil, onSelectionChange: ((NSMenu) -> Void)? = nil) -> NSMenu {
    guard let template else { return __paletteMenu(with: colors, titles: titles, selectionHandler: onSelectionChange) }
    return __paletteMenu(with: colors, titles: titles, templateImage: template, selectionHandler: onSelectionChange)
  }
}

// MARK: - Pop-up buttons

extension NSPopUpButton {
  @available(macOS 10.10, *)
  @MainActor @preconcurrency convenience public init(popUpMenu: NSMenu, target: AnyObject?, action: Selector?) {
    self.init(frame: .zero)
    bezelStyle = .automatic
    imagePosition = .imageLeading
    imageScaling = .scaleProportionallyDown
    setButtonType(.momentaryPushIn)
    lineBreakMode = .byTruncatingTail
    font = .systemFont(ofSize: 0)
    menu = popUpMenu
    selectItem(at: 0)
    self.target = target
    self.action = action
    sizeToFit()
  }
}

// MARK: - Screens, versions, OpenGL

extension NSScreen {
  @available(macOS 12, *)
  public var auxiliaryTopLeftArea: NSRect? { __auxiliaryTopLeftArea == .zero ? nil : __auxiliaryTopLeftArea }
  @available(macOS 12, *)
  public var auxiliaryTopRightArea: NSRect? { __auxiliaryTopRightArea == .zero ? nil : __auxiliaryTopRightArea }
  @available(macOS 26.0, *)
  public var cgDirectDisplayID: CGDirectDisplayID? { __cgDirectDisplayID == kCGNullDirectDisplay ? nil : __cgDirectDisplayID }
}

@available(macOS 10.9, *)
extension NSAppKitVersion {
  @available(*, deprecated, renamed: "macOS10_14")
  public static var number10_14: NSAppKitVersion { NSAppKitVersion(rawValue: 1671) }
  @available(*, deprecated, renamed: "macOS10_14_1")
  public static var number10_14_1: NSAppKitVersion { NSAppKitVersion(rawValue: 1671.1) }
  @available(*, deprecated, renamed: "macOS10_14_2")
  public static var number10_14_2: NSAppKitVersion { NSAppKitVersion(rawValue: 1671.2) }
  @available(*, deprecated, renamed: "macOS10_14_3")
  public static var number10_14_3: NSAppKitVersion { NSAppKitVersion(rawValue: 1671.3) }
  @available(*, deprecated, renamed: "macOS10_14_4")
  public static var number10_14_4: NSAppKitVersion { NSAppKitVersion(rawValue: 1671.4) }
  @available(*, deprecated, renamed: "macOS10_14_5")
  public static var number10_14_5: NSAppKitVersion { NSAppKitVersion(rawValue: 1671.5) }
  @available(*, deprecated, renamed: "macOS10_15")
  public static var number10_15: NSAppKitVersion { NSAppKitVersion(rawValue: 1894) }
}

extension NSOpenGLGlobalOption {
  public var globalValue: GLint {
    get {
      var value: GLint = 0
      __NSOpenGLGetOption(self, &value)
      return value
    }
    set { __NSOpenGLSetOption(self, newValue) }
  }
}

@available(macOS, introduced: 10.9, deprecated: 10.14, message: "Please use Metal or MetalKit.")
extension NSOpenGLContext {
  public static var openGLVersion: (major: GLint, minor: GLint) {
    var major: GLint = 0, minor: GLint = 0
    __NSOpenGLGetVersion(&major, &minor)
    return (major, minor)
  }
}
