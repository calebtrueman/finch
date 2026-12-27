// SPDX-License-Identifier: MIT OR Apache-2.0
//
// A button's border shape as a shape: alone it is its rectangle, drawn in a view it is the
// border of the buttons there.

public import SwiftUICore

extension ButtonBorderShape {
    /// The shape buttons in an environment have.
    static func path(in rect: CGRect, inset amount: CGFloat, environment: EnvironmentValues?) -> Path {
        guard let environment else { return Path(rect.insetBy(dx: amount, dy: amount)) }
        return switch environment._buttonBorderShape.guts {
        case .automatic, .capsule: Capsule(style: .continuous).inset(by: amount).path(in: rect)
        case .roundedRectangleAutomatic: RoundedRectangle(cornerRadius: 6, style: .continuous).inset(by: amount).path(in: rect)
        case let .roundedRectangle(radius): RoundedRectangle(cornerRadius: radius, style: .continuous).inset(by: amount).path(in: rect)
        case .circle: Circle().inset(by: amount).path(in: rect)
        }
    }
}

@available(macOS 14.0, *)
extension ButtonBorderShape: Shape {
    nonisolated public func path(in rect: CGRect) -> Path {
        guard var environment = GeometryProxy.current?.environment else { return Path(rect) }
        // (the automatic shape is the one around it)
        if guts != .automatic { environment._buttonBorderShape = self }
        return Self.path(in: rect, inset: 0, environment: environment)
    }
}

@available(macOS 14.0, *)
extension ButtonBorderShape: InsettableShape {
    /// (An inset one is the shape around it, whichever this is, as Apple's.)
    @inlinable
    nonisolated public func inset(by amount: CGFloat) -> some InsettableShape { _Inset(amount: amount) }

    @usableFromInline
    @frozen
    struct _Inset: InsettableShape {
        @usableFromInline var amount: CGFloat

        @inlinable
        init(amount: CGFloat) { self.amount = amount }

        @usableFromInline
        nonisolated func path(in rect: CGRect) -> Path {
            ButtonBorderShape.path(in: rect, inset: amount, environment: GeometryProxy.current?.environment)
        }

        @usableFromInline nonisolated var layoutDirectionBehavior: LayoutDirectionBehavior { .fixed }

        @usableFromInline
        var animatableData: CGFloat {
            get { amount }
            set { amount = newValue }
        }

        @inlinable
        nonisolated func inset(by amount: CGFloat) -> _Inset {
            var copy = self
            copy.amount += amount
            return copy
        }
    }
}

@available(macOS 14.0, *)
extension Shape where Self == ButtonBorderShape {
    public static var buttonBorder: ButtonBorderShape { .automatic }
}
