// SPDX-License-Identifier: MIT OR Apache-2.0
//
// Tables: where rows, section headers, outlines' children and columns go, with each kind of
// row content, measured in the cells themselves in a window that is never shown.
import AppKit
import SwiftUI

struct P: Identifiable { var id: String; var kids: [P]? = nil }
nonisolated(unsafe) var at: [String: CGRect] = [:]
struct Cell: View { var s: String; var fill = false; var body: some View { Color.clear.frame(width: fill ? nil : 20, height: 16).background(GeometryReader { g in let _ = (at[s] = g.frame(in: .global)); Color.clear }) } }
func n(_ x: CGFloat) -> String { x == x.rounded() ? "\(Int(x))" : "\(x)" }
@MainActor func show<V: View>(_ name: String, _ v: V, _ sort: Bool = true) {
  at = [:]
  let h = NSHostingView(rootView: v.frame(width: 300, height: 400)); h.frame = CGRect(x: 0, y: 0, width: 300, height: 400)
  let w = NSWindow(contentRect: h.frame, styleMask: [.borderless], backing: .buffered, defer: false); w.contentView = h
  h.layoutSubtreeIfNeeded(); for _ in 0..<5 { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05)) }
  print(name, at.sorted { ($0.value.minY, $0.value.minX, $0.key) < ($1.value.minY, $1.value.minX, $1.key) }.map { "\($0.key)@\(n($0.value.minX)),\(n($0.value.minY))w\(n($0.value.width))" }.joined(separator: " "))
}
let tree = [P(id: "a", kids: [P(id: "a1"), P(id: "a2", kids: [P(id: "a21")])]), P(id: "b"), P(id: "c", kids: [])]
let flat = ["x", "z", "y"].map { P(id: $0) }
struct Dyn: View { @State var on = false; var body: some View { Table(of: P.self) { TableColumn("n") { Cell(s: $0.id) } } rows: { if on { TableRow(flat[0]) } else { TableRow(flat[1]) }; Section("H", isExpanded: $on) { TableRow(flat[2]) } }.onAppear { DispatchQueue.main.async { on = true } } } }
printImage()
MainActor.assumeIsolated { _ = NSApplication.shared
  show("children", Table(tree, children: \.kids) { TableColumn("n") { Cell(s: $0.id) } })
  show("sorted", Table(flat, sortOrder: .constant([KeyPathComparator(\P.id)])) { TableColumn("n", value: \P.id) { Cell(s: $0.id) } })
  show("sections", Table(of: P.self) { TableColumn("n") { Cell(s: $0.id) } } rows: {
    Section("One") { TableRow(flat[0]) }
    Section { ForEach(flat.dropFirst()) } header: { Cell(s: "head") }
    Section("Closed", isExpanded: .constant(false)) { TableRow(tree[1]) } })
  show("disclosure", Table(of: P.self) { TableColumn("n") { Cell(s: $0.id) } } rows: {
    DisclosureTableRow(tree[0], isExpanded: .constant(true)) { ForEach(tree[0].kids!) }
    DisclosureTableRow(tree[1]) { TableRow(flat[0]) }
    OutlineGroup(tree[2], children: \.kids) })
  show("foreach", Table(of: P.self) { TableColumn("n") { Cell(s: $0.id) } } rows: {
    ForEach(0..<3) { TableRow(P(id: "r\($0)")) }
    Group { ForEach(flat, id: \.id) { TableRow($0).selectionDisabled().contextMenu { Button("m") {} } } }
    ForEach(flat) { TableRow($0) }.onInsert(of: [.text]) { _, _ in } })
  show("dynamic", Dyn())

  func F(_ t: String) -> (P) -> Cell { { Cell(s: t + $0.id, fill: true) } }
  let one = [P(id: "1"), P(id: "2")]
  show("one col", Table(one) { TableColumn("n", content: F("a")) })
  show("two col", Table(one) { TableColumn("n", content: F("a")); TableColumn("m", content: F("b")) })
  show("three col", Table(one) { TableColumn("n", content: F("a")); TableColumn("m", content: F("b")); TableColumn("o", content: F("c")) })
  show("fixed", Table(one) { TableColumn("n", content: F("a")).width(50); TableColumn("m", content: F("b")) })
  show("fixed2", Table(one) { TableColumn("n", content: F("a")).width(50); TableColumn("m", content: F("b")).width(60) })
  show("ideal", Table(one) { TableColumn("n", content: F("a")).width(min: 20, ideal: 80, max: 100); TableColumn("m", content: F("b")) })
  show("min", Table(one) { TableColumn("n", content: F("a")).width(min: 200); TableColumn("m", content: F("b")) })
  show("tree fill", Table(tree, children: \.kids) { TableColumn("n", content: F("a")); TableColumn("m", content: F("b")) })
  show("inset", Table(one) { TableColumn("n", content: F("a")) }.tableStyle(.inset))
  show("inset noalt", Table(one) { TableColumn("n", content: F("a")) }.tableStyle(.inset(alternatesRowBackgrounds: false)))
  show("bordered", Table(one) { TableColumn("n", content: F("a")) }.tableStyle(.bordered))
  show("nohead", Table(one) { TableColumn("n", content: F("a")) }.tableColumnHeaders(.hidden))
  show("tall", Table(one) { TableColumn("n") { p in Color.red.frame(height: p.id == "1" ? 50 : 10).overlay(Cell(s: p.id)) } })
  show("align", Table(one) { TableColumn("n") { Cell(s: "a" + $0.id).frame(width: 20) }.alignment(.trailing); TableColumn("n") { Cell(s: "b" + $0.id).frame(width: 20) }.alignment(.center) })

  let two = Table(one) { TableColumn("n", content: F("a")); TableColumn("m", content: F("b")) }
  show("two inset", two.tableStyle(.inset)); show("two nohead", two.tableColumnHeaders(.hidden))
  show("squeeze", Table(one) { TableColumn("n", content: F("a")).width(min: 20, ideal: 300); TableColumn("m", content: F("b")) })
  show("squeeze2", Table(one) { TableColumn("n", content: F("a")).width(min: 20, ideal: 200); TableColumn("m", content: F("b")).width(min: 30, ideal: 150) })
  show("max", Table(one) { TableColumn("n", content: F("a")).width(max: 60); TableColumn("m", content: F("b")).width(max: 70) })
  show("ideal only", Table(one) { TableColumn("n", content: F("a")).width(ideal: 40); TableColumn("m", content: F("b")).width(ideal: 80) })
  show("small", Table(one) { TableColumn("n", content: F("a")).width(ideal: 4); TableColumn("m", content: F("b")).width(ideal: 10) })
  show("condition", Table(of: P.self) { if tree.count > 1 { TableColumn("n", content: F("a")) } else { TableColumn("m", content: F("b")) }; Group { TableColumn("o", content: F("c")) } } rows: { if tree.isEmpty { ForEach(flat) } else { TableRow(one[0]) }; if tree.count == 3 { TableRow(one[1]) } })
  let row = TableRow(one[0]).onHover { _ in }.draggable("x").dropDestination(for: String.self) { _ in }.itemProvider(nil).contextMenu { Text("m") } preview: { Text("p") }
  show("modified", Table(of: P.self) { TableColumn("n", content: F("a")) } rows: { row })
  print(ForEach(flat) { TableRow($0) }.dropDestination(for: String.self) { _, _ in }.data.map(\.id))
  show("empty", Table([P]()) { TableColumn("n", content: F("a")) }.overlay { Cell(s: "none") })
  show("sec two", Table(of: P.self) { TableColumn("n", content: F("a")); TableColumn("m", content: F("b")) } rows: { Section { ForEach(one) } header: { Cell(s: "h", fill: true) }; Section { ForEach(one) } header: { Cell(s: "i", fill: true) } })
  show("sec plain", Table(of: P.self) { TableColumn("n", content: F("a")) } rows: { Section { TableRow(one[0]) }; Section { TableRow(one[1]) } })
  show("sec bordered", Table(of: P.self) { TableColumn("n", content: F("a")) } rows: { Section { TableRow(one[0]) } header: { Cell(s: "h") }; TableRow(one[1]) }.tableStyle(.bordered))
}
