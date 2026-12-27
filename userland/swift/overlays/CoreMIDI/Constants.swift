// SPDX-License-Identifier: MIT OR Apache-2.0
// The note attribute types as integers, by the names they had before MIDINoteAttribute.
@_exported import CoreMIDI

@available(*, deprecated, renamed: "MIDINoteAttribute.none")
@_alwaysEmitIntoClient public var kMIDINoteAttributeNone: Int { 0 }
@available(*, deprecated, renamed: "MIDINoteAttribute.manufacturerSpecific")
@_alwaysEmitIntoClient public var kMIDINoteAttributeManufacturerSpecific: Int { 1 }
@available(*, deprecated, renamed: "MIDINoteAttribute.profileSpecific")
@_alwaysEmitIntoClient public var kMIDINoteAttributeProfileSpecific: Int { 2 }
@available(*, deprecated, renamed: "MIDINoteAttribute.pitch")
@_alwaysEmitIntoClient public var kMIDINoteAttributePitch: Int { 3 }
