// SPDX-License-Identifier: MIT OR Apache-2.0
// Secure decoding of arrays and dictionaries, over NSCoder's and NSKeyedUnarchiver's
// Objective-C methods.

@available(macOS 11.0, iOS 14.0, watchOS 7.0, tvOS 14.0, *)
extension NSCoder {
    @nonobjc public func decodeArrayOfObjects(ofClasses classes: [AnyClass], forKey key: String) -> [Any]? {
        __decodeArrayOfObjects(ofClasses: NSSet(array: classes) as! Set<AnyHashable>, forKey: key)
    }
    @nonobjc public func decodeDictionary<DecodedKey: NSObject & NSCopying & NSSecureCoding, DecodedObject: NSObject & NSSecureCoding>(
        withKeyClass keyClass: DecodedKey.Type, objectClass: DecodedObject.Type, forKey key: String) -> [DecodedKey: DecodedObject]? {
        __decodeDictionary(withKeysOf: keyClass, objectsOf: objectClass, forKey: key) as? [DecodedKey: DecodedObject]
    }
    @nonobjc public func decodeDictionary(withKeysOfClasses keyClasses: [AnyClass], objectsOfClasses classes: [AnyClass],
                                          forKey key: String) -> [AnyHashable: Any]? {
        __decodeDictionary(withKeysOfClasses: NSSet(array: keyClasses) as! Set<AnyHashable>,
                                   objectsOfClasses: NSSet(array: classes) as! Set<AnyHashable>, forKey: key)
    }
}

@available(macOS 11.0, iOS 14.0, watchOS 7.0, tvOS 14.0, *)
extension NSKeyedUnarchiver {
    @nonobjc public static func unarchivedArrayOfObjects<DecodedObject: NSObject & NSSecureCoding>(
        ofClass cls: DecodedObject.Type, from data: Data) throws -> [DecodedObject]? {
        try __unarchivedArrayOfObjects(of: cls, from: data) as? [DecodedObject]
    }
    @nonobjc public static func unarchivedArrayOfObjects(ofClasses classes: [AnyClass], from data: Data) throws -> [Any]? {
        try __unarchivedArrayOfObjects(ofClasses: NSSet(array: classes) as! Set<AnyHashable>, from: data)
    }
    @nonobjc public static func unarchivedDictionary<DecodedKey: NSObject & NSCopying & NSSecureCoding, DecodedObject: NSObject & NSSecureCoding>(
        ofKeyClass keyClass: DecodedKey.Type, objectClass: DecodedObject.Type, from data: Data) throws -> [DecodedKey: DecodedObject]? {
        try __unarchivedDictionary(withKeysOf: keyClass, objectsOf: objectClass, from: data) as? [DecodedKey: DecodedObject]
    }
    @nonobjc public static func unarchivedDictionary(keysOfClasses keyClasses: [AnyClass], objectsOfClasses objectClasses: [AnyClass],
                                                     from data: Data) throws -> [AnyHashable: Any]? {
        try __unarchivedDictionary(withKeysOfClasses: NSSet(array: keyClasses) as! Set<AnyHashable>,
                                           objectsOfClasses: NSSet(array: objectClasses) as! Set<AnyHashable>, from: data)
    }
}
