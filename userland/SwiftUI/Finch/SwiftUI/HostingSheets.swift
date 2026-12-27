// SPDX-License-Identifier: MIT OR Apache-2.0
//
// Sheets of SwiftUI views on AppKit windows.

public import AppKit
public import SwiftUICore

@available(macOS 26.0, *)
extension NSWindow {
    /// A sheet `beginSheet(content:)` put up.
    public class HostingSheetRepresentation<Content> where Content: View {
        let controller: NSHostingController<Content>
        let window: NSWindow

        init(_ content: Content) {
            controller = NSHostingController(rootView: content)
            let size = controller.host.sizeThatFits(_ProposedSize(width: nil, height: nil))
            window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentViewController = controller
            window.setContentSize(size)
        }

        public var rootView: Content {
            get { controller.rootView }
            set { controller.rootView = newValue }
        }
    }

    @discardableResult
    @MainActor
    @preconcurrency
    public func beginSheet<V>(@ViewBuilder content: () -> V, completionHandler: (() -> Void)? = nil) -> HostingSheetRepresentation<V>
        where V: View {
        let sheet = HostingSheetRepresentation(content())
        beginSheet(sheet.window) { _ in completionHandler?() }
        return sheet
    }

    @MainActor
    @preconcurrency
    public func endSheet<V>(_ host: HostingSheetRepresentation<V>) where V: View { endSheet(host.window) }
}

@available(*, unavailable) extension NSWindow.HostingSheetRepresentation: Sendable {}
