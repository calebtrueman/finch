// SPDX-License-Identifier: MIT OR Apache-2.0
//
// Gestures in sequence and long presses: the values and states an app sees as mouse events are
// sent to a window far off the screen. Apple's output is swiftui-gestures-test.expected; Finch
// runs it on the headless window server (tools/host-tests.sh swiftui-gestures-test), with
// --key: its windows want to be key to take a click.
import AppKit
import SwiftUI

protocol Described { var text: String { get } }

extension Bool: Described { var text: String { "\(self)" } }

extension DragGesture.Value: Described {
    var text: String { "\(startLocation.x),\(startLocation.y) by \(translation.width),\(translation.height)" }
}

extension SequenceGesture.Value {
    var text: String {
        func text(_ value: Any) -> String { (value as? Described)?.text ?? "tap" }
        return switch self {
        case let .first(first): "first \(text(first))"
        case let .second(first, second): "second \(text(first)) \(second.map(text) ?? "nil")"
        }
    }
}

struct Gestures: View {
    @GestureState private var state = "none"

    var body: some View {
        VStack(spacing: 0) {
            Color.red.frame(height: 50).gesture(
                LongPressGesture(minimumDuration: 0.3).sequenced(before: DragGesture(minimumDistance: 5))
                    .updating($state) { value, state, _ in state = value.text }
                    .onChanged { print("changed \($0.text)") }
                    .onEnded { print("ended \($0.text)") })
            Color.blue.frame(height: 50).gesture(
                LongPressGesture(minimumDuration: 0.3).onChanged { print("changed \($0)") }.onEnded { print("ended \($0)") })
            Color.green.frame(height: 50).gesture(
                TapGesture().sequenced(before: DragGesture(minimumDistance: 5)).onEnded { print("ended \($0.text)") })
            Color.white.frame(height: 50).gesture(
                TapGesture().sequenced(before: TapGesture()).onEnded { print("ended \($0.text)") })
            Color.black.frame(height: 50).gesture(
                DragGesture(minimumDistance: 5).sequenced(before: DragGesture(minimumDistance: 5))
                    .onChanged { print("changed \($0.text)") }.onEnded { print("ended \($0.text)") })
        }
        .onChange(of: state) { print("state \($1)") }
    }
}

final class KeyWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var isKeyWindow: Bool { true }
}

enum Step { case down(CGFloat, CGFloat), move(CGFloat, CGFloat), up(CGFloat, CGFloat), wait(Double) }

setvbuf(stdout, nil, _IONBF, 0)
MainActor.assumeIsolated {
    NSApplication.shared.setActivationPolicy(.prohibited)
    let bounds = CGRect(x: 0, y: 0, width: 200, height: 250)
    let host = NSHostingView(rootView: Gestures().frame(width: 200, height: 250))
    host.frame = bounds
    let isKey = CommandLine.arguments.contains("--key"), type = isKey ? KeyWindow.self : NSWindow.self
    let window = type.init(contentRect: bounds, styleMask: [.borderless], backing: .buffered, defer: false)
    window.contentView = host
    window.alphaValue = 0
    window.setFrameOrigin(CGPoint(x: -5000, y: -5000))
    window.orderFrontRegardless()
    if isKey { window.makeKeyAndOrderFront(nil) }

    func wait(_ time: Double) { RunLoop.main.run(until: Date(timeIntervalSinceNow: time)) }
    func send(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat) {
        window.sendEvent(NSEvent.mouseEvent(with: type, location: CGPoint(x: x, y: 250 - y), modifierFlags: [],
                                            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                            context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!)
        wait(0.02)
    }
    func run(_ name: String, _ steps: Step...) {
        print("\(name):")
        for step in steps {
            switch step {
            case let .down(x, y): send(.leftMouseDown, x, y)
            case let .move(x, y): send(.leftMouseDragged, x, y)
            case let .up(x, y): send(.leftMouseUp, x, y)
            case let .wait(time): wait(time)
            }
        }
        wait(0.6)
    }
    wait(0.3)
    run("hold and drag", .down(50, 20), .wait(0.45), .move(53, 20), .move(60, 22), .move(80, 30), .up(80, 30))
    run("press briefly", .down(50, 20), .wait(0.1), .up(50, 20))
    run("hold", .down(50, 20), .wait(0.45), .up(50, 20))
    run("move too soon", .down(50, 20), .wait(0.1), .move(80, 20), .wait(0.4), .up(80, 20))
    run("long press", .down(50, 70), .wait(0.45), .move(53, 70), .up(50, 70))
    run("short press", .down(50, 70), .wait(0.1), .up(50, 70))
    run("tap, drag", .down(50, 120), .up(50, 120), .wait(0.1), .down(60, 120), .move(80, 120), .up(90, 120))
    run("tap, tap", .down(50, 170), .up(50, 170), .wait(0.1), .down(60, 170), .up(60, 170))
    run("drag, drag", .down(50, 220), .move(80, 220), .up(80, 220), .wait(0.1), .down(60, 220), .move(80, 220), .up(90, 220))
    print("done")
}
