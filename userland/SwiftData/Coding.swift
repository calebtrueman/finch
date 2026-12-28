// SPDX-License-Identifier: MIT OR Apache-2.0
//
// Values as a composite attribute has them: a structure or enum as a dictionary by the names of its
// parts, with dates, URLs and such as they are; written and read through the type's own coding.

import Foundation

private let leaves: [any Any.Type] = [Date.self, Data.self, URL.self, UUID.self, Decimal.self]

private func isLeaf(_ type: any Any.Type) -> Bool { leaves.contains { $0 == type } }

private struct Key: CodingKey {
    var stringValue: String, intValue: Int?
    init(stringValue: String) { self.stringValue = stringValue }
    init(intValue: Int) { (self.intValue, stringValue) = (intValue, "\(intValue)") }
}

enum _ValueCoder {
    /// A value as dictionaries, arrays, strings, numbers and such.
    static func encode(_ value: any Encodable) throws -> Any? {
        let slot = Slot()
        try slot.write(value, path: [])
        return slot.value
    }

    static func decode<T: Decodable>(_ type: T.Type, from value: Any?) throws -> T { try Reader(value: value, codingPath: []).read(type) }

    fileprivate final class Slot {
        var plain: Any?
        var keyed: [String: Slot]?
        var list: [Slot]?

        var value: Any? {
            if let keyed { return keyed.compactMapValues(\.value) }
            if let list { return list.map { $0.value ?? NSNull() } }
            return plain
        }

        func write(_ value: any Encodable, path: [any CodingKey]) throws {
            if isLeaf(type(of: value)) { plain = value } else { try value.encode(to: Writer(slot: self, codingPath: path)) }
        }
    }

    fileprivate struct Writer: Encoder {
        var slot: Slot
        var codingPath: [any CodingKey]
        var userInfo: [CodingUserInfoKey: Any] { [:] }
        func container<K: CodingKey>(keyedBy type: K.Type) -> KeyedEncodingContainer<K> {
            slot.keyed = slot.keyed ?? [:]
            return KeyedEncodingContainer(Keyed<K>(slot: slot, codingPath: codingPath))
        }
        func unkeyedContainer() -> any UnkeyedEncodingContainer {
            slot.list = slot.list ?? []
            return List(slot: slot, codingPath: codingPath)
        }
        func singleValueContainer() -> any SingleValueEncodingContainer { Single(slot: slot, codingPath: codingPath) }
    }

    fileprivate struct Keyed<Key: CodingKey>: KeyedEncodingContainerProtocol {
        var slot: Slot
        var codingPath: [any CodingKey]
        private func new(_ key: some CodingKey) -> Slot {
            let new = Slot()
            slot.keyed![key.stringValue] = new
            return new
        }
        mutating func encodeNil(forKey key: Key) throws {}
        mutating func encode<T: Encodable>(_ value: T, forKey key: Key) throws { try new(key).write(value, path: codingPath + [key]) }
        mutating func nestedContainer<N: CodingKey>(keyedBy keyType: N.Type, forKey key: Key) -> KeyedEncodingContainer<N> {
            Writer(slot: new(key), codingPath: codingPath + [key]).container(keyedBy: keyType)
        }
        mutating func nestedUnkeyedContainer(forKey key: Key) -> any UnkeyedEncodingContainer { Writer(slot: new(key), codingPath: codingPath + [key]).unkeyedContainer() }
        mutating func superEncoder() -> any Encoder { Writer(slot: new(SwiftData.Key(stringValue: "super")), codingPath: codingPath) }
        mutating func superEncoder(forKey key: Key) -> any Encoder { Writer(slot: new(key), codingPath: codingPath + [key]) }
    }

    fileprivate struct List: UnkeyedEncodingContainer {
        var slot: Slot
        var codingPath: [any CodingKey]
        var count: Int { slot.list!.count }
        private func new() -> Slot {
            let new = Slot()
            slot.list!.append(new)
            return new
        }
        mutating func encodeNil() throws { _ = new() }
        mutating func encode<T: Encodable>(_ value: T) throws { try new().write(value, path: codingPath) }
        mutating func nestedContainer<N: CodingKey>(keyedBy keyType: N.Type) -> KeyedEncodingContainer<N> { Writer(slot: new(), codingPath: codingPath).container(keyedBy: keyType) }
        mutating func nestedUnkeyedContainer() -> any UnkeyedEncodingContainer { Writer(slot: new(), codingPath: codingPath).unkeyedContainer() }
        mutating func superEncoder() -> any Encoder { Writer(slot: new(), codingPath: codingPath) }
    }

    fileprivate struct Single: SingleValueEncodingContainer {
        var slot: Slot
        var codingPath: [any CodingKey]
        mutating func encodeNil() throws { slot.plain = nil }
        mutating func encode(_ value: Bool) throws { slot.plain = value }
        mutating func encode(_ value: String) throws { slot.plain = value }
        mutating func encode(_ value: Double) throws { slot.plain = value }
        mutating func encode(_ value: Float) throws { slot.plain = value }
        mutating func encode(_ value: Int) throws { slot.plain = value }
        mutating func encode(_ value: Int8) throws { slot.plain = value }
        mutating func encode(_ value: Int16) throws { slot.plain = value }
        mutating func encode(_ value: Int32) throws { slot.plain = value }
        mutating func encode(_ value: Int64) throws { slot.plain = value }
        mutating func encode(_ value: UInt) throws { slot.plain = value }
        mutating func encode(_ value: UInt8) throws { slot.plain = value }
        mutating func encode(_ value: UInt16) throws { slot.plain = value }
        mutating func encode(_ value: UInt32) throws { slot.plain = value }
        mutating func encode(_ value: UInt64) throws { slot.plain = value }
        mutating func encode<T: Encodable>(_ value: T) throws { try slot.write(value, path: codingPath) }
    }

    fileprivate struct Reader: Decoder {
        var value: Any?
        var codingPath: [any CodingKey]
        var userInfo: [CodingUserInfoKey: Any] { [:] }

        var isNil: Bool { value == nil || value is NSNull }

        func read<T: Decodable>(_ type: T.Type) throws -> T {
            if isLeaf(type) || !(value is [String: Any] || value is [Any]), let value = _typed(value, type) { return value }
            return try T(from: self)
        }
        func wrong(_ type: any Any.Type) -> DecodingError {
            let context = DecodingError.Context(codingPath: codingPath, debugDescription: "Expected \(type)")
            return isNil ? .valueNotFound(type, context) : .typeMismatch(type, context)
        }
        func container<K: CodingKey>(keyedBy type: K.Type) throws -> KeyedDecodingContainer<K> {
            // (a composite without anything is a value without anything)
            guard let values = value as? [String: Any] else { throw wrong([String: Any].self) }
            return KeyedDecodingContainer(KeyedReader<K>(values: values, codingPath: codingPath))
        }
        func unkeyedContainer() throws -> any UnkeyedDecodingContainer {
            guard let values = value as? [Any] else { throw wrong([Any].self) }
            return ListReader(values: values, codingPath: codingPath)
        }
        func singleValueContainer() throws -> any SingleValueDecodingContainer { SingleReader(reader: self) }
    }

    fileprivate struct SingleReader: SingleValueDecodingContainer {
        var reader: Reader
        var codingPath: [any CodingKey] { reader.codingPath }
        func decodeNil() -> Bool { reader.isNil }
        private func plain<T>(_ type: T.Type) throws -> T {
            guard let value = _typed(reader.value, type) else { throw reader.wrong(type) }
            return value
        }
        func decode(_ type: Bool.Type) throws -> Bool { try plain(type) }
        func decode(_ type: String.Type) throws -> String { try plain(type) }
        func decode(_ type: Double.Type) throws -> Double { try plain(type) }
        func decode(_ type: Float.Type) throws -> Float { try plain(type) }
        func decode(_ type: Int.Type) throws -> Int { try plain(type) }
        func decode(_ type: Int8.Type) throws -> Int8 { try plain(type) }
        func decode(_ type: Int16.Type) throws -> Int16 { try plain(type) }
        func decode(_ type: Int32.Type) throws -> Int32 { try plain(type) }
        func decode(_ type: Int64.Type) throws -> Int64 { try plain(type) }
        func decode(_ type: UInt.Type) throws -> UInt { try plain(type) }
        func decode(_ type: UInt8.Type) throws -> UInt8 { try plain(type) }
        func decode(_ type: UInt16.Type) throws -> UInt16 { try plain(type) }
        func decode(_ type: UInt32.Type) throws -> UInt32 { try plain(type) }
        func decode(_ type: UInt64.Type) throws -> UInt64 { try plain(type) }
        func decode<T: Decodable>(_ type: T.Type) throws -> T { try reader.read(type) }
    }

    fileprivate struct KeyedReader<Key: CodingKey>: KeyedDecodingContainerProtocol {
        var values: [String: Any]
        var codingPath: [any CodingKey]
        var allKeys: [Key] { values.keys.compactMap(Key.init(stringValue:)) }
        private func reader(_ key: some CodingKey) -> Reader { Reader(value: values[key.stringValue], codingPath: codingPath + [key]) }
        func contains(_ key: Key) -> Bool { values[key.stringValue] != nil }
        func decodeNil(forKey key: Key) throws -> Bool { reader(key).isNil }
        func decode<T: Decodable>(_ type: T.Type, forKey key: Key) throws -> T { try reader(key).read(type) }
        func nestedContainer<N: CodingKey>(keyedBy type: N.Type, forKey key: Key) throws -> KeyedDecodingContainer<N> { try reader(key).container(keyedBy: type) }
        func nestedUnkeyedContainer(forKey key: Key) throws -> any UnkeyedDecodingContainer { try reader(key).unkeyedContainer() }
        func superDecoder() throws -> any Decoder { reader(SwiftData.Key(stringValue: "super")) }
        func superDecoder(forKey key: Key) throws -> any Decoder { reader(key) }
    }

    fileprivate struct ListReader: UnkeyedDecodingContainer {
        var values: [Any]
        var codingPath: [any CodingKey]
        var currentIndex = 0
        var count: Int? { values.count }
        var isAtEnd: Bool { currentIndex >= values.count }
        private mutating func next() throws -> Reader {
            guard !isAtEnd else { throw Reader(value: nil, codingPath: codingPath).wrong(Any.self) }
            defer { currentIndex += 1 }
            return Reader(value: values[currentIndex], codingPath: codingPath)
        }
        mutating func decodeNil() throws -> Bool {
            guard !isAtEnd, values[currentIndex] is NSNull else { return false }
            currentIndex += 1
            return true
        }
        mutating func decode<T: Decodable>(_ type: T.Type) throws -> T { try next().read(type) }
        mutating func nestedContainer<N: CodingKey>(keyedBy type: N.Type) throws -> KeyedDecodingContainer<N> { try next().container(keyedBy: type) }
        mutating func nestedUnkeyedContainer() throws -> any UnkeyedDecodingContainer { try next().unkeyedContainer() }
        mutating func superDecoder() throws -> any Decoder { try next() }
    }
}

// MARK: - Values and objects

/// A value without its optional, or nil.
func _flat(_ value: Any?) -> Any? {
    guard let value else { return nil }
    guard type(of: value) is any _OptionalValue.Type else { return value }
    guard let inner = Mirror(reflecting: value).children.first?.value else { return nil }
    return _flat(inner)
}

/// An object as a value of a type: numbers of any width from a number, an unsigned one from its bits.
func _typed<T>(_ value: Any?, _ type: T.Type) -> T? {
    let value = value is NSNull ? nil : _flat(value)
    guard let value else { return (T.self as? any _OptionalValue.Type)?.none as? T }
    if let typed = value as? T { return typed }
    if let number = value as? NSNumber {
        func from<N: FixedWidthInteger>(_ type: N.Type) -> Any { N(truncatingIfNeeded: number.int64Value) }
        let base = _unwrapped(T.self)
        if let integer = base as? any FixedWidthInteger.Type { return from(integer) as? T }
        if base == Double.self { return number.doubleValue as? T }
        if base == Float.self { return number.floatValue as? T }
        if base == Decimal.self { return number.decimalValue as? T }
    }
    return nil
}

func _open<R>(_ type: any Any.Type, _ body: _TypeUse<R>) -> R {
    func go<T>(_ type: T.Type) -> R { body.use(type) }
    return _openExistential(type, do: go)
}

/// Something to do with a type that is only known when it runs.
class _TypeUse<R> {
    func use<T>(_ type: T.Type) -> R { fatalError() }
}

final class Typed: _TypeUse<Any?> {
    let value: Any?
    init(_ value: Any?) { self.value = value }
    override func use<T>(_ type: T.Type) -> Any? { _typed(value, type).map { $0 as Any } }
}

extension Schema.Attribute {
    /// A value of the attribute's as a store's object has it.
    func stored(_ value: Any?) throws -> Any? {
        guard let value = _flat(value) else { return nil }
        if isTransformable { return (value as? NSObject) ?? (value as AnyObject) }
        if let composite = self as? Schema.CompositeAttribute { return try composite.parts(of: value) }
        if isJSON, let encodable = value as? any Encodable { return try JSONEncoder().encode(encodable) }
        // (an unsigned number is kept as the signed one of its size with the same bits)
        if let unsigned = value as? UInt16 { return NSNumber(value: Int16(bitPattern: unsigned)) }
        if let unsigned = value as? UInt32 { return NSNumber(value: Int32(bitPattern: unsigned)) }
        if let unsigned = value as? UInt64 { return NSNumber(value: Int64(bitPattern: unsigned)) }
        if let unsigned = value as? UInt { return NSNumber(value: Int64(bitPattern: UInt64(unsigned))) }
        return value as AnyObject
    }

    /// The value for what a store's object has.
    func value(_ stored: Any?) throws -> Any? {
        let base = _unwrapped(valueType)
        var plain: Any? = stored is NSNull ? nil : stored
        if plain != nil {
            if let composite = self as? Schema.CompositeAttribute {
                guard let type = base as? any Decodable.Type else { return nil }
                plain = try composite.whole(plain as? [String: Any] ?? [:], type)
            } else if isJSON, let data = plain as? Data, let type = base as? any Decodable.Type {
                plain = try JSONDecoder().decode(type, from: data)
            }
        }
        return _open(valueType, Typed(plain))
    }
}

extension Schema.CompositeAttribute {
    private var isRaw: Bool { _unwrapped(valueType) is any RawRepresentable.Type }

    /// A case without a value is kept as its name where its value would be.
    fileprivate func parts(of value: Any) throws -> [String: Any]? {
        if isRaw, let raw = value as? any RawRepresentable { return try properties[0].stored(raw.rawValue).map { [properties[0].name: $0] } }
        guard let value = value as? any Encodable, let all = try _ValueCoder.encode(value) as? [String: Any] else { return nil }
        return try parts(all)
    }

    private func parts(_ all: [String: Any]) throws -> [String: Any] {
        var result: [String: Any] = [:]
        for part in properties {
            guard let value = all[part.name] else { continue }
            if let composite = part as? Schema.CompositeAttribute {
                if composite.isRaw { result[part.name] = try composite.properties[0].stored(value).map { [composite.properties[0].name: $0] } }
                else if let inner = value as? [String: Any] { result[part.name] = try composite.parts(inner) }
            } else if let empty = value as? [String: Any], empty.isEmpty {
                result[part.name] = part.name
            } else if part.isTransformable || part.isJSON {
                result[part.name] = part.isTransformable ? value as AnyObject : try JSONSerialization.data(withJSONObject: value, options: .fragmentsAllowed)
            } else {
                result[part.name] = try part.stored(value)
            }
        }
        return result
    }

    fileprivate func whole<T: Decodable>(_ stored: [String: Any], _ type: T.Type) throws -> Any? {
        if isRaw { return try _ValueCoder.decode(type, from: stored[properties[0].name]) }
        if isOptional, !stored.values.contains(where: Self.isThere) { return nil }
        return try _ValueCoder.decode(type, from: whole(stored, isEnum: _isEnum(type)))
    }

    /// Whether a stored part has anything in it.
    private static func isThere(_ part: Any) -> Bool { (part as? [String: Any])?.values.contains(where: isThere) ?? !(part is NSNull) }

    private func whole(_ stored: [String: Any], isEnum: Bool) throws -> [String: Any] {
        var result: [String: Any] = [:]
        for part in properties {
            guard let value = stored[part.name], !(value is NSNull) else { continue }
            if let composite = part as? Schema.CompositeAttribute, let inner = value as? [String: Any] {
                if part.isOptional, !Self.isThere(inner) { continue }
                result[part.name] = composite.isRaw ? inner[composite.properties[0].name] : try composite.whole(inner, isEnum: _isEnum(_unwrapped(composite.valueType)))
            } else if part.isJSON, let data = value as? Data {
                result[part.name] = try JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed)
            } else {
                result[part.name] = isEnum && !(part is Schema.CompositeAttribute) ? [String: Any]() : value
            }
        }
        return result
    }
}

func _isEnum(_ type: any Any.Type) -> Bool { unsafeBitCast(type, to: UnsafeRawPointer.self).load(as: UInt.self) == 0x201 }
