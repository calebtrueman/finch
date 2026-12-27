// SPDX-License-Identifier: MIT OR Apache-2.0
//
// AppKit gesture recognizers as gestures of a view: the recognizer is the hosting view's, and
// sees the events that begin over the view.

public import AppKit
public import SwiftUICore

@available(macOS 26.0, *)
@MainActor
@preconcurrency
public protocol NSGestureRecognizerRepresentable {
    associatedtype NSGestureRecognizerType: NSGestureRecognizer
    associatedtype Coordinator = Void
    typealias Context = NSGestureRecognizerRepresentableContext<Self>
    typealias CoordinateSpaceConverter = NSGestureRecognizerRepresentableCoordinateSpaceConverter

    @MainActor @preconcurrency func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator
    @MainActor @preconcurrency func makeNSGestureRecognizer(context: Context) -> NSGestureRecognizerType
    @MainActor @preconcurrency func updateNSGestureRecognizer(_ recognizer: NSGestureRecognizerType, context: Context)
    @MainActor @preconcurrency func handleNSGestureRecognizerAction(_ recognizer: NSGestureRecognizerType, context: Context)
}

@available(macOS 26.0, *)
extension NSGestureRecognizerRepresentable {
    public func updateNSGestureRecognizer(_ recognizer: NSGestureRecognizerType, context: Context) {}
    public func handleNSGestureRecognizerAction(_ recognizer: NSGestureRecognizerType, context: Context) {}
}

@available(macOS 26.0, *)
extension NSGestureRecognizerRepresentable where Coordinator == () {
    public func makeCoordinator(converter: CoordinateSpaceConverter) {}
}

@available(macOS 26.0, *)
public struct NSGestureRecognizerRepresentableContext<Representable> where Representable: NSGestureRecognizerRepresentable {
    public let coordinator: Representable.Coordinator
    public let converter: NSGestureRecognizerRepresentableCoordinateSpaceConverter
}

@available(*, unavailable) extension NSGestureRecognizerRepresentableContext: Sendable {}

/// The recognizer's points in the view's coordinate spaces.
@available(macOS 26.0, *)
public struct NSGestureRecognizerRepresentableCoordinateSpaceConverter {
    let place: _FinchRecognizerPlace

    public func convert(globalPoint: CGPoint, to coordinateSpace: some CoordinateSpaceProtocol = .local) -> CGPoint {
        MainActor.assumeIsolated { place.convert(globalPoint, coordinateSpace) }
    }

    public var localLocation: CGPoint { location(in: .local) }
    public var localVelocity: CGPoint? { velocity(in: .local) }
    public var localTranslation: CGPoint? { translation(in: .local) }

    public func location(in coordinateSpace: some CoordinateSpaceProtocol) -> CGPoint {
        MainActor.assumeIsolated {
            guard let recognizer = place.recognizer, let view = recognizer.view else { return .zero }
            return place.convert(recognizer.location(in: view), coordinateSpace)
        }
    }

    // Spaces are moved from one another, not turned or scaled: a distance is the same in all.
    public func velocity(in coordinateSpace: some CoordinateSpaceProtocol) -> CGPoint? {
        MainActor.assumeIsolated { (place.recognizer as? NSPanGestureRecognizer).map { $0.velocity(in: $0.view) } }
    }

    public func translation(in coordinateSpace: some CoordinateSpaceProtocol) -> CGPoint? {
        MainActor.assumeIsolated { (place.recognizer as? NSPanGestureRecognizer).map { $0.translation(in: $0.view) } }
    }
}

@available(*, unavailable) extension NSGestureRecognizerRepresentableCoordinateSpaceConverter: Sendable {}

/// Where the view with the gesture is.
@MainActor
final class _FinchRecognizerPlace {
    var proxy: GeometryProxy?
    weak var recognizer: NSGestureRecognizer?

    func convert(_ point: CGPoint, _ space: some CoordinateSpaceProtocol) -> CGPoint {
        guard let proxy else { return point }
        let global = proxy.frame(in: .global), wanted = proxy.frame(in: space)
        return CGPoint(x: point.x - global.minX + wanted.minX, y: point.y - global.minY + wanted.minY)
    }
}

@available(macOS 26.0, *)
extension View {
    nonisolated public func gesture(_ representable: some NSGestureRecognizerRepresentable) -> some View {
        background(GeometryReader { proxy in RecognizerHost(representable: representable, proxy: proxy) })
    }
}

@available(macOS 26.0, *)
private struct RecognizerHost<Representable: NSGestureRecognizerRepresentable>: NSViewRepresentable {
    var representable: Representable
    var proxy: GeometryProxy

    final class PlaceView: NSView, NSGestureRecognizerDelegate {
        var representable: Representable?
        let place = _FinchRecognizerPlace()
        var recognizer: Representable.NSGestureRecognizerType?
        var coordinator: Representable.Coordinator?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        private var context: Representable.Context? {
            coordinator.map { .init(coordinator: $0, converter: .init(place: place)) }
        }

        func update() {
            guard let representable else { return }
            if coordinator == nil { coordinator = representable.makeCoordinator(converter: .init(place: place)) }
            guard let context else { return }
            if recognizer == nil {
                let made = representable.makeNSGestureRecognizer(context: context)
                made.target = self
                made.action = #selector(act(_:))
                if made.delegate == nil { made.delegate = self }
                recognizer = made
                place.recognizer = made
                attach()
            }
            representable.updateNSGestureRecognizer(recognizer!, context: context)
        }

        /// The hosting view gets the mouse's events for all its views.
        private func attach() {
            guard let recognizer, window != nil else { return }
            var host: NSView? = superview
            while let view = host, !(view is any _FinchHostingView) { host = view.superview }
            guard let host, recognizer.view !== host else { return }
            recognizer.view?.removeGestureRecognizer(recognizer)
            host.addGestureRecognizer(recognizer)
        }

        func detach() {
            if let recognizer { recognizer.view?.removeGestureRecognizer(recognizer) }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil { detach() } else { attach() }
        }

        func gestureRecognizer(_ recognizer: NSGestureRecognizer, shouldAttemptToRecognizeWith event: NSEvent) -> Bool {
            bounds.contains(convert(event.locationInWindow, from: nil))
        }

        @objc func act(_ sender: NSGestureRecognizer) {
            guard let recognizer, let context else { return }
            representable?.handleNSGestureRecognizerAction(recognizer, context: context)
        }
    }

    func makeNSView(context: Context) -> PlaceView { PlaceView() }

    func updateNSView(_ view: PlaceView, context: Context) {
        view.representable = representable
        view.place.proxy = proxy
        view.update()
    }

    static func dismantleNSView(_ view: PlaceView, coordinator: ()) { view.detach() }
}

protocol _FinchHostingView: NSView {}
extension NSHostingView: _FinchHostingView {}
