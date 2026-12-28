// SPDX-License-Identifier: MIT OR Apache-2.0
// Finch has no App Store: the SwiftUI views and modifiers that ask it something must hear that it
// failed, put up nothing, and never tell of a purchase. (Finch only: macOS's own would put up
// sheets, so with it this does nothing.)
import AppKit
import StoreKit
import SwiftUI

/* (where dladdr finds a class of macOS's shared cache isn't its library; anything not known to be
   another's counts as macOS's) */
let image = class_getImageName(SKPayment.self).map { String(cString: $0) } ?? ""
let isApples = (image.isEmpty || image.hasPrefix("/System/") || image.hasPrefix("/usr/")) && access("/System/Library/PrivateFrameworks/SignpostMetrics.framework", F_OK) == 0
if isApples {
    print("macOS's StoreKit isn't asked")
    exit(0)
}
var log: [String: [String]] = [:]
@MainActor func note(_ what: String, _ text: String) { log[what, default: []].append(text) }
func name(_ error: any Error) -> String {
    switch error {
    case StoreKitError.networkError: "no store"
    case let error as StoreKit.Transaction.RefundRequestError: "refund \(error)"
    default: "\(error)"
    }
}
struct Asks: View {
    @State var refund = true
    @State var code = true
    @State var merchandise = true
    @Environment(\.requestReview) var requestReview
    var body: some View {
        Color.clear
            .storeProductTask(for: "a") { state in
                switch state {
                case .loading: note("product", "loading")
                case .unavailable: note("product", "unavailable")
                case let .failure(error): note("product", name(error))
                case .success: note("product", "SUCCESS")
                }
            }
            .storeProductsTask(for: ["a", "b"]) { state in
                switch state {
                case .loading: note("products", "loading")
                case let .failure(error): note("products", name(error))
                case .success: note("products", "SUCCESS")
                }
            }
            .currentEntitlementTask(for: "a") { state in
                switch state {
                case .loading: note("entitlement", "loading")
                case let .failure(error): note("entitlement", name(error))
                case let .success(value): note("entitlement", value == nil ? "none" : "SUCCESS")
                }
            }
            .subscriptionStatusTask(for: "g") { state in
                switch state {
                case .loading: note("status", "loading")
                case let .failure(error): note("status", name(error))
                case let .success(value): note("status", value.isEmpty ? "none" : "SUCCESS")
                }
            }
            .refundRequestSheet(for: 1, isPresented: $refund) { result in
                if case let .failure(error) = result { note("refund", name(error)) } else { note("refund", "SUCCESS") }
            }
            .offerCodeRedemption(isPresented: $code) { result in
                if case let .failure(error) = result { note("code", name(error)) } else { note("code", "SUCCESS") }
            }
            .modifier(Merchandise(isPresented: $merchandise))
            .onInAppPurchaseCompletion { _, _ in note("purchase", "COMPLETED") }
            .onChange(of: [refund, code, merchandise]) { _, now in if now == [false, false, false] { note("sheets", "all put away") } }
            .onAppear { requestReview() }
    }
}
struct Merchandise: ViewModifier {
    @Binding var isPresented: Bool
    func body(content: Content) -> some View {
        if #available(macOS 26.2, *) {
            content.appStoreMerchandising(isPresented: $isPresented, kind: .subscriptionBundle("p")) { result in
                if case let .failure(error) = result { note("merchandising", name(error)) } else { note("merchandising", "SUCCESS") }
            }
        } else { content }
    }
}
struct Told: ProductViewStyle {
    func makeBody(configuration: Configuration) -> some View {
        let state = switch configuration.state {
        case .loading: "loading"
        case .unavailable: "unavailable"
        case let .failure(error): name(error)
        case .success: "SUCCESS"
        }
        let _ = note("style", state + (configuration.hasCurrentEntitlement ? " ENTITLED" : "") + (configuration.product == nil ? "" : " PRODUCT") + " \(configuration.descriptionVisibility)")
        configuration.icon.onAppear { configuration.purchase() }
    }
}
struct Stores: View {
    var body: some View {
        VStack {
            ProductView(id: "a") { Color.red } placeholderIcon: { Color.blue.onAppear { note("icon", "placeholder") } }
                .productViewStyle(Told()).productDescription(.hidden).onInAppPurchaseCompletion { _, _ in note("purchase", "COMPLETED") }
            StoreView(ids: ["a", "b"]) { _ in Color.red.onAppear { note("store", "SHOWS A PRODUCT") } }
            SubscriptionStoreView(groupID: "g") { Color.green.onAppear { note("marketing", "shown") } }
                .subscriptionStoreControlStyle(.buttons, placement: .bottomBar)
                .storeButton(.visible, for: .cancellation, .policies, .restorePurchases)
                .subscriptionStorePolicyDestination(url: URL(string: "https://example.com")!, for: .privacyPolicy)
                .onInAppPurchaseStart { _ in note("purchase", "STARTED") }
        }
    }
}
_ = NSApplication.shared
var windows: [NSWindow] = []
@MainActor func host(_ content: some View) {
    let view = NSHostingView(rootView: content)
    view.frame = NSRect(x: 0, y: 0, width: 500, height: 700)
    let window = NSWindow(contentRect: view.frame, styleMask: .borderless, backing: .buffered, defer: true)
    window.isReleasedWhenClosed = false
    window.contentView = view
    windows.append(window)
}
MainActor.assumeIsolated {
    host(Asks())
    host(Stores())
}
for _ in 0..<40 {
    windows.forEach { $0.contentView?.layoutSubtreeIfNeeded() }
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
}
for (what, texts) in log.sorted(by: { $0.key < $1.key }) {
    /* (how often a view is drawn isn't fixed) */
    print(what, texts.reduce(into: [String]()) { if $0.last != $1 { $0.append($1) } })
}
print("sheets \(windows.filter { $0.attachedSheet != nil }.count), windows shown \(NSApp.windows.filter(\.isVisible).count)")
