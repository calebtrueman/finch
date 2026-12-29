// SPDX-License-Identifier: MIT OR Apache-2.0
//
// What SwiftData and Core Data have together: the managed object model of a schema.

public import CoreData
@_exported public import SwiftData

@_silgen_name("_FinchManagedObjectModel")
private func managedModel(_ schema: Schema) -> NSManagedObjectModel?

private func make(_ schema: Schema, _ other: NSManagedObjectModel?) -> NSManagedObjectModel? {
    guard let model = managedModel(schema) else { return nil }
    guard let other else { return model }
    return NSManagedObjectModel(byMerging: [other, model])
}

@available(swift 5.9)
@available(macOS 14, iOS 17, tvOS 17, watchOS 10, *)
extension NSManagedObjectModel {
    @available(macOS, introduced: 14.0, deprecated: 26.0, message: "Utilize static `makeManagedObjectModel` instead")
    @available(iOS, introduced: 17.0, deprecated: 26.0, message: "Utilize static `makeManagedObjectModel` instead")
    @available(tvOS, introduced: 17.0, deprecated: 26.0, message: "Utilize static `makeManagedObjectModel` instead")
    @available(watchOS, introduced: 10.0, deprecated: 26.0, message: "Utilize static `makeManagedObjectModel` instead")
    @available(visionOS, introduced: 1.0, deprecated: 26.0, message: "Utilize static `makeManagedObjectModel` instead")
    @available(*, deprecated, message: "Utilize static `makeManagedObjectModel` instead")
    public func makeManagedObjectModel(for schema: Schema, mergedWith managedObjectModel: NSManagedObjectModel? = nil) -> NSManagedObjectModel? {
        make(schema, managedObjectModel)
    }

    public static func makeManagedObjectModel(for entityTypes: [any PersistentModel.Type], mergedWith managedObjectModel: NSManagedObjectModel? = nil) -> NSManagedObjectModel? {
        make(Schema(entityTypes), managedObjectModel)
    }

    @available(macOS 26.0, iOS 26.0, tvOS 26.0, watchOS 26.0, visionOS 26.0, *)
    public static func makeManagedObjectModel(for entityTypes: any PersistentModel.Type..., mergedWith managedObjectModel: NSManagedObjectModel? = nil) -> NSManagedObjectModel? {
        make(Schema(entityTypes), managedObjectModel)
    }

    @available(macOS 26.0, iOS 26.0, tvOS 26.0, watchOS 26.0, visionOS 26.0, *)
    public static func makeManagedObjectModel(for schema: Schema, mergedWith managedObjectModel: NSManagedObjectModel? = nil) -> NSManagedObjectModel? {
        make(schema, managedObjectModel)
    }
}
