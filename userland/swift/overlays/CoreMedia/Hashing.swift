// SPDX-License-Identifier: MIT OR Apache-2.0
// Times and ranges as keys: equal ones hash alike, whatever their timescales.
import Foundation

extension CMTime: Hashable {
    public func hash(into hasher: inout Hasher) {
        guard isNumeric else {
            // (every invalid time is equal to every other)
            hasher.combine(isValid ? flags.rawValue & CMTimeFlags.impliedValueFlagsMask.rawValue : 0)
            return
        }
        // In lowest terms.
        var (a, b) = (value.magnitude, UInt64(timescale.magnitude))
        while b != 0 { (a, b) = (b, a % b) }
        let divisor = max(a, 1)
        hasher.combine(value.signum())
        hasher.combine(value.magnitude / divisor)
        hasher.combine(UInt64(timescale.magnitude) / divisor)
        hasher.combine(epoch)
    }
}

extension CMTimeRange: Hashable {
    public func hash(into hasher: inout Hasher) {
        hasher.combine(start)
        hasher.combine(duration)
    }
}
