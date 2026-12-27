// SPDX-License-Identifier: MIT OR Apache-2.0
//
// The assistant's schemas: names an app's intents, entities and enums say they follow. The
// names themselves are written by gen-declarations.py.

public enum AssistantSchemas {
    @_marker public protocol Model {}
    @_marker public protocol Intent: AssistantSchemas.Model {}
    @_marker public protocol Entity: AssistantSchemas.Model {}
    @_marker public protocol Enum: AssistantSchemas.Model {}
    public struct IntentSchema: AssistantSchemas.Intent {}
    public struct EntitySchema: AssistantSchemas.Entity {}
    public struct EnumSchema: AssistantSchemas.Enum {}
}

public struct AssistantSchema: Sendable {
    let identifier: String?

    public struct IntentSchema: AssistantSchemas.Intent {
        let identifier: String
        @usableFromInline init(_ identifier: String) { self.identifier = identifier }
    }

    public struct EntitySchema: AssistantSchemas.Entity {
        let identifier: String
        @usableFromInline init(_ identifier: String) { self.identifier = identifier }
    }

    public struct EnumSchema: AssistantSchemas.Enum {
        let identifier: String
        @usableFromInline init(_ identifier: String) { self.identifier = identifier }
    }

    public init(_ schema: some AssistantSchemas.Intent) { identifier = (schema as Any as? IntentSchema)?.identifier }
    public init(_ schema: some AssistantSchemas.Entity) { identifier = (schema as Any as? EntitySchema)?.identifier }
    public init(_ schema: some AssistantSchemas.Enum) { identifier = (schema as Any as? EnumSchema)?.identifier }
}
