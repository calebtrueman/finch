// SPDX-License-Identifier: MIT OR Apache-2.0
//
// What AppKit asks a hosting view: where its first and last lines of text are, for constraints to
// baselines, and whether a menu command has something to act on in it.

import AppKit
@_spi(ForOpenSwiftUIOnly)
import SwiftUICore

extension NSHostingView {
    /// How far down the guide of the content's text is, and how high the content is, no higher than
    /// the view; nil for content without text.
    func _finchTextOffset(_ guide: VerticalAlignment) -> (offset: CGFloat?, height: CGFloat) {
        let content = sizeThatFits(_ProposedSize(bounds.size))
        let size = CGSize(width: min(content.width, bounds.width), height: min(content.height, bounds.height))
        return (explicitAlignment(of: guide, at: size), size.height)
    }
}
