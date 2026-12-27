// SPDX-License-Identifier: MIT OR Apache-2.0
// SwiftUI's VideoPlayer (_AVKit_SwiftUI): the player view it makes and the view over the picture.
import AppKit
import AVKit
import SwiftUI

struct Mark: NSViewRepresentable {
    final class MarkView: NSView { var name = "" }
    let name: String
    func makeNSView(context: Context) -> MarkView { MarkView() }
    func updateNSView(_ view: MarkView, context: Context) { view.name = name }
}

@MainActor func find<T: NSView>(_ type: T.Type, in view: NSView) -> T? {
    (view as? T) ?? view.subviews.lazy.compactMap { find(type, in: $0) }.first
}

@MainActor func show<Content: View>(_ name: String, _ content: Content) {
    let hosting = NSHostingView(rootView: content.frame(width: 320, height: 180))
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 180), styleMask: [.borderless], backing: .buffered, defer: true)
    window.contentView = hosting
    hosting.layoutSubtreeIfNeeded()
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))
    let player = find(AVPlayerView.self, in: hosting)
    print("\(name): view \(player != nil) size \(player?.frame.size ?? .zero) player \(player?.player != nil) mark \(find(Mark.MarkView.self, in: hosting)?.name ?? "none")")
}

@main struct Test {
    @MainActor static func main() {
        _ = NSApplication.shared
        show("alone", VideoPlayer(player: nil))
        show("with a view over it", VideoPlayer(player: nil) { Mark(name: "over") })
        print(type(of: VideoPlayer(player: nil)))
    }
}
