// SPDX-License-Identifier: MIT OR Apache-2.0
// The result builders. What programs inline (the small structs and the builders' functions) has
// the layout that the framework's interface gives it.
import SwiftUI

@usableFromInline
@frozen @MainActor @preconcurrency internal struct BuilderEmpty {
    @inlinable internal init() {}
}

extension BuilderEmpty: ChartContent {
    @usableFromInline internal var body: Never { fatalError() }
    @usableFromInline internal static func _layoutChartContent(_: BuilderEmpty, _: _ChartContentLayoutInputs) {}
    @usableFromInline internal static func _renderChartContent(_: BuilderEmpty, _: _ChartContentRenderInputs) -> _ChartContentRenderOutputs { .init() }
}

extension BuilderEmpty: AxisContent {
    @usableFromInline nonisolated internal static func _makeAxisContent(_: BuilderEmpty, _: _AxisContentInputs) -> _AxisContentOutputs { .init() }
}

extension BuilderEmpty: AxisMark {
    @usableFromInline nonisolated internal static func _layoutAxisMark(_: BuilderEmpty, _: _AxisMarkLayoutInputs) {}
    @usableFromInline nonisolated internal static func _renderAxisMark(_: BuilderEmpty, _: _AxisMarkRenderInputs) -> _AxisMarkRenderOutputs { .init() }
    @usableFromInline nonisolated internal static func _collectAxisMark(_: BuilderEmpty, _ inputs: _AxisMarkCollectInputs) -> _AxisMarkCollectOutputs { .init() }
}

extension BuilderEmpty: Sendable {}
extension BuilderEmpty: BitwiseCopyable {}

@frozen public struct BuilderConditional<TrueContent, FalseContent> {
    @usableFromInline
    @frozen internal enum Storage {
        case trueContent(TrueContent)
        case falseContent(FalseContent)
    }

    @usableFromInline internal let storage: BuilderConditional<TrueContent, FalseContent>.Storage
    @inlinable internal init(storage: BuilderConditional<TrueContent, FalseContent>.Storage) { self.storage = storage }
}

extension BuilderConditional: ChartContent where TrueContent: ChartContent, FalseContent: ChartContent {
    public typealias Body = Never
    public var body: Never { fatalError() }

    public static func _layoutChartContent(_ content: BuilderConditional<TrueContent, FalseContent>, _ inputs: _ChartContentLayoutInputs) {
        switch content.storage {
        case .trueContent(let content): TrueContent._layoutChartContent(content, inputs)
        case .falseContent(let content): FalseContent._layoutChartContent(content, inputs)
        }
    }

    public static func _renderChartContent(_ content: BuilderConditional<TrueContent, FalseContent>, _ inputs: _ChartContentRenderInputs) -> _ChartContentRenderOutputs {
        switch content.storage {
        case .trueContent(let content): TrueContent._renderChartContent(content, inputs.part(true))
        case .falseContent(let content): FalseContent._renderChartContent(content, inputs.part(false))
        }
    }
}

extension BuilderConditional: AxisContent where TrueContent: AxisContent, FalseContent: AxisContent {
    public static func _makeAxisContent(_ content: BuilderConditional<TrueContent, FalseContent>, _ inputs: _AxisContentInputs) -> _AxisContentOutputs {
        switch content.storage {
        case .trueContent(let content): TrueContent._makeAxisContent(content, inputs)
        case .falseContent(let content): FalseContent._makeAxisContent(content, inputs)
        }
    }
}

extension BuilderConditional: AxisMark where TrueContent: AxisMark, FalseContent: AxisMark {
    public static func _layoutAxisMark(_ content: BuilderConditional<TrueContent, FalseContent>, _ inputs: _AxisMarkLayoutInputs) {
        switch content.storage {
        case .trueContent(let content): TrueContent._layoutAxisMark(content, inputs)
        case .falseContent(let content): FalseContent._layoutAxisMark(content, inputs)
        }
    }

    public static func _renderAxisMark(_ content: BuilderConditional<TrueContent, FalseContent>, _ inputs: _AxisMarkRenderInputs) -> _AxisMarkRenderOutputs {
        switch content.storage {
        case .trueContent(let content): TrueContent._renderAxisMark(content, inputs)
        case .falseContent(let content): FalseContent._renderAxisMark(content, inputs)
        }
    }

    public static func _collectAxisMark(_ content: BuilderConditional<TrueContent, FalseContent>, _ inputs: _AxisMarkCollectInputs) -> _AxisMarkCollectOutputs {
        switch content.storage {
        case .trueContent(let content): TrueContent._collectAxisMark(content, inputs)
        case .falseContent(let content): FalseContent._collectAxisMark(content, inputs)
        }
    }
}

extension ChartContent {
    /// The witness table of a type's conformance, which a pair keeps beside each of its parts.
    @usableFromInline nonisolated internal static var conformanceToChartContent: UnsafeRawPointer { witnessTable(Self.self as any ChartContent.Type) }
}

extension AxisContent {
    @usableFromInline internal static var conformanceToAxisContent: UnsafeRawPointer { witnessTable(Self.self as any AxisContent.Type) }
}

extension AxisMark {
    @usableFromInline internal static var conformanceToAxisMark: UnsafeRawPointer { witnessTable(Self.self as any AxisMark.Type) }
}

private func witnessTable<T>(_ type: T) -> UnsafeRawPointer {
    withUnsafeBytes(of: type) { $0.load(fromByteOffset: 8, as: UnsafeRawPointer.self) }
}

@usableFromInline
@frozen internal struct BuilderPair<T0, T1> {
    @usableFromInline internal let first: T0
    @usableFromInline internal let firstConformance: UnsafeRawPointer
    @usableFromInline internal let second: T1
    @usableFromInline internal let secondConformance: UnsafeRawPointer
}

extension BuilderPair: ChartContent where T0: ChartContent, T1: ChartContent {
    @inlinable internal init(_ first: T0, _ second: T1) {
        self.first = first
        self.firstConformance = T0.conformanceToChartContent
        self.second = second
        self.secondConformance = T1.conformanceToChartContent
    }

    @usableFromInline internal typealias Body = Never
    @usableFromInline @MainActor internal var body: Never { fatalError() }

    @usableFromInline @MainActor internal static func _layoutChartContent(_ content: BuilderPair<T0, T1>, _ inputs: _ChartContentLayoutInputs) {
        T0._layoutChartContent(content.first, inputs)
        T1._layoutChartContent(content.second, inputs)
    }

    @usableFromInline @MainActor internal static func _renderChartContent(_ content: BuilderPair<T0, T1>, _ inputs: _ChartContentRenderInputs) -> _ChartContentRenderOutputs {
        _ = T0._renderChartContent(content.first, inputs.part(0))
        return T1._renderChartContent(content.second, inputs.part(1))
    }
}

extension BuilderPair: AxisContent where T0: AxisContent, T1: AxisContent {
    @inlinable internal init(_ first: T0, _ second: T1) {
        self.first = first
        self.firstConformance = T0.conformanceToAxisContent
        self.second = second
        self.secondConformance = T1.conformanceToAxisContent
    }

    @usableFromInline internal static func _makeAxisContent(_ content: BuilderPair<T0, T1>, _ inputs: _AxisContentInputs) -> _AxisContentOutputs {
        _ = T0._makeAxisContent(content.first, inputs)
        return T1._makeAxisContent(content.second, inputs)
    }
}

extension BuilderPair: AxisMark where T0: AxisMark, T1: AxisMark {
    @inlinable internal init(_ first: T0, _ second: T1) {
        self.first = first
        self.firstConformance = T0.conformanceToAxisMark
        self.second = second
        self.secondConformance = T1.conformanceToAxisMark
    }

    @usableFromInline internal static func _layoutAxisMark(_ content: BuilderPair<T0, T1>, _ inputs: _AxisMarkLayoutInputs) {
        T0._layoutAxisMark(content.first, inputs)
        T1._layoutAxisMark(content.second, inputs)
    }

    @usableFromInline internal static func _renderAxisMark(_ content: BuilderPair<T0, T1>, _ inputs: _AxisMarkRenderInputs) -> _AxisMarkRenderOutputs {
        _ = T0._renderAxisMark(content.first, inputs)
        return T1._renderAxisMark(content.second, inputs)
    }

    @usableFromInline internal static func _collectAxisMark(_ content: BuilderPair<T0, T1>, _ inputs: _AxisMarkCollectInputs) -> _AxisMarkCollectOutputs {
        _ = T0._collectAxisMark(content.first, inputs)
        return T1._collectAxisMark(content.second, inputs)
    }
}

@usableFromInline
@frozen internal struct BuilderTuple<each T> {
    @usableFromInline internal var elements: (repeat each T)
    @inlinable internal init(elements: (repeat each T)) { self.elements = elements }
}

extension BuilderTuple: ChartContent where repeat each T: ChartContent {
    @usableFromInline internal typealias Body = Never
    @inlinable @MainActor internal var body: Never { get { fatalError() } }

    @usableFromInline @MainActor internal static func _layoutChartContent(_ content: BuilderTuple<repeat each T>, _ inputs: _ChartContentLayoutInputs) {
        repeat (each T)._layoutChartContent(each content.elements, inputs)
    }

    @usableFromInline @MainActor internal static func _renderChartContent(_ content: BuilderTuple<repeat each T>, _ inputs: _ChartContentRenderInputs) -> _ChartContentRenderOutputs {
        var place = 0
        func render<C: ChartContent>(_ content: C) {
            _ = C._renderChartContent(content, inputs.part(place))
            place += 1
        }
        repeat render(each content.elements)
        return .init()
    }
}

extension BuilderTuple: AxisContent where repeat each T: AxisContent {
    @usableFromInline internal static func _makeAxisContent(_ content: BuilderTuple<repeat each T>, _ inputs: _AxisContentInputs) -> _AxisContentOutputs {
        repeat _ = (each T)._makeAxisContent(each content.elements, inputs)
        return .init()
    }
}

extension BuilderTuple: AxisMark where repeat each T: AxisMark {
    @usableFromInline internal static func _layoutAxisMark(_ content: BuilderTuple<repeat each T>, _ inputs: _AxisMarkLayoutInputs) {
        repeat (each T)._layoutAxisMark(each content.elements, inputs)
    }

    @usableFromInline internal static func _renderAxisMark(_ content: BuilderTuple<repeat each T>, _ inputs: _AxisMarkRenderInputs) -> _AxisMarkRenderOutputs {
        repeat _ = (each T)._renderAxisMark(each content.elements, inputs)
        return .init()
    }

    @usableFromInline internal static func _collectAxisMark(_ content: BuilderTuple<repeat each T>, _ inputs: _AxisMarkCollectInputs) -> _AxisMarkCollectOutputs {
        repeat _ = (each T)._collectAxisMark(each content.elements, inputs)
        return .init()
    }
}

@resultBuilder public struct ChartContentBuilder {
    @_alwaysEmitIntoClient public static func buildBlock() -> some ChartContent { BuilderEmpty() }

    @available(iOS, introduced: 16.0, obsoleted: 18.0) @available(macOS, introduced: 13.0, obsoleted: 15.0)
    @available(tvOS, introduced: 16.0, obsoleted: 18.0) @available(watchOS, introduced: 9.0, obsoleted: 11.0)
    @_alwaysEmitIntoClient public static func buildPartialBlock<T>(first content: T) -> T where T: ChartContent { content }

    @available(iOS, introduced: 16.0, obsoleted: 18.0) @available(macOS, introduced: 13.0, obsoleted: 15.0)
    @available(tvOS, introduced: 16.0, obsoleted: 18.0) @available(watchOS, introduced: 9.0, obsoleted: 11.0)
    @_alwaysEmitIntoClient public static func buildPartialBlock(accumulated: some ChartContent, next: some ChartContent) -> some ChartContent { BuilderPair(accumulated, next) }

    @available(iOS 18.0, macOS 15.0, tvOS 18.0, watchOS 11.0, *)
    @_alwaysEmitIntoClient public static func buildBlock<C>(_ content: C) -> C where C: ChartContent { content }

    @available(iOS 18.0, macOS 15.0, tvOS 18.0, watchOS 11.0, *)
    @_alwaysEmitIntoClient @_disfavoredOverload public static func buildBlock<each C>(_ content: repeat each C) -> some ChartContent where repeat each C: ChartContent { BuilderTuple(elements: (repeat each content)) }

    @_alwaysEmitIntoClient public static func buildIf<T>(_ content: T?) -> T? where T: ChartContent { content }
    @_alwaysEmitIntoClient public static func buildEither<T1, T2>(first: T1) -> BuilderConditional<T1, T2> where T1: ChartContent, T2: ChartContent { .init(storage: .trueContent(first)) }
    @_alwaysEmitIntoClient public static func buildEither<T1, T2>(second: T2) -> BuilderConditional<T1, T2> where T1: ChartContent, T2: ChartContent { .init(storage: .falseContent(second)) }
    @_alwaysEmitIntoClient public static func buildLimitedAvailability(_ content: some ChartContent) -> AnyChartContent { AnyChartContent(content) }
    @_alwaysEmitIntoClient public static func buildExpression<Content>(_ content: Content) -> Content where Content: ChartContent { content }
}

@resultBuilder public struct AxisContentBuilder {
    @_alwaysEmitIntoClient public static func buildBlock() -> some AxisContent { BuilderEmpty() }

    @available(iOS, introduced: 16.0, obsoleted: 18.0) @available(macOS, introduced: 13.0, obsoleted: 15.0)
    @available(tvOS, introduced: 16.0, obsoleted: 18.0) @available(watchOS, introduced: 9.0, obsoleted: 11.0)
    @_alwaysEmitIntoClient public static func buildPartialBlock<T>(first content: T) -> T where T: AxisContent { content }

    @available(iOS, introduced: 16.0, obsoleted: 18.0) @available(macOS, introduced: 13.0, obsoleted: 15.0)
    @available(tvOS, introduced: 16.0, obsoleted: 18.0) @available(watchOS, introduced: 9.0, obsoleted: 11.0)
    @_alwaysEmitIntoClient public static func buildPartialBlock(accumulated: some AxisContent, next: some AxisContent) -> some AxisContent { BuilderPair(accumulated, next) }

    @available(iOS 18.0, macOS 15.0, tvOS 18.0, watchOS 11.0, *)
    @_alwaysEmitIntoClient public static func buildBlock<T>(_ content: T) -> T where T: AxisContent { content }

    @available(iOS 18.0, macOS 15.0, tvOS 18.0, watchOS 11.0, *)
    @_alwaysEmitIntoClient @_disfavoredOverload public static func buildBlock<each T>(_ content: repeat each T) -> some AxisContent where repeat each T: AxisContent { BuilderTuple(elements: (repeat each content)) }

    @_alwaysEmitIntoClient public static func buildIf<T>(_ content: T?) -> T? where T: AxisContent { content }
    @_alwaysEmitIntoClient public static func buildEither<T1, T2>(first: T1) -> BuilderConditional<T1, T2> where T1: AxisContent, T2: AxisContent { .init(storage: .trueContent(first)) }
    @_alwaysEmitIntoClient public static func buildEither<T1, T2>(second: T2) -> BuilderConditional<T1, T2> where T1: AxisContent, T2: AxisContent { .init(storage: .falseContent(second)) }
    @_alwaysEmitIntoClient public static func buildLimitedAvailability<Content>(_ content: Content) -> AnyAxisContent where Content: AxisContent { AnyAxisContent(content) }
    @_alwaysEmitIntoClient public static func buildExpression<Content>(_ content: Content) -> Content where Content: AxisContent { content }
}

@resultBuilder public struct AxisMarkBuilder {
    @_alwaysEmitIntoClient public static func buildBlock() -> some AxisMark { BuilderEmpty() }

    @available(iOS, introduced: 16.0, obsoleted: 18.0) @available(macOS, introduced: 13.0, obsoleted: 15.0)
    @available(tvOS, introduced: 16.0, obsoleted: 18.0) @available(watchOS, introduced: 9.0, obsoleted: 11.0)
    @_alwaysEmitIntoClient public static func buildPartialBlock<T>(first content: T) -> T where T: AxisMark { content }

    @available(iOS, introduced: 16.0, obsoleted: 18.0) @available(macOS, introduced: 13.0, obsoleted: 15.0)
    @available(tvOS, introduced: 16.0, obsoleted: 18.0) @available(watchOS, introduced: 9.0, obsoleted: 11.0)
    @_alwaysEmitIntoClient public static func buildPartialBlock(accumulated: some AxisMark, next: some AxisMark) -> some AxisMark { BuilderPair(accumulated, next) }

    @available(iOS 18.0, macOS 15.0, tvOS 18.0, watchOS 11.0, *)
    @_alwaysEmitIntoClient public static func buildBlock<T>(_ content: T) -> T where T: AxisMark { content }

    @available(iOS 18.0, macOS 15.0, tvOS 18.0, watchOS 11.0, *)
    @_alwaysEmitIntoClient @_disfavoredOverload public static func buildBlock<each T>(_ content: repeat each T) -> some AxisMark where repeat each T: AxisMark { BuilderTuple(elements: (repeat each content)) }

    @_alwaysEmitIntoClient public static func buildIf<T>(_ content: T?) -> T? where T: AxisMark { content }
    @_alwaysEmitIntoClient public static func buildEither<T1, T2>(first: T1) -> BuilderConditional<T1, T2> where T1: AxisMark, T2: AxisMark { .init(storage: .trueContent(first)) }
    @_alwaysEmitIntoClient public static func buildEither<T1, T2>(second: T2) -> BuilderConditional<T1, T2> where T1: AxisMark, T2: AxisMark { .init(storage: .falseContent(second)) }
    @_alwaysEmitIntoClient public static func buildLimitedAvailability<Content>(_ content: Content) -> AnyAxisMark where Content: AxisMark { AnyAxisMark(content) }
    @_alwaysEmitIntoClient public static func buildExpression<Content>(_ content: Content) -> Content where Content: AxisMark { content }
}
