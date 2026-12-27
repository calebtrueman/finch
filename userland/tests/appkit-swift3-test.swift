// SPDX-License-Identifier: MIT OR Apache-2.0
// AppKit's Swift overlay, the rest: NSWorkspace's and NSApplication's typed notification
// messages (made from notifications, turned into them, observed), the frame-resize cursor's
// positions and directions, @ViewLoading and @WindowLoading, palette menus, pop-up buttons
// with a menu, the screen's areas, old version numbers, images and colours named by asset
// symbols, and images, colours and sounds as Transferable; compared with Apple's.
import AppKit
import CoreTransferable
import DeveloperToolsSupport
import UniformTypeIdentifiers

final class Pane: NSViewController {
  var loads = 0
  @ViewLoading var label: NSTextField
  @ViewLoading var title2: String = "set before"
  override func loadView() {
    loads += 1
    view = NSView()
    label = NSTextField(labelWithString: "made in loadView")
  }
}

final class Panel: NSWindowController {
  var loads = 0
  @WindowLoading var note: String
  override var windowNibName: NSNib.Name? { "none" }
  override func loadWindow() {
    loads += 1
    note = "made in loadWindow"
  }
}

struct Unwilling: Error {}

struct Note: Transferable {
  var text: String
  static var transferRepresentation: some TransferRepresentation {
    DataRepresentation(contentType: .png) { Data("png \($0.text)".utf8) } importing: { data in
      if data.isEmpty { throw Unwilling() }
      return Note(text: "from png")
    }
    DataRepresentation(contentType: .image) { Data("image \($0.text)".utf8) } importing: { _ in Note(text: "from image") }
    DataRepresentation(exportedContentType: .plainText) { _ in throw Unwilling() }
  }
}

func describe(_ n: Notification) -> String {
  let info = (n.userInfo ?? [:]).map { k, v -> String in
    let value = v is NSRunningApplication ? "application" : (v as? URL)?.absoluteString ?? "\(v)"
    return "\(k)=\(value)"
  }.sorted().joined(separator: " ")
  return "\(n.name.rawValue) object \(n.object == nil ? "nil" : "\(type(of: n.object!))") info \(n.userInfo == nil ? "nil" : "[\(info)]")"
}

@main
struct Main {
  @MainActor static func main() async {
    _ = NSApplication.shared
    let me = NSRunningApplication.current
    let url = URL(fileURLWithPath: "/Volumes/One"), old = URL(fileURLWithPath: "/Volumes/Old")

    print("notifications from messages")
    typealias W = NSWorkspace
    print(" ", describe(W.DidHideApplicationMessage.makeNotification(.init(application: me))))
    print(" ", describe(W.DidUnhideApplicationMessage.makeNotification(.init(application: me))))
    print(" ", describe(W.WillLaunchApplicationMessage.makeNotification(.init(application: me))))
    print(" ", describe(W.DidLaunchApplicationMessage.makeNotification(.init(application: me))))
    print(" ", describe(W.DidTerminateApplicationMessage.makeNotification(.init(application: me))))
    print(" ", describe(W.DidActivateApplicationMessage.makeNotification(.init(application: me))))
    print(" ", describe(W.DidDeactivateApplicationMessage.makeNotification(.init(application: me))))
    print(" ", describe(W.WillSleepMessage.makeNotification(.init())))
    print(" ", describe(W.DidWakeMessage.makeNotification(.init())))
    print(" ", describe(W.DidMountVolumeMessage.makeNotification(.init(localizedVolumeName: "One", volumeURL: url))))
    print(" ", describe(W.WillUnmountVolumeMessage.makeNotification(.init(localizedVolumeName: "One", volumeURL: url))))
    print(" ", describe(W.DidUnmountVolumeMessage.makeNotification(.init(localizedVolumeName: "One", volumeURL: url))))
    print(" ", describe(W.DidRenameVolumeMessage.makeNotification(.init(localizedVolumeName: "One", volumeURL: url, oldLocalizedVolumeName: "Old", oldVolumeURL: old))))
    print(" ", describe(W.SessionDidBecomeActiveMessage.makeNotification(.init())))
    print(" ", describe(W.SessionDidResignActiveMessage.makeNotification(.init())))
    print(" ", describe(W.DidChangeFileLabelsMessage.makeNotification(.init())))
    print(" ", describe(W.ScreensDidSleepMessage.makeNotification(.init())))
    print(" ", describe(W.ScreensDidWakeMessage.makeNotification(.init())))
    print(" ", describe(W.ActiveSpaceDidChangeMessage.makeNotification(.init())))
    print(" ", describe(W.AccessibilityDisplayOptionsDidChangeMessage.makeNotification(.init())))

    print("messages from notifications")
    let empty = Notification(name: .init("other"))
    print("  none:", W.DidHideApplicationMessage.makeMessage(empty) == nil, W.DidMountVolumeMessage.makeMessage(empty) == nil,
          W.DidRenameVolumeMessage.makeMessage(empty) == nil, W.WillSleepMessage.makeMessage(empty) == nil, W.ScreensDidWakeMessage.makeMessage(empty) == nil,
          NSApplication.ShouldBeginSuppressingHighDynamicRangeContent.makeMessage(empty) == nil)
    let app = Notification(name: .init("other"), object: nil, userInfo: [NSWorkspace.applicationUserInfoKey: me])
    print("  application:", W.DidActivateApplicationMessage.makeMessage(app)?.application == me)
    let volume = Notification(name: .init("other"), object: nil, userInfo: [NSWorkspace.localizedVolumeNameUserInfoKey: "One", NSWorkspace.volumeURLUserInfoKey: url])
    print("  volume:", W.DidMountVolumeMessage.makeMessage(volume).map { "\($0.localizedVolumeName) \($0.volumeURL)" } ?? "nil", W.DidRenameVolumeMessage.makeMessage(volume) == nil)
    let half = Notification(name: .init("other"), object: nil, userInfo: [NSWorkspace.volumeURLUserInfoKey: url])
    print("  without a name:", W.WillUnmountVolumeMessage.makeMessage(half) == nil)
    if let m = NSApplication.ShouldEndSuppressingHighDynamicRangeContent.makeMessage(empty) {
      print(" ", describe(NSApplication.ShouldEndSuppressingHighDynamicRangeContent.makeNotification(m)))
    }
    if let m = NSApplication.ShouldBeginSuppressingHighDynamicRangeContent.makeMessage(empty) {
      print(" ", describe(NSApplication.ShouldBeginSuppressingHighDynamicRangeContent.makeNotification(m)))
    }

    print("observed")
    let center = NotificationCenter()
    let token = center.addObserver(of: NSWorkspace.shared, for: .didActivateApplication) { print("  activated", $0.application == me) }
    let any = center.addObserver(of: NSWorkspace.self, for: .didMountVolume) { print("  mounted", $0.localizedVolumeName) }
    center.post(name: NSWorkspace.didActivateApplicationNotification, object: NSWorkspace.shared, userInfo: [NSWorkspace.applicationUserInfoKey: me])
    center.post(name: NSWorkspace.didActivateApplicationNotification, object: nil, userInfo: [NSWorkspace.applicationUserInfoKey: me])
    center.post(W.DidActivateApplicationMessage(application: me), subject: NSWorkspace.shared)
    center.post(W.DidMountVolumeMessage(localizedVolumeName: "Two", volumeURL: url), subject: NSWorkspace.shared)
    center.removeObserver(token)
    center.removeObserver(any)
    center.post(W.DidActivateApplicationMessage(application: me), subject: NSWorkspace.shared)

    print("frame resize")
    typealias P = NSCursor.FrameResizePosition
    print("  positions", P.allCases.map(\.rawValue))
    for d in [NSUserInterfaceLayoutDirection.leftToRight, .rightToLeft] {
      print("  ", P.leading(relativeTo: d).rawValue, P.trailing(relativeTo: d).rawValue, P.topLeading(relativeTo: d).rawValue, P.topTrailing(relativeTo: d).rawValue,
            P.bottomLeading(relativeTo: d).rawValue, P.bottomTrailing(relativeTo: d).rawValue)
    }
    typealias F = NSCursor.FrameResizeDirection
    var set: F.Set = []
    let one = set.insert(F.inward), two = set.insert(F.inward)
    print("  directions", F.allCases.map(\.rawValue), F.Set.all.rawValue, one, two, set.contains(F.inward), set.contains(F.outward))
    print("  ", set.update(with: F.outward) as Any, set.update(with: F.outward) as Any, set.remove(F.inward) as Any, set.remove(F.inward) as Any, set.rawValue)

    print("loading")
    let pane = Pane()
    print("  title", pane.title2, "loads", pane.loads, "loaded", pane.isViewLoaded)
    pane.title2 = "set later"
    print("  title", pane.title2, "loads", pane.loads)
    print("  label", pane.label.stringValue, "loads", pane.loads, "loaded", pane.isViewLoaded)
    let panel = Panel(window: nil)
    print("  loaded", panel.isWindowLoaded, "loads", panel.loads)
    print("  note", panel.note, "loads", panel.loads, "loaded", panel.isWindowLoaded)

    print("palettes")
    func show(_ m: NSMenu) {
      print("  ", m.presentationStyle.rawValue, m.selectionMode.rawValue, m.items.map { "\($0.title)|\($0.image == nil ? "-" : "\($0.image!.size) \($0.image!.isTemplate)")|\($0.action.map(NSStringFromSelector) ?? "-")|\($0.target == nil ? "-" : "target")|\($0.state.rawValue)" })
    }
    var told = 0
    let palette = NSMenu.palette(colors: [.red, .green, .blue], titles: ["r", "g"]) { m in told += 1; print("   chose", m.selectedItems.map(\.title)) }
    show(palette)
    palette.selectedItems = [palette.items[1]]
    print("   told", told, palette.items.map(\.state.rawValue))
    palette.performActionForItem(at: 0)
    print("   told", told, palette.items.map(\.state.rawValue))
    palette.selectionMode = .selectAny
    palette.performActionForItem(at: 2)
    print("   told", told, palette.items.map(\.state.rawValue))
    palette.performActionForItem(at: 2)
    print("   told", told, palette.items.map(\.state.rawValue))
    show(NSMenu.palette(colors: [], titles: ["a"]))
    show(NSMenu.palette(colors: [.red], titles: ["a", "b"], template: NSImage(size: NSSize(width: 9, height: 7))))

    print("pop-up button")
    let menu = NSMenu(title: "m")
    menu.addItem(withTitle: "x", action: nil, keyEquivalent: "")
    menu.addItem(withTitle: "y", action: nil, keyEquivalent: "")
    let button = NSPopUpButton(popUpMenu: menu, target: menu, action: #selector(NSMenu.update))
    print("  ", button.pullsDown, button.menu === menu, button.target === menu, button.action.map(NSStringFromSelector) ?? "-", button.titleOfSelectedItem ?? "-",
          button.bezelStyle.rawValue, button.autoenablesItems)

    print("screen")
    let screens = NSScreen.screens
    print("  areas agree", screens.allSatisfy { ($0.auxiliaryTopLeftArea == nil) == ($0.safeAreaInsets.top == 0) && ($0.auxiliaryTopRightArea == nil) == ($0.safeAreaInsets.top == 0) })
    print("  displays agree", screens.allSatisfy { $0.cgDirectDisplayID == $0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID })
    print("versions", [NSAppKitVersion.number10_14, .number10_14_1, .number10_14_2, .number10_14_3, .number10_14_4, .number10_14_5, .number10_15].map(\.rawValue))
    print("OpenGL", NSOpenGLContext.openGLVersion, NSOpenGLGlobalOption.formatCacheSize.globalValue, NSOpenGLGlobalOption.retainRenderers.globalValue)
    await assets()
  }

  @MainActor static func assets() async {
    print("assets")
    // (the assets test's catalog: installed in Finch's image, beside this program in the build folder)
    let beside = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().appendingPathComponent("apps/AssetsTest.app").path
    let catalog = Bundle(path: beside) ?? Bundle(path: "/Applications/AssetsTest.app")!
    let icon = NSImage(resource: ImageResource(name: "Dot", bundle: catalog))
    print("  image", icon.size.width > 0, icon.name() ?? "unnamed")
    let tint = NSColor(resource: ColorResource(name: "Tint", bundle: catalog))
    print("  colour", tint.type.rawValue, tint.usingColorSpace(.sRGB) == NSColor(named: "Tint", bundle: catalog)?.usingColorSpace(.sRGB))

    print("transferring")
    func types(_ t: [UTType]) -> [String] { t.map(\.identifier) }
    print("  image", types(NSImage.exportedContentTypes()), types(NSImage.importedContentTypes()))
    print("  colour", types(NSColor.exportedContentTypes()), types(NSColor.importedContentTypes()))
    print("  sound", types(NSSound.exportedContentTypes()), types(NSSound.importedContentTypes()))
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 4, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    let png = rep.representation(using: .png, properties: [:])!
    let view = NSView(frame: NSRect(x: 0, y: 0, width: 5, height: 5)), pdf = view.dataWithPDF(inside: view.bounds)
    for (name, image) in [("png", NSImage(data: png)!), ("pdf", NSImage(data: pdf)!), ("empty", NSImage(size: .zero))] { print("  ", name, types(image.exportedContentTypes())) }
    let same = try? await NSImage(data: pdf)!.exported(as: .pdf)
    print("  the same PDF", same == pdf)
    for (type, data) in [(UTType.image, png), (.png, png), (.image, Data([1, 2, 3]))] {
      do { print("  imported", try await NSImage(importing: data, contentType: type).size) } catch { print("  not imported", error.localizedDescription) }
    }
    let color = NSColor(srgbRed: 0.25, green: 0.5, blue: 0.75, alpha: 1), type = NSColor.exportedContentTypes()[0]
    do {
      let data = try await color.exported(as: type)
      print("  colour", data == (try NSKeyedArchiver.archivedData(withRootObject: color, requiringSecureCoding: true)), try await NSColor(importing: data, contentType: type) == color)
    } catch { print("  colour", error) }
    let file = URL(fileURLWithPath: "/System/Library/Sounds/Tink.aiff"), sound = NSSound(contentsOf: file, byReference: false)!
    do { print("  sound", try await NSSound(importing: Data(contentsOf: file), contentType: .audio).duration == sound.duration) } catch { print("  sound", error) }
    do {
      let data = try await sound.exported(as: .audio)
      print("  archived", data == (try NSKeyedArchiver.archivedData(withRootObject: sound, requiringSecureCoding: true)))
    } catch { print("  sound", error) }
    for type in [UTType.png, .image, .jpeg, .item, .plainText, .utf8PlainText, .pdf] {
      do { print("  ", type.identifier, String(decoding: try await Note(text: "x").exported(as: type), as: UTF8.self)) } catch { print("  ", type.identifier, error) }
      do { print("    ", try await Note(importing: Data("d".utf8), contentType: type).text) } catch { print("    ", error) }
    }
    do { print("  ", try await Note(importing: Data(), contentType: .png).text) } catch { print("  ", error) }
  }
}
