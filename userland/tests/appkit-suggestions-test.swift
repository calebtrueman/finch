// SPDX-License-Identifier: MIT OR Apache-2.0
// AppKit's Swift overlay: a text field's suggestions (the list under it, its keys and clicks, the completion after
// what was typed, two delegates as one), the AppKit attribute scope's keys and their coding, and previews; compared
// with Apple's. Its window is nearly transparent.
import AppKit
import DeveloperToolsSupport

@MainActor final class Source<T: Hashable>: NSTextSuggestionsDelegate {
  typealias SuggestionItemType = T
  let n: String, items: [T]; var held: ((ItemResponse) -> Void)?; let later: Bool; var phase: ItemResponse.Phase? = nil
  init(_ n: String, _ i: [T], later: Bool = false) { self.n = n; items = i; self.later = later }
  func resp(_ x: [T]) -> ItemResponse { var r = ItemResponse(itemSections: [ItemSection(title: n, items: x.map { Item(representedValue: $0, title: "\(n)-\($0)") })]); if let phase { r.phase = phase }; return r }
  func textField(_ t: NSTextField, provideUpdatedSuggestions h: @escaping (ItemResponse) -> Void) { print("ask", n, later); held = h; if !later { h(resp(items)) } }
  func textField(_ t: NSTextField, textCompletionFor item: Item) -> String? { print("complete", n, item.representedValue); return "\(n):\(item.representedValue)" }
  func textField(_ t: NSTextField, didSelect item: Item) { print("select", n, item.representedValue) }
}
@MainActor func show<S: NSTextSuggestionsDelegate>(_ s: S, _ body: (S.ItemResponse) -> Void = { _ in }) {
  let f = NSTextField(string: "a")
  s.textField(f, provideUpdatedSuggestions: { r in
    print(" response", r.phase, r.itemSections.map { ($0.title ?? "nil") + ":" + $0.items.map { "\($0.representedValue) \($0.title)" }.joined(separator: ",") }, r.preferredHighlight)
    for i in r.itemSections.flatMap(\.items) { print("  ", s.textField(f, textCompletionFor: i) ?? "nil"); s.textField(f, didSelect: i) }
  })
}

@MainActor final class Typed: NSObject, NSTextSuggestionsDelegate, NSTextFieldDelegate {
  typealias SuggestionItemType = Int
  var mode = 1, hl = false, empty = false, later: ((ItemResponse) -> Void)?, noTitle = false
  func textField(_ t: NSTextField, provideUpdatedSuggestions h: @escaping (ItemResponse) -> Void) { print("  ask", t.stringValue); if empty { h(ItemResponse()); return }
    var one = Item(representedValue: 1, title: "One"); one.secondaryTitle = "First"; one.toolTip = "tip"
    var r = ItemResponse(itemSections: [ItemSection(title: noTitle ? nil : "Numbers", items: [one, Item(representedValue: 2, title: "Two")]), ItemSection(items: [Item(representedValue: 3, title: "Three")])]); if hl { r.preferredHighlight = .firstSelectableItem }; h(r); later = h }
  func textField(_ t: NSTextField, textCompletionFor item: Item) -> String? { print("  complete", item.representedValue, t.stringValue); return mode == 4 ? "<\(item.title)>" : mode == 2 ? nil : mode == 3 ? "Apple \(item.representedValue)" : "apple \(item.representedValue)" }
  func textField(_ t: NSTextField, didSelect item: Item) { print("  select", item.representedValue, t.stringValue) }
  @objc func act(_ s: NSTextField) { print("  action", s.stringValue) }
  func controlTextDidChange(_ n: Notification) { print("  changed", (n.object as! NSTextField).stringValue) }
  func controlTextDidEndEditing(_ n: Notification) { print("  ended") }
}

func spin(_ t: Double = 0.05) { RunLoop.main.run(until: Date(timeIntervalSinceNow: t)) }

@MainActor func aggregates() {
  let a = Source("a", [1, 2]), b = Source("b", [2, 3]), c = Source("c", ["x"])
  print("same"); show(a.appending(b))
  print("other"); show(a.appending(c))
  print("late first"); let l = Source("l", [7], later: true); show(l.appending(b)); l.held?(l.resp([7])); l.held?(l.resp([8]))
  print("late second"); let m = Source("m", [7], later: true); show(b.appending(m)); m.held?(m.resp([7])); m.held?(m.resp([9]))
  print("three"); show(a.appending(b).appending(a))
  print("phase"); let p = Source("p", [1]); p.phase = .intermediate; show(p.appending(b)); show(b.appending(p)); 
  weak var w: Source<Int>?; var holder: Any?; do { let z = Source("z", [1]); w = z; holder = z.appending(b) }; print("kept", w != nil, holder != nil)
}

@MainActor func typing() {
  let app = NSApplication.shared; app.setActivationPolicy(.accessory); app.finishLaunching()
  // (away from the mouse, which would highlight what it is over)
  let mouse = NSEvent.mouseLocation, visible = NSScreen.main?.visibleFrame ?? NSMakeRect(0, 0, 1000, 800)
  let w = NSWindow(contentRect: NSMakeRect(mouse.x > visible.midX ? visible.minX + 40 : visible.maxX - 340, visible.midY, 300, 100), styleMask: [.titled], backing: .buffered, defer: false); w.alphaValue = 0.01
  let f = NSTextField(frame: NSMakeRect(20, 50, 200, 24)), d = Typed(); w.contentView!.addSubview(f); f.suggestionsDelegate = d; f.delegate = d; f.target = d; f.action = #selector(Typed.act(_:))
  w.makeKeyAndOrderFront(nil); 
  func state(_ s: String) { spin(); let ed = f.currentEditor() as? NSTextView; print(s, "text", ed?.string ?? "-", ed.map { "\($0.selectedRange())" } ?? "-", "field", f.stringValue)
    for x in w.childWindows ?? [] { let g = w.convertToScreen(f.convert(f.bounds, to: nil)); print("   list", x.frame.minX - g.minX, x.frame.maxY - g.minY, x.frame.width, x.frame.height, x.isKeyWindow) } }
  w.makeFirstResponder(f); state("focused")
  func type(_ s: String) { (f.currentEditor() as! NSTextView).insertText(s, replacementRange: NSMakeRange(NSNotFound, 0)); state("typed " + s) }
  func cmd(_ s: Selector) { let e = f.currentEditor() as? NSTextView; e?.doCommand(by: s); state("\(s)") }
  d.mode = 4
  type("a"); cmd(#selector(NSResponder.moveDown(_:))); cmd(#selector(NSResponder.moveDown(_:))); cmd(#selector(NSResponder.moveDown(_:))); cmd(#selector(NSResponder.moveDown(_:))); cmd(#selector(NSResponder.moveUp(_:)));cmd(#selector(NSResponder.moveUp(_:)));cmd(#selector(NSResponder.moveUp(_:)));cmd(#selector(NSResponder.moveUp(_:)))
  cmd(#selector(NSResponder.moveDown(_:))); cmd(#selector(NSResponder.insertNewline(_:)))
  type("b"); cmd(#selector(NSResponder.moveDown(_:))); cmd(#selector(NSResponder.cancelOperation(_:))); type("c"); cmd(#selector(NSResponder.moveDown(_:))); type("d"); cmd(#selector(NSResponder.insertTab(_:)))
  w.makeFirstResponder(f); d.hl = true; type("e"); cmd(#selector(NSResponder.insertNewline(_:))); d.empty = true; type("f"); d.empty = false; type("g"); cmd(#selector(NSResponder.deleteBackward(_:))); w.makeFirstResponder(nil); state("resigned")
  d.hl = false; d.empty = false
  let down = #selector(NSResponder.moveDown(_:)), ret = #selector(NSResponder.insertNewline(_:)), esc = #selector(NSResponder.cancelOperation(_:))
  for m in 1...3 { d.mode = m; print("== mode", m); f.stringValue = ""; w.makeFirstResponder(nil); w.makeFirstResponder(f); state("in"); type("ap"); cmd(down); cmd(#selector(NSResponder.moveRight(_:))); type("x"); type("y"); cmd(ret); cmd(ret); type("z"); cmd(down); cmd(ret); cmd(esc) 
   type("q"); let x = app.windows.first { $0 !== w && $0.isVisible }; if let x { func ev(_ t: NSEvent.EventType, _ p: NSPoint) { x.sendEvent(NSEvent.mouseEvent(with: t, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: x.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!) }
    let p = NSMakePoint(80, x.frame.height - 75); app.postEvent(NSEvent.mouseEvent(with: .leftMouseUp, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: x.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!, atStart: false); ev(.leftMouseDown, p); state("clicked") } }
  d.mode = 1; d.hl = true; f.stringValue = ""; w.makeFirstResponder(nil); w.makeFirstResponder(f); type("ap"); type("p"); type("r"); cmd(#selector(NSResponder.deleteBackward(_:))); cmd(ret); cmd(ret)
}

func attributes() throws {
  typealias K = AttributeScopes.AppKitAttributes.AdaptiveImageGlyphAttribute
  print(K.name, K.inheritedByAddedText, K.runBoundaries as Any)
  var c = AttributeContainer(); c.appKit.font = NSFont.systemFont(ofSize: 13); c.appKit.foregroundColor = NSColor.red; c.appKit.shadow = NSShadow(); c.appKit.paragraphStyle = NSParagraphStyle.default; c.appKit.toolTip = "t"; c.appKit.kern = 2; c.appKit.superscript = 1; c.appKit.strokeWidth = 1; c.appKit.baselineOffset = 1; c.appKit.ligature = 1; c.appKit.tracking = 1; c.appKit.strokeColor = NSColor.blue
  let t = AttributedString("hello", attributes: c)
  let e = try JSONEncoder().encode(t, configuration: AttributeScopes.AppKitAttributes.encodingConfiguration)
  let back = try JSONDecoder().decode(AttributedString.self, from: e, configuration: AttributeScopes.AppKitAttributes.decodingConfiguration); print(back.appKit.font?.pointSize ?? 0, back == t, back.appKit.kern ?? 0, back.appKit.toolTip ?? "", back.appKit.superscript ?? 0, back.appKit.foregroundColor == NSColor.red)
  print(MemoryLayout<AttributeScopes.AppKitAttributes>.size)
  var x = AttributedString("spoken"); x.accessibilitySpeechPhoneticNotation = "x"; print(try AttributedString(NSAttributedString(x, including: \.appKit), including: \.appKit).runs.first!.attributes.accessibilitySpeechPhoneticNotation ?? "none")
}

setvbuf(stdout, nil, _IONBF, 0)
MainActor.assumeIsolated {
  var info = Dl_info()
  dladdr(unsafeBitCast(class_getMethodImplementation(NSTextField.self, #selector(NSTextField.selectText(_:)))!, to: UnsafeRawPointer.self), &info)
  fputs("NSTextField from \(String(cString: info.dli_fname))\n", stderr)
  aggregates()
  typing()
  let view = Preview("One") { NSView() }, controller = Preview(nil, traits: .fixedLayout(width: 10, height: 10)) { NSViewController() }
  print(type(of: view), type(of: controller))
}
try attributes()
