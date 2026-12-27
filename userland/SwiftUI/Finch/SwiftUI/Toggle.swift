// SPDX-License-Identifier: MIT OR Apache-2.0
//
// Toggle, to Apple's interface: on macOS, a checkbox with the label beside it (the default
// toggle style). Upstream's resolves through toggle styles that aren't finished; this
// replaces it, keeping its state: one Bool, or several shown as mixed when they differ.

import SwiftUICore

@available(OpenSwiftUI_v1_0, *)
@MainActor
@preconcurrency
public struct Toggle<Label>: View where Label: View {
    @Binding var toggleState: ToggleState
    var label: Label
    @Environment(\._finchInToolbar) private var inToolbar
    @Environment(\._finchToggleStyles) private var toggleStyles
    @Environment(\._finchLabelLook) private var look

    public init(isOn: Binding<Bool>, @ViewBuilder label: () -> Label) {
        self.init(toggledOn: [isOn], label: label)
    }

    @available(OpenSwiftUI_v4_0, *)
    public init<C>(sources: C, isOn: KeyPath<C.Element, Binding<Bool>>, @ViewBuilder label: () -> Label)
        where C: RandomAccessCollection {
        self.init(toggledOn: sources.lazy.map { $0[keyPath: isOn] }, label: label)
    }

    nonisolated init<C>(toggledOn: C, @ViewBuilder label: () -> Label) where C: Collection, C.Element == Binding<Bool> {
        self.label = label()
        _toggleState = Binding(get: {
            ToggleState.stateFor(item: true, in: toggledOn)
        }, set: { value in
            for binding in toggledOn {
                binding.wrappedValue = value == .on
            }
        })
    }

    @MainActor
    @preconcurrency
    public var body: some View {
        let configuration = ToggleStyleConfiguration(
            label: .init(),
            isOn: $toggleState.projecting(ToggleStateBool()),
            toggleState: $toggleState,
            isMixed: false,
            effect: .binding
        )
        Group { styled(configuration) }
            ._finchAccessibilityControl {
                $0.traits = .init(adding: toggleState == .on ? [AccessibilityTrait.isCheckbox, .isSelected] : [.isCheckbox])
                $0.actions = [AnyAccessibilityAction(action: AccessibilityVoidAction(kind: .default), label: nil, image: nil, handler: { _ in
                    toggleState = toggleState == .on ? .off : .on
                    return .success
                }, bridged: false)]
            }
    }

    @ViewBuilder
    private func styled(_ configuration: ToggleStyleConfiguration) -> some View {
        if inToolbar {
            // in a toolbar, as Apple's: a button showing the label's icon, shaded when on
            Button {
                toggleState = toggleState == .on ? .off : .on
            } label: {
                label.labelStyle(.iconOnly)
            }
            .padding(.horizontal, 5)
            .padding(.vertical, 3)
            .background(RoundedRectangle(cornerRadius: 5).fill(Color.primary.opacity(toggleState == .on ? 0.12 : 0)))
        } else if let style = toggleStyles.last {
            // toggles the style draws have the style around it; its label, all of them
            style.body(configuration)
                .environment(\._finchToggleStyles, Array(toggleStyles.dropLast()))
                .viewAlias(ToggleStyleConfiguration.Label.self) { label.environment(\._finchToggleStyles, toggleStyles) }
        } else if look == .grouped {
            SwitchToggleStyle().makeBody(configuration: configuration).controlSize(.mini)
                .viewAlias(ToggleStyleConfiguration.Label.self) { label }
        } else {
            HStack(spacing: 6) {
                _FinchCheckbox(state: $toggleState).fixedSize()
                _FinchControlLabel(label: label)
            }
        }
    }
}

@available(*, unavailable)
extension Toggle: Sendable {}

private struct _FinchToggleStylesKey: EnvironmentKey {
    static var defaultValue: [_FinchAnyToggleStyle] { [] }
}

extension EnvironmentValues {
    var _finchToggleStyles: [_FinchAnyToggleStyle] {
        get { self[_FinchToggleStylesKey.self] }
        set { self[_FinchToggleStylesKey.self] = newValue }
    }
}

struct _FinchAnyToggleStyle: @unchecked Sendable {
    let body: (ToggleStyleConfiguration) -> AnyView

    @MainActor
    init<S: ToggleStyle>(_ style: S) {
        body = { configuration in
            AnyView(_FinchStyleView(style: style, configuration: configuration) { style, configuration in
                MainActor.assumeIsolated { AnyView(style.makeBody(configuration: configuration)) }
            })
        }
    }
}

@available(OpenSwiftUI_v1_0, *)
extension Toggle where Label == Text {
    nonisolated public init(_ titleKey: LocalizedStringKey, isOn: Binding<Bool>) {
        self.init(toggledOn: [isOn]) { Text(titleKey) }
    }

    @_disfavoredOverload
    nonisolated public init<S>(_ title: S, isOn: Binding<Bool>) where S: StringProtocol {
        self.init(toggledOn: [isOn]) { Text(title) }
    }

    @available(OpenSwiftUI_v4_0, *)
    nonisolated public init<C>(_ titleKey: LocalizedStringKey, sources: C, isOn: KeyPath<C.Element, Binding<Bool>>)
        where C: RandomAccessCollection {
        self.init(toggledOn: sources.lazy.map { $0[keyPath: isOn] }) { Text(titleKey) }
    }

    @available(OpenSwiftUI_v4_0, *)
    @_disfavoredOverload
    nonisolated public init<S, C>(_ title: S, sources: C, isOn: KeyPath<C.Element, Binding<Bool>>)
        where S: StringProtocol, C: RandomAccessCollection {
        self.init(toggledOn: sources.lazy.map { $0[keyPath: isOn] }) { Text(title) }
    }
}
