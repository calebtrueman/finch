// SPDX-License-Identifier: MIT OR Apache-2.0
//
// FocusedObject, to Apple's interface: the observable object the focused view (or its scene)
// gives with focusedObject(_:), whose changes update the views that read it.

public import Combine
import OpenAttributeGraphShims
@_spi(ForOpenSwiftUIOnly)
public import SwiftUICore

@available(macOS 13.0, *)
@frozen
@propertyWrapper
@preconcurrency
@MainActor
public struct FocusedObject<ObjectType>: DynamicProperty where ObjectType: ObservableObject {
    @preconcurrency
    @MainActor
    @dynamicMemberLookup
    @frozen
    public struct Wrapper {
        @MainActor @preconcurrency internal let root: ObjectType

        @MainActor
        @preconcurrency
        public subscript<T>(dynamicMember keyPath: ReferenceWritableKeyPath<ObjectType, T>) -> Binding<T> {
            let root = root
            return Binding(get: { root[keyPath: keyPath] }, set: { root[keyPath: keyPath] = $0 })
        }
    }

    @usableFromInline
    @MainActor @preconcurrency internal var _store: ObjectType?
    @usableFromInline
    @MainActor @preconcurrency internal var _seed: Int = 0

    @inlinable
    @MainActor
    @preconcurrency
    public var wrappedValue: ObjectType? { _store }

    @MainActor
    @preconcurrency
    public var projectedValue: FocusedObject<ObjectType>.Wrapper? { _store.map { Wrapper(root: $0) } }

    nonisolated public static var _propertyBehaviors: UInt32 { DynamicPropertyBehaviors.requiresMainThread.rawValue }

    @MainActor @preconcurrency public init() {}

    nonisolated public static func _makeProperty<V>(in buffer: inout _DynamicPropertyBuffer, container: _GraphValue<V>,
                                                    fieldOffset: Int, inputs: inout _GraphInputs) {
        let signal = Attribute(value: ())
        buffer.append(Box(host: .currentHost, signal: signal, focusedValues: inputs[FocusedValuesInputKey.self]), fieldOffset: fieldOffset)
    }

    private struct Box: DynamicPropertyBox {
        weak var host: GraphHost?
        var signal: Attribute<()>
        @OptionalAttribute var focusedValues: FocusedValues?
        var object: ObjectType?
        var subscription: AnyCancellable?
        var seed = 0

        init(host: GraphHost, signal: Attribute<()>, focusedValues: OptionalAttribute<FocusedValues>) {
            self.host = host
            self.signal = signal
            _focusedValues = focusedValues
        }

        typealias Property = FocusedObject<ObjectType>

        mutating func update(property: inout Property, phase _: ViewPhase) -> Bool {
            let new = focusedValues?[keyPath: ObjectType.focusedValueKey]
            var isChanged = signal.changedValue().changed
            if new !== object {
                object = new
                isChanged = true
                let weakSignal = WeakAttribute(signal), weakHost = host.map { FinchWeakHost(host: $0) }
                subscription = new?.objectWillChange.sink { _ in
                    Update.perform {
                        _ = weakHost?.host?.asyncTransaction(.current, invalidating: weakSignal,
                                                         style: Update.threadIsUpdating ? .deferred : .immediate)
                    }
                }
            }
            if isChanged { seed &+= 1 }
            MainActor.assumeIsolated {
                property._store = object
                property._seed = seed
            }
            return isChanged
        }
    }
}

private struct FinchWeakHost {
    weak var host: GraphHost?
}

@available(*, unavailable) extension FocusedObject.Wrapper: Sendable {}
@available(*, unavailable) extension FocusedObject: Sendable {}
