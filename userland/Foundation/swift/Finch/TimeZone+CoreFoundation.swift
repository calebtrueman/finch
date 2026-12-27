// SPDX-License-Identifier: MIT OR Apache-2.0
// The default and the system's time zone are Core Foundation's; Swift's calendars and time zones
// keep them too, and are told when one changes (NSForSwiftFoundation.m).

@_cdecl("_FinchTimeZoneChanged")
func _FinchTimeZoneChanged(_ newDefault: NSTimeZone?, _ systemReset: Bool) {
    if systemReset {
        _ = TimeZone.resetSystemTimeZone()
    } else {
        TimeZoneCache.cache.setDefault(newDefault.map { $0 as TimeZone })
    }
}
