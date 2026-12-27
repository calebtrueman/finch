// SPDX-License-Identifier: MIT OR Apache-2.0
// Hosting views that come and go while their views animate, drawn off the main thread, in several
// processes at once, each of which exits in the middle of it: nothing crashes. (Exiting used to
// take the attribute graph's memory away from under the drawing.)
//   swiftui-stress-test [ROUNDS [SECONDS]]
import AppKit
import SwiftUI

struct Wave: Shape {
    var phase: Double
    var animatableData: Double { get { phase } set { phase = newValue } }

    nonisolated func path(in rect: CGRect) -> Path {
        Path(ellipseIn: rect.insetBy(dx: phase * 5, dy: phase * 3))
    }
}

struct Moving: View {
    var index: Int
    @State private var away = false

    var body: some View {
        HStack {
            Rectangle().fill(away ? .red : .blue).frame(width: 20, height: 20).offset(x: away ? 90 : 0).opacity(away ? 0.3 : 1)
            Circle().scaleEffect(away ? 0.2 : 1).rotationEffect(.degrees(away ? 180 : 0)).blur(radius: away ? 3 : 0)
            Wave(phase: away ? 1 : 0).fill(.purple)
            Text("view \(index)").foregroundStyle(away ? .green : .orange).offset(y: away ? 10 : -10)
            Capsule().phaseAnimator([0.2, 1]) { view, phase in view.opacity(phase) } animation: { _ in .linear(duration: 0.1) }
        }
        .onAppear { withAnimation(.linear(duration: 0.2 + Double(index % 5) / 10).repeatForever()) { away = true } }
    }
}

@MainActor func animate(for seconds: Double, thenExitingFor more: Double) {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 300), styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    let content = NSView(frame: window.contentLayoutRect)
    window.contentView = content
    let end = Date(timeIntervalSinceNow: seconds)
    var index = 0, views: [NSHostingView<Moving>] = []
    // (a new root view is what has hosting views go on drawing by themselves)
    func change() {
        for view in views {
            view.rootView = Moving(index: index)
            view.layoutSubtreeIfNeeded()
            index += 1
        }
    }
    func round() {
        autoreleasepool {
            if views.count > 5 { views.remove(at: index * 7 % 6).removeFromSuperview() }
            let view = NSHostingView(rootView: Moving(index: index))
            view.frame = NSRect(x: 0, y: index % 6 * 50, width: 300, height: 50)
            views.append(view)
            content.addSubview(view)
            index += 1
            if index % 3 == 0 { _ = ImageRenderer(content: Moving(index: index)).cgImage }
            RunLoop.main.run(until: Date(timeIntervalSinceNow: Double(index % 4) * 0.01))
            change()
        }
        usleep(UInt32(index % 5) * 4000)
    }
    while Date() < end { round() }
    change()
    // exit, but slowly: views are drawn after the libraries' destructors have run
    finalize(nil)
    let last = Date(timeIntervalSinceNow: more)
    while Date() < last { round() }
    _exit(0)
}

/// What exit(3) does first: it runs what is to run at the end of the process, destructors too.
@_silgen_name("__cxa_finalize") func finalize(_ image: UnsafeRawPointer?)

func start(_ seconds: Double) -> Process {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: Bundle.main.executablePath!)
    process.arguments = ["--animate", String(seconds)]
    try! process.run()
    return process
}

MainActor.assumeIsolated {
    let arguments = CommandLine.arguments
    if arguments.count > 2, arguments[1] == "--animate" {
        _ = NSApplication.shared
        animate(for: Double(arguments[2])!, thenExitingFor: 0.2)
    }
    printImage()
    let rounds = arguments.count > 1 ? Int(arguments[1])! : 3, seconds = arguments.count > 2 ? Double(arguments[2])! : 0.8
    var failed = 0
    for _ in 0..<rounds {
        let all = (0..<4).map { start(seconds + Double($0) * 0.05) }
        for process in all {
            process.waitUntilExit()
            if process.terminationStatus != 0 || process.terminationReason != .exit { failed += 1; print("a process ended with", process.terminationStatus) }
        }
    }
    print(failed == 0 ? "every process animated and exited" : "\(failed) of \(rounds * 4) processes failed")
}
