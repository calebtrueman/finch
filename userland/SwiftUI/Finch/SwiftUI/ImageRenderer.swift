// SPDX-License-Identifier: MIT OR Apache-2.0
//
// Render a SwiftUI view into an AppKit bitmap for export or drawing.

public import AppKit
public import Combine
public import Observation
public import SwiftUICore

@available(macOS 13.0, *)
@MainActor
public final class ImageRenderer<Content>: ObservableObject where Content: View {
    public typealias ObjectWillChangePublisher = PassthroughSubject<Void, Never>

    public let objectWillChange = PassthroughSubject<Void, Never>()

    public var content: Content {
        didSet { changed() }
    }

    public var proposedSize = ProposedViewSize.unspecified {
        didSet { changed() }
    }

    public var scale: CGFloat = 1 {
        didSet { changed() }
    }

    public var isOpaque = false {
        didSet { changed() }
    }

    public var colorMode: ColorRenderingMode = .nonLinear {
        didSet { changed() }
    }

    private var dynamicRange: Any?

    @available(macOS 26.0, *)
    public var allowedDynamicRange: Image.DynamicRange? {
        get { dynamicRange as? Image.DynamicRange }
        set {
            dynamicRange = newValue
            changed()
        }
    }

    @usableFromInline
    final var observationEnabled = false

    /// Whether what reads `cgImage` is told, by observation, that the image isn't as it was.
    @available(macOS 14.2, *)
    @_alwaysEmitIntoClient
    public var isObservationEnabled: Bool {
        get { observationEnabled }
        set { observationEnabled = newValue }
    }

    // (an ObservationRegistrar, for macOS 14 on)
    private let registrar: Any?
    /// The view last rendered, whose content's state and dependencies live on.
    private var hostingView: Host?

    public init(content: Content) {
        self.content = content
        if #available(macOS 14.0, *) { registrar = ObservationRegistrar() } else { registrar = nil }
    }

    /// The image would be another now.
    private func changed() {
        // (told once until the next image)
        hostingView?.changed = nil
        objectWillChange.send()
        if #available(macOS 14.0, *), observationEnabled, let registrar = registrar as? ObservationRegistrar {
            registrar.withMutation(of: self, keyPath: \.cgImage) {}
        }
    }

    public var cgImage: CGImage? {
        if #available(macOS 14.0, *), observationEnabled, let registrar = registrar as? ObservationRegistrar {
            registrar.access(self, keyPath: \.cgImage)
        }
        return makeBitmap(scale: scale)
    }

    /// Hosts the content, and says when something it depends on changed after it was rendered.
    private final class Host: NSHostingView<AnyView> {
        var changed: (() -> Void)?

        override var needsLayout: Bool {
            get { super.needsLayout }
            set {
                super.needsLayout = newValue
                guard newValue, let changed else { return }
                self.changed = nil
                DispatchQueue.main.async(execute: changed)
            }
        }
    }

    @available(macOS 13.0, *)
    public func render(
        rasterizationScale: CGFloat = 1,
        renderer: (CGSize, (CGContext) -> Void) -> Void
    ) {
        let outputScale = scale * rasterizationScale
        guard rasterizationScale.isFinite, rasterizationScale > 0,
              outputScale.isFinite, outputScale > 0,
              let image = makeBitmap(scale: outputScale) else { return }

        let imageSize = CGSize(width: CGFloat(image.width) / outputScale,
                               height: CGFloat(image.height) / outputScale)
        renderer(imageSize) { context in
            context.draw(image, in: CGRect(origin: .zero, size: imageSize))
        }
    }

    public var nsImage: NSImage? {
        guard let image = cgImage, scale.isFinite, scale > 0 else { return nil }
        return NSImage(cgImage: image, size: CGSize(width: CGFloat(image.width) / scale,
                                                    height: CGFloat(image.height) / scale))
    }

    private func makeBitmap(scale: CGFloat) -> CGImage? {
        guard scale.isFinite, scale > 0 else { return nil }

        let root: AnyView
        if #available(macOS 26.0, *), let range = dynamicRange as? Image.DynamicRange {
            root = AnyView(AnyView(content).environment(\.allowedDynamicRange, range))
        } else {
            root = AnyView(content)
        }

        let rootView = AnyView(root._finchWithoutDisplayOptions())
        let hostingView = hostingView ?? Host(rootView: rootView)
        hostingView.changed = nil
        hostingView._finchDrawsFrames = false
        if self.hostingView == nil { self.hostingView = hostingView } else { hostingView._finchReplaceRootView(rootView) }
        defer { hostingView.changed = { [weak self] in self?.changed() } }
        hostingView.layoutSubtreeIfNeeded()
        let fittingSize = hostingView.fittingSize
        let size = CGSize(width: max(0, proposedSize.width ?? fittingSize.width),
                          height: max(0, proposedSize.height ?? fittingSize.height))
        guard size.width > 0, size.height > 0 else { return nil }

        hostingView.setFrameSize(size)
        hostingView.layoutSubtreeIfNeeded()
        let pixelsWide = max(1, Int(ceil(size.width * scale)))
        let pixelsHigh = max(1, Int(ceil(size.height * scale)))
        let colorSpaceName: CFString
        switch colorMode {
        case .nonLinear: colorSpaceName = CGColorSpace.sRGB
        case .linear: colorSpaceName = CGColorSpace.linearSRGB
        case .extendedLinear: colorSpaceName = CGColorSpace.extendedLinearSRGB
        }
        guard let colorSpace = CGColorSpace(name: colorSpaceName) else { return nil }
        let usesExtendedRange: Bool
        switch colorMode {
        case .nonLinear, .linear: usesExtendedRange = false
        case .extendedLinear: usesExtendedRange = true
        }
        let bitsPerComponent = usesExtendedRange ? 16 : 8
        var bitmapInfo = isOpaque ? CGImageAlphaInfo.noneSkipLast.rawValue : CGImageAlphaInfo.premultipliedLast.rawValue
        if usesExtendedRange {
            bitmapInfo |= CGBitmapInfo.floatComponents.rawValue | CGBitmapInfo.byteOrder16Little.rawValue
        }
        guard let context = CGContext(data: nil,
                                      width: pixelsWide,
                                      height: pixelsHigh,
                                      bitsPerComponent: bitsPerComponent,
                                      bytesPerRow: 0,
                                      space: colorSpace,
                                      bitmapInfo: bitmapInfo) else { return nil }

        context.scaleBy(x: scale, y: scale)
        // (into the bitmap: the view has no window whose context it could draw in)
        hostingView.displayIgnoringOpacity(hostingView.bounds, in: NSGraphicsContext(cgContext: context, flipped: false))
        return context.makeImage()
    }
}

@available(macOS 14.0, *)
extension ImageRenderer: Observable {}
