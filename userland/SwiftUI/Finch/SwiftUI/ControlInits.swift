// SPDX-License-Identifier: MIT OR Apache-2.0
//
// Initializers that controls have by the dozen, to Apple's interface: titles with an image
// from an asset catalog, roles that label their button, configurations to draw again, and
// steppers with a field.

public import DeveloperToolsSupport
public import Foundation
@_spi(ForOpenSwiftUIOnly)
public import SwiftUICore

// MARK: - Titles with images

@available(macOS 14.0, *)
extension Button where Label == SwiftUI.Label<Text, Image> {
    @preconcurrency
    nonisolated public init(_ titleKey: LocalizedStringKey, image: ImageResource, action: @escaping @MainActor () -> Void) {
        self.init(role: nil, action: action) { SwiftUI.Label { Text(titleKey) } icon: { Image(image) } }
    }

    @preconcurrency
    @_disfavoredOverload
    nonisolated public init<S>(_ title: S, image: ImageResource, action: @escaping @MainActor () -> Void) where S: StringProtocol {
        self.init(role: nil, action: action) { SwiftUI.Label { Text(title) } icon: { Image(image) } }
    }

    @preconcurrency
    nonisolated public init(_ titleKey: LocalizedStringKey, image: ImageResource, role: ButtonRole?, action: @escaping @MainActor () -> Void) {
        self.init(role: role, action: action) { SwiftUI.Label { Text(titleKey) } icon: { Image(image) } }
    }

    @preconcurrency
    @_disfavoredOverload
    nonisolated public init<S>(_ title: S, image: ImageResource, role: ButtonRole?, action: @escaping @MainActor () -> Void) where S: StringProtocol {
        self.init(role: role, action: action) { SwiftUI.Label { Text(title) } icon: { Image(image) } }
    }
}

@available(macOS 14.0, *)
extension Toggle where Label == SwiftUI.Label<Text, Image> {
    nonisolated public init(_ titleKey: LocalizedStringKey, image: ImageResource, isOn: Binding<Bool>) {
        self.init(toggledOn: [isOn]) { SwiftUI.Label { Text(titleKey) } icon: { Image(image) } }
    }

    @_disfavoredOverload
    nonisolated public init<S>(_ title: S, image: ImageResource, isOn: Binding<Bool>)
        where S: StringProtocol {
        self.init(toggledOn: [isOn]) { SwiftUI.Label { Text(title) } icon: { Image(image) } }
    }

    nonisolated public init<C>(_ titleKey: LocalizedStringKey, image: ImageResource, sources: C, isOn: KeyPath<C.Element, Binding<Bool>>)
        where C: RandomAccessCollection {
        self.init(toggledOn: sources.lazy.map { $0[keyPath: isOn] }) { SwiftUI.Label { Text(titleKey) } icon: { Image(image) } }
    }

    @_disfavoredOverload
    nonisolated public init<S, C>(_ title: S, image: ImageResource, sources: C, isOn: KeyPath<C.Element, Binding<Bool>>)
        where S: StringProtocol, C: RandomAccessCollection {
        self.init(toggledOn: sources.lazy.map { $0[keyPath: isOn] }) { SwiftUI.Label { Text(title) } icon: { Image(image) } }
    }
}

@available(macOS 14.0, *)
extension Menu where Label == SwiftUI.Label<Text, Image> {
    nonisolated public init(_ titleKey: LocalizedStringKey, image: ImageResource, @ViewBuilder content: () -> Content) {
        self.init(label: SwiftUI.Label { Text(titleKey) } icon: { Image(image) }, content: content(), primaryAction: nil)
    }

    @_disfavoredOverload
    nonisolated public init<S>(_ title: S, image: ImageResource, @ViewBuilder content: () -> Content) where S: StringProtocol {
        self.init(label: SwiftUI.Label { Text(title) } icon: { Image(image) }, content: content(), primaryAction: nil)
    }

    nonisolated public init(_ titleKey: LocalizedStringKey, image: ImageResource, @ViewBuilder content: () -> Content, primaryAction: @escaping () -> Void) {
        self.init(label: SwiftUI.Label { Text(titleKey) } icon: { Image(image) }, content: content(), primaryAction: primaryAction)
    }
}

@available(macOS 14.0, *)
extension Picker where Label == SwiftUI.Label<Text, Image> {
    nonisolated public init(_ titleKey: LocalizedStringKey, image: ImageResource, selection: Binding<SelectionValue>,
                            @ViewBuilder content: () -> Content) {
        self.init(selection: _FinchPickerSelection(selection), label: SwiftUI.Label { Text(titleKey) } icon: { Image(image) }, content: content())
    }

    nonisolated public init<C>(_ titleKey: LocalizedStringKey, image: ImageResource, sources: C, selection: KeyPath<C.Element, Binding<SelectionValue>>,
                            @ViewBuilder content: () -> Content)
        where C: RandomAccessCollection, C.Element == Binding<SelectionValue> {
        self.init(selection: _FinchPickerSelection(sources: sources, selection: selection), label: SwiftUI.Label { Text(titleKey) } icon: { Image(image) }, content: content())
    }

    @_disfavoredOverload
    nonisolated public init<S>(_ title: S, image: ImageResource, selection: Binding<SelectionValue>,
                            @ViewBuilder content: () -> Content)
        where S: StringProtocol {
        self.init(selection: _FinchPickerSelection(selection), label: SwiftUI.Label { Text(title) } icon: { Image(image) }, content: content())
    }

    @_disfavoredOverload
    nonisolated public init<C, S>(_ title: S, image: ImageResource, sources: C, selection: KeyPath<C.Element, Binding<SelectionValue>>,
                            @ViewBuilder content: () -> Content)
        where C: RandomAccessCollection, S: StringProtocol, C.Element == Binding<SelectionValue> {
        self.init(selection: _FinchPickerSelection(sources: sources, selection: selection), label: SwiftUI.Label { Text(title) } icon: { Image(image) }, content: content())
    }

    @available(macOS 15.0, *)
    nonisolated public init(_ titleKey: LocalizedStringKey, image: ImageResource, selection: Binding<SelectionValue>,
                            @ViewBuilder content: () -> Content,
                            @ViewBuilder currentValueLabel: () -> some View) {
        self.init(selection: _FinchPickerSelection(selection), label: SwiftUI.Label { Text(titleKey) } icon: { Image(image) }, content: content())
    }

    @available(macOS 15.0, *)
    nonisolated public init<C>(_ titleKey: LocalizedStringKey, image: ImageResource, sources: C, selection: KeyPath<C.Element, Binding<SelectionValue>>,
                            @ViewBuilder content: () -> Content,
                            @ViewBuilder currentValueLabel: () -> some View)
        where C: RandomAccessCollection, C.Element == Binding<SelectionValue> {
        self.init(selection: _FinchPickerSelection(sources: sources, selection: selection), label: SwiftUI.Label { Text(titleKey) } icon: { Image(image) }, content: content())
    }

    @available(macOS 15.0, *)
    @_disfavoredOverload
    nonisolated public init<S>(_ title: S, image: ImageResource, selection: Binding<SelectionValue>,
                            @ViewBuilder content: () -> Content,
                            @ViewBuilder currentValueLabel: () -> some View)
        where S: StringProtocol {
        self.init(selection: _FinchPickerSelection(selection), label: SwiftUI.Label { Text(title) } icon: { Image(image) }, content: content())
    }

    @available(macOS 15.0, *)
    @_disfavoredOverload
    nonisolated public init<C, S>(_ title: S, image: ImageResource, sources: C, selection: KeyPath<C.Element, Binding<SelectionValue>>,
                            @ViewBuilder content: () -> Content,
                            @ViewBuilder currentValueLabel: () -> some View)
        where C: RandomAccessCollection, S: StringProtocol, C.Element == Binding<SelectionValue> {
        self.init(selection: _FinchPickerSelection(sources: sources, selection: selection), label: SwiftUI.Label { Text(title) } icon: { Image(image) }, content: content())
    }
}

// MARK: - Roles that label their button

@available(macOS 26.0, *)
extension Button where Label == DefaultButtonLabel {
    @preconcurrency
    nonisolated public init(role: ButtonRole, action: @escaping @MainActor () -> Void) {
        self.init(role: role, action: action) { DefaultButtonLabel(role: role) }
    }
}

/// What a button of a role says and shows without a label of its own.
@available(macOS 26.0, *)
public struct DefaultButtonLabel: View {
    var role: ButtonRole

    nonisolated init(role: ButtonRole) { self.role = role }

    @MainActor
    @preconcurrency
    public var body: some View {
        let (title, symbol): (LocalizedStringKey, String) = switch role {
        case .destructive: ("Delete", "trash")
        case .cancel: ("Cancel", "xmark")
        case .confirm: ("Done", "checkmark")
        default: ("Close", "xmark")
        }
        SwiftUI.Label { Text(title) } icon: { Image(systemName: symbol) }
    }
}

@available(*, unavailable) extension DefaultButtonLabel: Sendable {}

// MARK: - Configurations drawn again

@available(OpenSwiftUI_v2_0, *)
extension Toggle where Label == ToggleStyleConfiguration.Label {
    nonisolated public init(_ configuration: ToggleStyleConfiguration) {
        self.init(toggledOn: [configuration.$isOn]) { configuration.label }
    }
}

@available(OpenSwiftUI_v4_0, *)
extension LabeledContent where Label == LabeledContentStyleConfiguration.Label, Content == LabeledContentStyleConfiguration.Content {
    public init(_ configuration: LabeledContentStyleConfiguration) {
        self.init { configuration.content } label: { configuration.label }
    }
}

// MARK: - Localized resources

@available(macOS 13.0, *)
extension LabeledContent where Label == Text, Content: View {
    @_disfavoredOverload
    public init(_ titleResource: LocalizedStringResource, @ViewBuilder content: () -> Content) {
        self.init { content() } label: { Text(titleResource) }
    }
}

@available(macOS 13.0, *)
extension LabeledContent where Label == Text, Content == Text {
    @_disfavoredOverload
    public init<S>(_ titleResource: LocalizedStringResource, value: S) where S: StringProtocol {
        self.init { Text(value) } label: { Text(titleResource) }
    }

    @_disfavoredOverload
    public init<F>(_ titleResource: LocalizedStringResource, value: F.FormatInput, format: F)
        where F: FormatStyle, F.FormatInput: Equatable, F.FormatOutput == String {
        self.init { Text(value, format: format) } label: { Text(titleResource) }
    }
}

@available(OpenSwiftUI_v2_0, *)
extension Link where Label == Text {
    nonisolated public init(_ titleKey: LocalizedStringKey, destination: URL) {
        self = MainActor.assumeIsolated { Link(destination: destination) { Text(titleKey) } }
    }
}

// MARK: - Text fields with a selection

@available(macOS 15.0, *)
extension TextField where Label == Text {
    nonisolated public init(_ titleKey: LocalizedStringKey, text: Binding<String>, selection: Binding<TextSelection?>,
                            prompt: Text? = nil, axis: Axis? = nil) {
        self.init(text: text, selection: selection, prompt: prompt ?? Text(titleKey), axis: axis) { Text(titleKey) }
    }

    @_disfavoredOverload
    nonisolated public init<S>(_ title: S, text: Binding<String>, selection: Binding<TextSelection?>,
                               prompt: Text? = nil, axis: Axis? = nil) where S: StringProtocol {
        self.init(text: text, selection: selection, prompt: prompt ?? Text(title), axis: axis) { Text(title) }
    }
}

@available(macOS 15.0, *)
extension TextField {
    nonisolated public init(text: Binding<String>, selection: Binding<TextSelection?>, prompt: Text? = nil, axis: Axis? = nil,
                            @ViewBuilder label: () -> Label) {
        var model = textModel(text, placeholder: prompt, multiline: axis == .vertical)
        model.selection = selection
        self.init(model: model, label: label())
    }
}

// MARK: - Steppers

@available(OpenSwiftUI_v1_0, *)
extension Stepper where Label == Text {
    nonisolated public init(_ titleKey: LocalizedStringKey, onIncrement: (() -> Void)?, onDecrement: (() -> Void)?,
                            onEditingChanged: @escaping (Bool) -> Void = { _ in }) {
        self.init(onIncrement: onIncrement, onDecrement: onDecrement, onEditingChanged: onEditingChanged) { Text(titleKey) }
    }

    @_disfavoredOverload
    nonisolated public init<S>(_ title: S, onIncrement: (() -> Void)?, onDecrement: (() -> Void)?,
                            onEditingChanged: @escaping (Bool) -> Void = { _ in }) where S: StringProtocol {
        self.init(onIncrement: onIncrement, onDecrement: onDecrement, onEditingChanged: onEditingChanged) { Text(title) }
    }

    nonisolated public init<V>(_ titleKey: LocalizedStringKey, value: Binding<V>, step: V.Stride = 1,
                            onEditingChanged: @escaping (Bool) -> Void = { _ in }) where V: Strideable {
        self.init(value: value, step: step, onEditingChanged: onEditingChanged) { Text(titleKey) }
    }

    @_disfavoredOverload
    nonisolated public init<S, V>(_ title: S, value: Binding<V>, step: V.Stride = 1,
                            onEditingChanged: @escaping (Bool) -> Void = { _ in }) where S: StringProtocol, V: Strideable {
        self.init(value: value, step: step, onEditingChanged: onEditingChanged) { Text(title) }
    }
}

@available(macOS 13.0, *)
extension Stepper {
    nonisolated public init<F>(value: Binding<F.FormatInput>, step: F.FormatInput.Stride = 1, format: F,
                               @ViewBuilder label: () -> Label, onEditingChanged: @escaping (Bool) -> Void = { _ in })
        where F: ParseableFormatStyle, F.FormatInput: BinaryFloatingPoint, F.FormatOutput == String {
        self.init(value: value, step: step, bounds: nil, onEditingChanged: onEditingChanged, label: label)
        field = formatModel(value, format: format, placeholder: nil)
    }

    nonisolated public init<F>(value: Binding<F.FormatInput>, in bounds: ClosedRange<F.FormatInput>, step: F.FormatInput.Stride = 1, format: F,
                               @ViewBuilder label: () -> Label, onEditingChanged: @escaping (Bool) -> Void = { _ in })
        where F: ParseableFormatStyle, F.FormatInput: BinaryFloatingPoint, F.FormatOutput == String {
        self.init(value: value, step: step, bounds: bounds, onEditingChanged: onEditingChanged, label: label)
        field = formatModel(value, format: format, placeholder: nil)
    }
}

@available(macOS 13.0, *)
extension Stepper where Label == Text {
    nonisolated public init<F>(_ titleKey: LocalizedStringKey, value: Binding<F.FormatInput>, step: F.FormatInput.Stride = 1,
                               format: F, onEditingChanged: @escaping (Bool) -> Void = { _ in })
        where F: ParseableFormatStyle, F.FormatInput: BinaryFloatingPoint, F.FormatOutput == String {
        self.init(value: value, step: step, format: format, label: { Text(titleKey) }, onEditingChanged: onEditingChanged)
    }

    @_disfavoredOverload
    nonisolated public init<S, F>(_ title: S, value: Binding<F.FormatInput>, step: F.FormatInput.Stride = 1,
                               format: F, onEditingChanged: @escaping (Bool) -> Void = { _ in })
        where S: StringProtocol, F: ParseableFormatStyle, F.FormatInput: BinaryFloatingPoint, F.FormatOutput == String {
        self.init(value: value, step: step, format: format, label: { Text(title) }, onEditingChanged: onEditingChanged)
    }

    nonisolated public init<F>(_ titleKey: LocalizedStringKey, value: Binding<F.FormatInput>, in bounds: ClosedRange<F.FormatInput>, step: F.FormatInput.Stride = 1,
                               format: F, onEditingChanged: @escaping (Bool) -> Void = { _ in })
        where F: ParseableFormatStyle, F.FormatInput: BinaryFloatingPoint, F.FormatOutput == String {
        self.init(value: value, in: bounds, step: step, format: format, label: { Text(titleKey) }, onEditingChanged: onEditingChanged)
    }

    @_disfavoredOverload
    nonisolated public init<S, F>(_ title: S, value: Binding<F.FormatInput>, in bounds: ClosedRange<F.FormatInput>, step: F.FormatInput.Stride = 1,
                               format: F, onEditingChanged: @escaping (Bool) -> Void = { _ in })
        where S: StringProtocol, F: ParseableFormatStyle, F.FormatInput: BinaryFloatingPoint, F.FormatOutput == String {
        self.init(value: value, in: bounds, step: step, format: format, label: { Text(title) }, onEditingChanged: onEditingChanged)
    }
}

// MARK: - Sensory feedback

/// Feedback for parts of a control; a Mac's trackpad has none for them, as with Apple's.
@available(macOS 26.0, *)
extension SensoryFeedback {
    public static func selection(_ feedback: SensoryFeedback.SelectionFeedback) -> SensoryFeedback { .init(type: .control("selection.\(feedback.kind)")) }
    public static func press(_ feedback: SensoryFeedback.PressFeedback) -> SensoryFeedback { .init(type: .control("press.\(feedback.kind)")) }
    public static func release(_ feedback: SensoryFeedback.ReleaseFeedback) -> SensoryFeedback { .init(type: .control("release.\(feedback.kind)")) }

    public struct SelectionFeedback: Sendable, Equatable, Hashable {
        enum Kind { case maximum, minimum, on, off }
        var kind: Kind
        public static let maximum = SelectionFeedback(kind: .maximum)
        public static let minimum = SelectionFeedback(kind: .minimum)
        public static let on = SelectionFeedback(kind: .on)
        public static let off = SelectionFeedback(kind: .off)
    }

    public struct PressFeedback: Sendable, Equatable, Hashable {
        enum Kind { case button, buttonIconOnly, slider, toggle, tab }
        var kind: Kind
        public static let button = PressFeedback(kind: .button)
        public static let buttonIconOnly = PressFeedback(kind: .buttonIconOnly)
        public static let slider = PressFeedback(kind: .slider)
        public static let toggle = PressFeedback(kind: .toggle)
        public static let tab = PressFeedback(kind: .tab)
    }

    public struct ReleaseFeedback: Sendable, Equatable, Hashable {
        enum Kind { case slider }
        var kind: Kind
        public static let slider = ReleaseFeedback(kind: .slider)
    }
}
