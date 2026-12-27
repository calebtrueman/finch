// SPDX-License-Identifier: MIT OR Apache-2.0
//
// Sizing rules for sheets and popovers. The presenter measures the content, then applies
// the rule's proposed size before it opens or updates the window.

@_spi(ForOpenSwiftUIOnly) import SwiftUICore

@available(macOS 15.0, *)
public protocol PresentationSizing {
    func proposedSize(for root: PresentationSizingRoot, context: PresentationSizingContext) -> ProposedViewSize
}

@available(macOS 15.0, *)
public struct PresentationSizingRoot {
    private var measure: (ProposedViewSize) -> CGSize

    init(measure: @escaping (ProposedViewSize) -> CGSize) {
        self.measure = measure
    }

    public func sizeThatFits(_ proposal: ProposedViewSize) -> CGSize {
        measure(proposal)
    }
}

@available(macOS 15.0, *)
public struct PresentationSizingContext {}

@available(macOS 15.0, *)
public struct FittedPresentationSizing: PresentationSizing, Sendable {
    public init() {}

    public func proposedSize(for root: PresentationSizingRoot, context: PresentationSizingContext) -> ProposedViewSize {
        let size = root.sizeThatFits(ProposedViewSize(width: nil, height: nil))
        return ProposedViewSize(width: size.width, height: size.height)
    }
}

@available(macOS 15.0, *)
extension PresentationSizing where Self == FittedPresentationSizing {
    public static var fitted: FittedPresentationSizing { FittedPresentationSizing() }
}

/// The sheet's own widths: a form's is 470 points at any content, a page has paper's proportions.
@available(macOS 15.0, *)
public struct FormPresentationSizing: PresentationSizing, Sendable {
    public func proposedSize(for root: PresentationSizingRoot, context: PresentationSizingContext) -> ProposedViewSize {
        ProposedViewSize(width: 470, height: 400)
    }
}

@available(macOS 15.0, *)
extension PresentationSizing where Self == FormPresentationSizing {
    public static var form: FormPresentationSizing { .init() }
}

@available(macOS 15.0, *)
public struct PagePresentationSizing: PresentationSizing, Sendable {
    public func proposedSize(for root: PresentationSizingRoot, context: PresentationSizingContext) -> ProposedViewSize {
        ProposedViewSize(width: 600, height: 600 * 2.0.squareRoot())
    }
}

@available(macOS 15.0, *)
extension PresentationSizing where Self == PagePresentationSizing {
    public static var page: PagePresentationSizing { .init() }
}

/// A form's width, and the height the content wants there.
@available(macOS 15.0, *)
public struct AutomaticPresentationSizing: PresentationSizing, Sendable {
    public func proposedSize(for root: PresentationSizingRoot, context: PresentationSizingContext) -> ProposedViewSize {
        ProposedViewSize(width: 470, height: nil)
    }
}

@available(macOS 15.0, *)
extension PresentationSizing where Self == AutomaticPresentationSizing {
    public static var automatic: AutomaticPresentationSizing { .init() }
}

/// Another sizing with some of the content's own lengths.
@available(macOS 15.0, *)
private struct AxisFittedSizing<Base: PresentationSizing>: PresentationSizing {
    var base: Base
    var horizontal: Bool, vertical: Bool

    func proposedSize(for root: PresentationSizingRoot, context: PresentationSizingContext) -> ProposedViewSize {
        var size = base.proposedSize(for: root, context: context)
        if horizontal { size.width = nil }
        if vertical { size.height = nil }
        return size
    }
}

/// Another sizing that grows with its content, and never shrinks below what it proposed.
@available(macOS 15.0, *)
private struct StickySizing<Base: PresentationSizing>: PresentationSizing {
    var base: Base
    var horizontal: Bool, vertical: Bool

    func proposedSize(for root: PresentationSizingRoot, context: PresentationSizingContext) -> ProposedViewSize {
        var size = base.proposedSize(for: root, context: context)
        let content = root.sizeThatFits(size)
        if horizontal { size.width = max(content.width, size.width ?? 10) }
        if vertical { size.height = max(content.height, size.height ?? 10) }
        return size
    }
}

@available(macOS 15.0, *)
extension PresentationSizing {
    public func fitted(horizontal: Bool, vertical: Bool) -> some PresentationSizing {
        AxisFittedSizing(base: self, horizontal: horizontal, vertical: vertical)
    }

    public func sticky(horizontal: Bool = false, vertical: Bool = false) -> some PresentationSizing {
        StickySizing(base: self, horizontal: horizontal, vertical: vertical)
    }
}

struct _FinchPresentationSizingPolicy {
    var sizeThatFits: (@escaping (ProposedViewSize) -> CGSize) -> CGSize
}

private struct _FinchPresentationSizingKey: EnvironmentKey {
    static var defaultValue: _FinchPresentationSizingPolicy? { nil }
}

extension EnvironmentValues {
    var _finchPresentationSizing: _FinchPresentationSizingPolicy? {
        get { self[_FinchPresentationSizingKey.self] }
        set { self[_FinchPresentationSizingKey.self] = newValue }
    }
}

@available(macOS 15.0, *)
extension View {
    nonisolated public func presentationSizing(_ sizing: some PresentationSizing) -> some View {
        let policy = _FinchPresentationSizingPolicy { measure in
            let root = PresentationSizingRoot { measure($0) }
            let naturalSize = root.sizeThatFits(ProposedViewSize(width: nil, height: nil))
            let proposal = sizing.proposedSize(for: root, context: PresentationSizingContext())
            return root.sizeThatFits(ProposedViewSize(width: proposal.width ?? naturalSize.width,
                                                     height: proposal.height ?? naturalSize.height))
        }
        return environment(\._finchPresentationSizing, policy)
    }
}
