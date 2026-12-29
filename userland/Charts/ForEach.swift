// SPDX-License-Identifier: MIT OR Apache-2.0
// ForEach has no public initializer for content that isn't a view. SwiftUI exports the function
// that makes one for other frameworks; it is called by its name.
import SwiftUI

@_silgen_name("$s7SwiftUI7ForEachVAAE6create_2id7contentACyxq_q0_Gx_s7KeyPathCy7ElementQzq_Gq0_AKctFZ")
private func createForEach<Data: RandomAccessCollection, ID: Hashable, Content>(_ data: Data, _ id: KeyPath<Data.Element, ID>, _ content: @escaping (Data.Element) -> Content) -> ForEach<Data, ID, Content>

func makeForEach<Data: RandomAccessCollection, ID: Hashable, Content>(_ data: Data, _ id: KeyPath<Data.Element, ID>, _ content: @escaping (Data.Element) -> Content) -> ForEach<Data, ID, Content> {
    createForEach(data, id, content)
}
