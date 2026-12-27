// SPDX-License-Identifier: MIT OR Apache-2.0
// IndexSet and RangeSet<Int>, each made from the other.

@available(macOS 15.0, iOS 18.0, watchOS 11.0, tvOS 18.0, visionOS 2.0, *)
extension IndexSet {
    /// nil when a range holds an index an index set can't (below zero, or Int.max).
    public init?(integersIn indices: RangeSet<Int>) {
        self.init()
        for range in indices.ranges {
            guard range.lowerBound >= 0, range.upperBound <= Int.max else { return nil }
            insert(integersIn: range)
        }
    }
}

@available(macOS 15.0, iOS 18.0, watchOS 11.0, tvOS 18.0, visionOS 2.0, *)
extension RangeSet where Bound == Int {
    public init(_ indices: IndexSet) {
        self.init(indices.rangeView.lazy.map { $0 })
    }
}
