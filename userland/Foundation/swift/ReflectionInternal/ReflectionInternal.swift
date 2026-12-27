// SPDX-License-Identifier: MIT OR Apache-2.0
// ReflectionInternal: the part of Apple's private module of that name that
// swift-foundation's predicate archiving uses, written from its uses there and from
// Swift's public metadata ABI. A type, the generic type it is an instance of (its
// "partial" type) and its arguments, and a generic type given other arguments. Linked
// into Foundation with its symbols hidden (userland/Foundation/swift/overlay.sh).
internal import _FinchReflectionShims

// (the runtime's own)
@_silgen_name("swift_getTypeContextDescriptor")
private func _typeContextDescriptor(_ metadata: UnsafeRawPointer) -> UnsafeRawPointer?
@_silgen_name("swift_allocateMetadataPack")
private func _allocateMetadataPack(_ types: UnsafePointer<UnsafeRawPointer>, _ count: Int) -> UnsafeRawPointer
@_silgen_name("_swift_instantiateCheckedGenericMetadata")
private func _instantiateCheckedGenericMetadata(_ context: UnsafeRawPointer, _ arguments: UnsafePointer<UnsafeRawPointer>,
                                                _ count: Int) -> UnsafeRawPointer?

public typealias GenericArguments = [Type]

/// An argument of a generic type: a type, or the types of a parameter pack.
public enum GenericArgument: Hashable, Sendable {
    case type(Type)
    case pack([Type])
}

public struct Type: Hashable, Sendable {
    public let swiftType: Any.Type

    public init(_ type: Any.Type) { swiftType = type }
    /// The type of a value.
    public init(_ value: Any) { swiftType = Swift.type(of: value) }

    public static func == (a: Type, b: Type) -> Bool { a.swiftType == b.swiftType }
    public func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(swiftType)) }

    private var metadata: UnsafeRawPointer { unsafeBitCast(swiftType, to: UnsafeRawPointer.self) }

    /// The struct, enum or class this is an instance of, without its arguments;
    /// nil for tuples, functions, metatypes, existentials and Objective-C's classes.
    public var partial: PartialType? {
        guard let context = finch_strip_data(_typeContextDescriptor(metadata)), finch_context_is_nominal(context) else { return nil }
        return PartialType(context: context)
    }

    /// The arguments, a pack's types in its place.
    public var genericArguments: GenericArguments {
        genericArguments2.flatMap { argument -> [Type] in
            switch argument {
            case .type(let type): [type]
            case .pack(let types): types
            }
        }
    }

    public var genericArguments2: [GenericArgument] {
        guard let context = partial?.context, finch_context_is_generic(context) else { return [] }
        let header = finch_generic_header(context), params = finch_generic_params(context)
        let shapes = finch_pack_shapes(context), words = finch_generic_arguments(metadata, context)
        func type(_ word: UInt) -> Type { Type(unsafeBitCast(UnsafeRawPointer(bitPattern: word)!, to: Any.Type.self)) }

        var result: [GenericArgument] = []
        // The lengths of the packs come before the arguments.
        var index = shapes.map { Int($0[1]) } ?? 0
        for i in 0 ..< Int(header.pointee.params) where params[i] & 0x80 != 0 {
            defer { index += 1 }
            switch params[i] & 0x3f {
            case 0:
                result.append(.type(type(words[index])))
            case 1:
                guard let shapes, let pack = (0 ..< Int(shapes[0])).first(where: { Int(shapes[2 + 4 * $0 + 1]) == index }) else { continue }
                let count = Int(words[Int(shapes[2 + 4 * pack + 2])])
                // (the low bit says the pack lives on the heap)
                let types = UnsafePointer<UInt>(bitPattern: words[index] & ~1)
                result.append(.pack((0 ..< count).map { type(types![$0]) }))
            default:
                continue   // an integer isn't a type
            }
        }
        return result
    }
}

/// A struct, enum or class without its generic arguments.
public struct PartialType: Hashable, @unchecked Sendable {
    fileprivate let context: UnsafeRawPointer

    public var name: String { String(cString: finch_context_name(context)) }

    /// The type with these arguments; nil when they are too few or too many, or don't meet its requirements.
    public func create2(with arguments: [GenericArgument]) -> Type? {
        func pointer(_ type: Type) -> UnsafeRawPointer { unsafeBitCast(type.swiftType, to: UnsafeRawPointer.self) }
        guard finch_context_is_generic(context) else {
            guard arguments.isEmpty, let metadata = finch_plain_metadata(context) else { return nil }
            return Type(unsafeBitCast(metadata, to: Any.Type.self))
        }
        // The runtime takes the arguments' kinds and number on trust.
        let header = finch_generic_header(context), params = finch_generic_params(context)
        let kinds = (0 ..< Int(header.pointee.params)).filter { params[$0] & 0x80 != 0 }.map { params[$0] & 0x3f }
        guard kinds.count == arguments.count else { return nil }
        var words: [UnsafeRawPointer] = []
        for (kind, argument) in zip(kinds, arguments) {
            switch (kind, argument) {
            case (0, .type(let type)): words.append(pointer(type))
            case (1, .pack(let types)): words.append(_allocateMetadataPack(types.map(pointer), types.count))
            default: return nil
            }
        }
        return _instantiateCheckedGenericMetadata(finch_sign_context(context), words, words.count)
            .map { Type(unsafeBitCast($0, to: Any.Type.self)) }
    }
}
