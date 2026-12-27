// SPDX-License-Identifier: MIT OR Apache-2.0
// VideoPlayer: an AVPlayerView in SwiftUI, with a view of the program's between the picture and the controls.

@_exported public import AVKit
import AppKit
public import AVFoundation
public import SwiftUI

@available(macOS 11.0, *)
@MainActor @preconcurrency public struct VideoPlayer<VideoOverlay>: View where VideoOverlay: View {
    private let player: AVPlayer?
    private let videoOverlay: VideoOverlay

    @MainActor @preconcurrency public init(player: AVPlayer?, @ViewBuilder videoOverlay: () -> VideoOverlay) {
        self.player = player
        self.videoOverlay = videoOverlay()
    }

    @MainActor @preconcurrency public var body: some View {
        PlayerView(player: player, overlay: videoOverlay)
    }
}

@available(macOS 11.0, *)
extension VideoPlayer where VideoOverlay == EmptyView {
    @MainActor @preconcurrency public init(player: AVPlayer?) {
        self.init(player: player) { EmptyView() }
    }
}

@available(macOS 11.0, *)
extension VideoPlayer: Sendable {}

private struct PlayerView<Overlay: View>: NSViewRepresentable {
    let player: AVPlayer?
    let overlay: Overlay

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView(frame: .zero)
        view.player = player
        if Overlay.self != EmptyView.self, let content = view.contentOverlayView {
            let hosting = NSHostingView(rootView: overlay)
            hosting.frame = content.bounds
            hosting.autoresizingMask = [.width, .height]
            content.addSubview(hosting)
        }
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {
        if view.player !== player { view.player = player }
        (view.contentOverlayView?.subviews.first as? NSHostingView<Overlay>)?.rootView = overlay
    }
}
