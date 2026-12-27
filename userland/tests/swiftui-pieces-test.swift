// SPDX-License-Identifier: MIT OR Apache-2.0
// SwiftUI's smaller pieces: values to and from AppKit's and Foundation's, buttons' border shape
// as a shape, menus for AppKit, sliders' ticks, symbols' sizes and effects at rest. Drawings are
// compared with Apple's measured colours, within a tolerance.
import AppKit
import SwiftUI
import Symbols

printImage()

struct Payload: Codable { var a = 3; var b = "q" }
struct OtherPayload: Codable { var c: Int }

@MainActor func bridges() {
    let sizes: [ControlSize] = [.mini, .small, .regular, .large, .extraLarge]
    print("control sizes", sizes.map { NSControl.ControlSize($0)!.rawValue }, sizes.map { ControlSize(NSControl.ControlSize($0)!) == $0 })
    let underlines: [NSUnderlineStyle] = [.single, .double, .thick, [], [.single, .patternDash], [.single, .byWord], .patternDot,
                                          [.single, .patternDashDotDot], [.thick, .patternDot]]
    print("underlines", underlines.map { Text.LineStyle(nsUnderlineStyle: $0) != nil },
          Text.LineStyle(nsUnderlineStyle: [.single, .patternDash]) == Text.LineStyle(pattern: .dash))
    print("grid items", GridItem(.fixed(3)) == GridItem(.fixed(3)), GridItem(.fixed(3)) == GridItem(.fixed(3), spacing: 2),
          GridItem(.flexible()) == GridItem(.flexible(minimum: 10)), GridItem(.adaptive(minimum: 5)) == GridItem(.adaptive(minimum: 5), alignment: .top))
    let activity = NSUserActivity(activityType: "x")
    try! activity.setTypedPayload(Payload())
    print("payload", activity.userInfo?["a"] ?? "", activity.userInfo?["b"] ?? "", try! activity.typedPayload(Payload.self))
    do { _ = try activity.typedPayload(OtherPayload.self) } catch { print("another payload", type(of: error)) }
    do { try activity.setTypedPayload([1, 2]) } catch { print("a list", error) }
    var transaction = Transaction()
    print("dismiss", transaction.dismissBehavior)
    transaction.dismissBehavior = .destructive
    print("dismiss", transaction.dismissBehavior)
}

struct MenuItems: View {
    @State var isOn = true

    var body: some View {
        Button("One") { print("one") }
        Toggle("Two", isOn: $isOn)
        Divider()
        Menu("More") { Button("Three") {} }
        Text("Label")
        Button("Four") {}.keyboardShortcut("k", modifiers: [.command, .shift])
    }
}

@MainActor func menus() {
    let menu = NSHostingMenu(rootView: MenuItems())
    for item in menu.items {
        print("menu", item.title, item.isSeparatorItem, item.state.rawValue, item.keyEquivalent, item.submenu?.items.map(\.title) ?? [],
              item.isSeparatorItem ? 0 : item.keyEquivalentModifierMask.rawValue)
    }
    if let item = menu.items.first, let action = item.action { _ = item.target?.perform(action, with: item) }
}

@MainActor func shapes() {
    let red = Color(.sRGB, red: 1, green: 0, blue: 0)
    // (a curve's edge pixels are covered a few levels differently by each rasterizer)
    let points = [(2, 1), (3, 3), (5, 5), (8, 3), (30, 1), (30, 15), (14, 2), (16, 4), (44, 26), (57, 28)]
    for (name, shape) in [("automatic", ButtonBorderShape.automatic), ("capsule", .capsule), ("rounded", .roundedRectangle),
                          ("rounded 9", .roundedRectangle(radius: 9)), ("circle", .circle)] {
        print("path \(name)", shape.path(in: CGRect(x: 0, y: 0, width: 60, height: 30)))
        check("border \(name)", shape.fill(red).frame(width: 60, height: 30), points, within: 8)
        check("border of buttons \(name)", red.clipShape(.buttonBorder).buttonBorderShape(shape).frame(width: 60, height: 30), points, within: 8)
        check("inset \(name)", shape.inset(by: 4).fill(red).frame(width: 60, height: 30), points)
    }
    let wide = Rectangle().size(width: 60, height: 10)
    for (name, view) in [("inside", AnyView(Circle().lineIntersection(wide).stroke(red, lineWidth: 6))),
                         ("outside", AnyView(Circle().lineSubtraction(wide).stroke(red, lineWidth: 6)))] {
        check("line \(name)", view.frame(width: 40, height: 40).padding(10), [(30, 10), (12, 30), (30, 50), (48, 30), (30, 30)])
    }
}

@SliderTickBuilder<Double> func ticks(_ more: Bool) -> some SliderTickContent<Double> {
    SliderTick(1.0)
    if more { SliderTick(3.0) }
    SliderTickContentForEach([5.0, 6.0], id: \.self) { SliderTick($0) }
}

@MainActor func sliders() {
    func height(_ view: some View) -> CGFloat { NSHostingView(rootView: view.frame(width: 200)).fittingSize.height }
    let value = Binding.constant(0.4), steps = Binding.constant(2.0)
    let none = { EmptyView() }
    print("slider", height(Slider(value: value)))
    print("slider ticks", height(Slider(value: value, label: none, ticks: { SliderTick(0.0); SliderTick(0.5); SliderTick(1.0) })))
    print("slider labels", height(Slider(value: value, label: none, ticks: { SliderTick(0.0) { Text("a") }; SliderTick("b", 1.0) })))
    print("slider steps", height(Slider(value: steps, in: 0...4, step: 1, label: none, tick: { SliderTick($0) })))
    print("slider neutral", height(Slider(value: value, neutralValue: 0.5, label: none)))
    print("slider track", height(Slider(value: value).sliderThumbVisibility(.hidden)))
    print("ticks", Array(ticks(true).body).count, Array(ticks(false).body).count, SliderTick(1.0) < SliderTick(2.0), SliderTick(1.0) == SliderTick("x", 1.0))
}

/// How wide a view's ink is.
@MainActor func ink(_ view: some View) -> Double {
    let renderer = ImageRenderer(content: view.foregroundStyle(.black).frame(width: 160, height: 160))
    renderer.scale = 2
    guard let image = renderer.cgImage else { return -1 }
    var pixels = [UInt8](repeating: 0, count: image.width * image.height * 4)
    let context = CGContext(data: &pixels, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    let columns = (0 ..< image.width).filter { x in (0 ..< image.height).contains { pixels[($0 * image.width + x) * 4 + 3] > 127 } }
    return columns.isEmpty ? 0 : Double(columns.last! - columns.first! + 1) / 2
}

/// Symbols: their artwork is each system's own, so sizes are compared with one another.
@MainActor func symbols() {
    func near(_ a: Double, _ b: Double) -> Bool { abs(a / b - 1) < 0.08 }
    let symbol = Image(systemName: "circle.fill")
    let plain = ink(symbol.font(.system(size: 50)))
    print("symbol", near(plain, 50), near(ink(symbol.font(.system(size: 25))), 25), near(ink(symbol.font(.system(size: 100))), 100))
    print("symbol scales", ink(symbol.font(.system(size: 50)).imageScale(.large)) > plain * 1.15, ink(symbol.font(.system(size: 50)).imageScale(.small)) < plain * 0.9)
    func effect(_ name: String, _ view: some View, _ scale: Double) { print("effect \(name)", near(ink(view.font(.system(size: 50))), plain * scale)) }
    effect("scale up", symbol.symbolEffect(.scale.up), 1.26)
    effect("scale down", symbol.symbolEffect(.scale.down), 0.5)
    effect("scale off", symbol.symbolEffect(.scale.up, isActive: false), 1)
    effect("pulse", symbol.symbolEffect(.pulse), 1)
    effect("bounce", symbol.symbolEffect(.bounce, value: 1), 1)
    effect("removed around", symbol.symbolEffectsRemoved().symbolEffect(.scale.up), 1)
    effect("removed inside", symbol.symbolEffect(.scale.up).symbolEffectsRemoved(), 1.26)
    effect("not removed", symbol.symbolEffectsRemoved(false).symbolEffect(.scale.up), 1.26)
    effect("transitions", symbol.contentTransition(.symbolEffect(.replace)).transition(.symbolEffect), 1)
    print("effect on text", ink(Text("ab").symbolEffect(.disappear)) > 0)
}

@MainActor func toggles() {
    let toggle = Toggle("x", isOn: .constant(true))
    func size(_ view: some View) -> CGSize { NSHostingView(rootView: view).fittingSize }
    let automatic = size(toggle.toggleStyle(.automatic))
    print("toggle", automatic == size(toggle.toggleStyle(.checkbox)), automatic == size(toggle))
}

MainActor.assumeIsolated {
    bridges()
    menus()
    shapes()
    sliders()
    symbols()
    toggles()
}
