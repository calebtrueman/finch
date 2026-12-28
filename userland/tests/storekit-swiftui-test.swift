// SPDX-License-Identifier: MIT OR Apache-2.0
// The values of StoreKit's SwiftUI side: states of tasks, relationships, placements, labels. No view
// is shown and nothing asks the store. On macOS the test first gives up the network and nearly every
// service for itself, and does nothing if it can't.
import Foundation
import StoreKit
import SwiftUI

setvbuf(stdout, nil, _IONBF, 0)
/* (where dladdr finds a class of macOS's shared cache isn't its library; anything not known to be
   another's counts as macOS's) */
let image = class_getImageName(SKPayment.self).map { String(cString: $0) } ?? ""
let isApples = (image.isEmpty || image.hasPrefix("/System/") || image.hasPrefix("/usr/")) && access("/System/Library/PrivateFrameworks/SignpostMetrics.framework", F_OK) == 0
fputs("StoreKit from \(image)\n", stderr)
if isApples, !finch_seal_and_prove() {
    print("not sealed")
    exit(1)
}

struct Bad: Error {}
func name<T>(_ state: EntitlementTaskState<T>) -> String {
    switch state {
    case .loading: "loading"
    case let .failure(error): "failure \(type(of: error))"
    case let .success(value): "success \(value)"
    @unknown default: "?"
    }
}
print("== entitlement states")
let states: [EntitlementTaskState<Int>] = [.loading, .failure(Bad()), .success(3)]
for state in states {
    print(name(state), state.value as Any, name(state.map { $0 * 2 }), name(state.flatMap { $0 > 2 ? .loading : .success("small") }))
    print(name(await state.map { value async in "\(value)!" }), name(await state.flatMap { value async in EntitlementTaskState<Int>.failure(StoreKitError.unknown) }))
    do { print(name(try state.map { _ -> Int in throw Bad() })) } catch { print("threw", error) }
}
print(EntitlementTaskState<VerificationResult<StoreKit.Transaction>?>.success(nil).transaction as Any,
      EntitlementTaskState<VerificationResult<StoreKit.Transaction>?>.loading.transaction as Any)

print("== products' states")
print(Product.TaskState.loading.product as Any, Product.TaskState.unavailable.product as Any, Product.TaskState.failure(Bad()).product as Any)
print(Product.CollectionTaskState.loading.products as Any, Product.CollectionTaskState.failure(Bad()).products as Any,
      Product.CollectionTaskState.success([], unavailable: ["a"]).products as Any)
print(ProductIconPhase.loading.error as Any, ProductIconPhase.failure(Bad()).error as Any, ProductIconPhase.unavailable.promotionalIcon as Any,
      ProductIconPhase.success(Image(systemName: "star")).promotionalIcon == nil)

print("== relationships")
typealias Relationship = Product.SubscriptionRelationship
print([Relationship.current, .downgrade, .crossgrade, .upgrade, .all, [], [.upgrade, .current]].map(\.rawValue), Relationship.all.contains(.crossgrade))

print("== placements")
let keys: [(String, SubscriptionStoreControlPlacementKey)] = [
    ("automatic", AutomaticSubscriptionStoreControlPlacement.automatic.rawValue), ("scrollView", .scrollView), ("bottomBar", .bottomBar),
    ("buttonsInBottomBar", .buttonsInBottomBar)]
for (name, key) in keys { print(name, keys.map { $0.1 == key }, key.hashValue == key.hashValue) }
@MainActor func placements<S: SubscriptionStoreControlStyle>(_ style: S) {
    print(S.self, keys.map { (S.Placement(rawValue: $0.1)?.rawValue).map { made in keys.first { $0.1 == made }?.0 ?? "another" } ?? "none" },
          keys.first { $0.1 == S.Placement.automatic.rawValue }?.0 ?? "another")
}
placements(.automatic)
placements(.buttons)
placements(.picker)
placements(.prominentPicker)
placements(.compactPicker)
placements(.pagedPicker)
placements(.pagedProminentPicker)
typealias Key = SubscriptionStoreControlPlacementKey
let own: [Key] = [AutomaticSubscriptionStoreControlStyle.Placement.automatic.rawValue, ButtonsSubscriptionStoreControlStyle.Placement.automatic.rawValue,
                  PickerSubscriptionStoreControlStyle.Placement.automatic.rawValue, CompactPickerSubscriptionStoreControlStyle.Placement.automatic.rawValue,
                  PagedPickerSubscriptionStoreControlStyle.Placement.automatic.rawValue]
for key in own { print(own.map { $0 == key }, keys.map { $0.1 == key }) }
@MainActor func takes<S: SubscriptionStoreControlStyle>(_ style: S) { print(S.self, own.map { S.Placement(rawValue: $0) != nil }) }
takes(.automatic)
takes(.buttons)
takes(.picker)
takes(.compactPicker)
takes(.pagedPicker)
print(AutomaticSubscriptionStoreControlPlacement.scrollView.rawValue == .scrollView, AutomaticSubscriptionStoreControlPlacement.bottomBar.rawValue == .bottomBar,
      AutomaticSubscriptionStoreControlPlacement.buttonsInBottomBar.rawValue == .buttonsInBottomBar)

print("== labels")
typealias Label = SubscriptionStoreButtonLabel
let labels: [(String, Label)] = [
    ("automatic", .automatic), ("singleLine", .singleLine), ("multiline", .multiline), ("action", .action), ("displayName", .displayName), ("price", .price),
    ("singleLine.price", .singleLine.price), ("price.singleLine", .price.singleLine), ("price.action", .price.action), ("multiline.singleLine", .multiline.singleLine),
    ("singleLine.multiline.displayName", .singleLine.multiline.displayName), ("displayName.multiline", .displayName.multiline), ("automatic.price", .automatic.price)]
for (name, label) in labels { print(name, labels.map { $0.1 == label ? 1 : 0 }) }

print("== policies and backgrounds")
print(SubscriptionStorePolicyKind.termsOfService == .privacyPolicy, SubscriptionStorePolicyKind.privacyPolicy == .privacyPolicy)
let containers: [ContainerBackgroundPlacement] = [.window, .subscriptionStore, .subscriptionStoreHeader, .subscriptionStoreFullHeight]
for container in containers { print(containers.map { $0 == container }) }

print("== content")
@StoreContentBuilder @MainActor func content(_ flag: Bool) -> some StoreContent {
    SubscriptionOptionGroup("One", isIncluded: { _ in true })
    if flag { SubscriptionPeriodGroupSet() }
    if flag { SubscriptionOptionSection("Two", isIncluded: { _ in false }) } else { SubscriptionOptionGroup { SubscriptionPeriodGroupSet() } }
}
print(type(of: SubscriptionStoreView(groupID: "group") { Text("Plans") }), type(of: ProductView(id: "a")), type(of: StoreView(ids: ["a"])))
print(type(of: ProductView(id: "a") { Color.red }), type(of: StoreView(ids: ["a"]) { _ in Color.red }))
_ = SubscriptionStoreView(groupID: "group") { content(true) }
