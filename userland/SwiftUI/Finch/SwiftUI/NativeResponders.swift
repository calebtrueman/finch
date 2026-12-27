// SPDX-License-Identifier: MIT OR Apache-2.0
//
// The place of an AppKit view (a text field, a button, an app's NSViewRepresentable) among the
// responders of the view it is in: focus states find it there and it reports the focus to them.

import AppKit
import OpenAttributeGraphShims
@_spi(ForOpenSwiftUIOnly)
import SwiftUICore

final class _FinchNativeViewResponder: NSViewResponder {
    /// AppKit finds the view a click is for: this one is for the focus only.
    override func containsGlobalPoints(_ points: [CGPoint], cacheKey: UInt32?, options: ContainsPointsOptions) -> ContainsPointsResult {
        ContainsPointsResult(mask: BitVector64(), priority: 0, children: [])
    }
}

/// The responder of a native view, kept to the view it is of now.
struct _FinchNativeResponders<Content>: StatefulRule where Content: PlatformViewRepresentable {
    @Attribute var view: ViewLeafView<Content>
    let responder: _FinchNativeViewResponder

    typealias Value = [ViewResponder]

    mutating func updateValue() {
        let platformView = view.platformView
        responder.hostView = platformView
        responder.preferredFocusableView = platformView
        if !hasValue { value = [responder] }
    }
}
