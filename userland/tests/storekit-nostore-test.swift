// SPDX-License-Identifier: MIT OR Apache-2.0
// Finch has no App Store: every way of buying, restoring or proving a purchase must fail, and none
// may report one. (Finch only: macOS's own would put up sheets, so with it this does nothing.)
import AppKit
import StoreKit

/* (where dladdr finds a class of macOS's shared cache isn't its library; anything not known to be
   another's counts as macOS's) */
let image = class_getImageName(SKPayment.self).map { String(cString: $0) } ?? ""
let isApples = (image.isEmpty || image.hasPrefix("/System/") || image.hasPrefix("/usr/")) && access("/System/Library/PrivateFrameworks/SignpostMetrics.framework", F_OK) == 0
if isApples {
    print("macOS's StoreKit isn't asked")
    exit(0)
}
var checks = 0, failures = 0
func check(_ good: Bool, _ what: String) {
    checks += 1
    if !good { failures += 1; print("FAILED:", what) }
}
@MainActor func refused(_ what: String, _ ask: @MainActor () async throws -> Any, _ right: (any Error) -> Bool) async {
    do { check(false, "\(what) answered \(try await ask())") } catch { check(right(error), "\(what): \(error)") }
}
func noStore(_ error: any Error) -> Bool { if case StoreKitError.networkError = error { true } else { false } }
func notHere(_ error: any Error) -> Bool { if case StoreKitError.notAvailableInStorefront = error { true } else { false } }

final class Observer: NSObject, SKPaymentTransactionObserver, SKProductsRequestDelegate {
    var seen: [SKPaymentTransaction] = [], removed = 0, restore: NSError?, request: NSError?, restored = false, products = false
    func paymentQueue(_ queue: SKPaymentQueue, updatedTransactions all: [SKPaymentTransaction]) { seen += all }
    func paymentQueue(_ queue: SKPaymentQueue, removedTransactions all: [SKPaymentTransaction]) { removed += all.count }
    func paymentQueue(_ queue: SKPaymentQueue, restoreCompletedTransactionsFailedWithError error: any Error) { restore = error as NSError }
    func paymentQueueRestoreCompletedTransactionsFinished(_ queue: SKPaymentQueue) { restored = true }
    func productsRequest(_ request: SKProductsRequest, didReceive response: SKProductsResponse) { products = true }
    func requestDidFinish(_ request: SKRequest) { products = true }
    func request(_ request: SKRequest, didFailWithError error: any Error) { self.request = error as NSError }
}
func settle() async { try? await Task.sleep(for: .milliseconds(200)) }

check(!SKPaymentQueue.canMakePayments() && !AppStore.canMakePayments, "payments aren't allowed")
let observer = Observer(), queue = SKPaymentQueue.default()
queue.add(observer)
queue.add(SKMutablePayment())
await settle()
check(observer.seen.count == 1 && queue.transactions.count == 1, "one transaction, in the queue")
if let failed = observer.seen.first {
    check(failed.transactionState == .failed, "it failed")
    check((failed.error as? SKError)?.code == .paymentNotAllowed, "because payments aren't allowed")
    check(failed.transactionIdentifier == nil && failed.original == nil, "it has no identifier and restores nothing")
    queue.finishTransaction(failed)
    await settle()
    check(queue.transactions.isEmpty && observer.removed == 1, "finished, it is gone")
}
queue.restoreCompletedTransactions()
await settle()
check(!observer.restored && observer.restore?.domain == SKErrorDomain, "restoring fails")
check(observer.seen.count == 1, "and restores nothing")
for request in [SKProductsRequest(productIdentifiers: ["a"]), SKReceiptRefreshRequest(receiptProperties: nil)] {
    observer.request = nil
    request.delegate = observer
    request.start()
    await settle()
    check(observer.request?.domain == SKErrorDomain && !observer.products, "\(type(of: request)) fails")
    observer.request = nil
    request.start()
    request.cancel()
    await settle()
    check(observer.request == nil, "cancelled, it says nothing")
}
check(queue.storefront == nil, "no storefront")

await refused("the app's receipt", { try await AppTransaction.shared }, noStore)
await refused("a new receipt", { try await AppTransaction.refresh() }, noStore)
await refused("restoring", { try await AppStore.sync() }, noStore)
await refused("products", { try await Product.products(for: ["a"]) }, noStore)
await refused("no products", { try await Product.products(for: [String]()) }, noStore)
await refused("an advanced product", { try await AdvancedCommerceProduct(id: "a") }, noStore)
let window = NSWindow(contentRect: .zero, styleMask: [], backing: .buffered, defer: true), controller = NSViewController()
let sheets = NSApplication.shared.windows.count
await refused("a refund", { try await Transaction.beginRefundRequest(for: 1, in: controller) }, { $0 as? Transaction.RefundRequestError == .failed })
await refused("an offer's sheet", { try await AppStore.presentMerchandising(.subscriptionBundle("g"), from: window) }, noStore)
await refused("an offer code", { try await AppStore.presentOfferCodeRedeemSheet(from: controller) }, noStore)
await refused("buying elsewhere", { try await ExternalPurchase.presentNoticeSheet() }, notHere)
await refused("a link elsewhere", { try await ExternalPurchaseLink.open() }, notHere)
await refused("a link's address", { try await ExternalPurchaseLink.open(url: URL(string: "https://example.org")!) }, notHere)
await refused("a link of one's own", { try await ExternalPurchaseCustomLink.showNotice(type: .browser) }, notHere)
await refused("its token", { try await ExternalPurchaseCustomLink.token(for: "ACQUISITION") as Any }, noStore)
AppStore.requestReview(in: controller)
SKStoreReviewController.requestReview()
check(NSApplication.shared.windows.count == sheets, "nothing was put up")

let music = SKCloudServiceController()
check(SKCloudServiceController.authorizationStatus() == .denied, "no access to Apple Music")
check(await SKCloudServiceController.requestAuthorization() == .denied, "and asking gives none")
await refused("what Apple Music can do", { try await music.requestCapabilities() }, { ($0 as? SKError)?.code == .cloudServicePermissionDenied })
await refused("its token", { try await music.requestUserToken(forDeveloperToken: "x") }, { ($0 as? SKError)?.code == .cloudServicePermissionDenied })
let promotions = SKProductStorePromotionController.default()
await refused("promotions", { try await promotions.promotionOrder() }, { $0 is SKError })
SKArcadeService.arcadeSubscriptionStatus(withNonce: 5) { status, length, code, codeLength, error in
    check(status == nil && length == 0 && code == nil && codeLength == 0 && error != nil, "no Arcade subscription")
}
await settle()

// A value that isn't verified is only had by asking for it as such.
let bad = VerificationResult<Int>.unverified(3, .invalidSignature)
check((try? bad.payloadValue) == nil && bad.unsafePayloadValue == 3, "an unverified value throws")
print("\(checks) checks, \(failures) failed")
