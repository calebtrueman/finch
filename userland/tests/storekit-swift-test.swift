// SPDX-License-Identifier: MIT OR Apache-2.0
// StoreKit's Swift side: what its errors, kinds, periods and purchase options say, and the lists of a
// Mac where nothing was bought. Nothing here buys, signs in or restores. On macOS the test first
// gives up the network and nearly every service for itself, and does nothing if it can't.
import Foundation
import StoreKit

@_silgen_name("sandbox_init") func sandbox_init(_ profile: UnsafePointer<CChar>, _ flags: UInt64, _ error: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?) -> Int32

setvbuf(stdout, nil, _IONBF, 0)
/* (where dladdr finds a class of macOS's shared cache isn't its library; anything not known to be
   another's counts as macOS's) */
let image = class_getImageName(SKPayment.self).map { String(cString: $0) } ?? ""
let isApples = (image.isEmpty || image.hasPrefix("/System/") || image.hasPrefix("/usr/")) && access("/System/Library/PrivateFrameworks/SignpostMetrics.framework", F_OK) == 0
fputs("StoreKit from \(image)\n", stderr)
if isApples,
    sandbox_init("(version 1)(allow default)(deny network*)(deny mach-lookup)(allow mach-lookup (global-name \"com.apple.logd\") (global-name \"com.apple.system.logger\") (global-name \"com.apple.cfprefsd.agent\") (global-name \"com.apple.cfprefsd.daemon\"))(deny file-write* (subpath \"/Users\"))", 0, nil) != 0 {
    print("not sealed")
    exit(1)
}
setenv("TZ", "UTC", 1)

func e(_ x: LocalizedError) { print(String(reflecting:x), "|", x.errorDescription ?? "nil", "|", x.failureReason ?? "nil", "|", x.recoverySuggestion ?? "nil", "|", (x as NSError).domain, (x as NSError).code, "|", x.localizedDescription) }
for x: StoreKitError in [.unknown,.userCancelled,.networkError(URLError(.notConnectedToInternet)),.systemError(NSError(domain:"d",code:3)),.notAvailableInStorefront,.notEntitled,.unsupported] { e(x) }
for x: Product.PurchaseError in [.invalidQuantity,.productUnavailable,.purchaseNotAllowed,.ineligibleForOffer,.invalidOfferIdentifier,.invalidOfferPrice,.invalidOfferSignature,.missingOfferParameters] { e(x) }
for x: Transaction.RefundRequestError in [.duplicateRequest,.failed] { e(x) }
for x: VerificationResult<Transaction>.VerificationError in [.revokedCertificate,.invalidCertificateChain,.invalidDeviceVerification,.invalidEncoding,.invalidSignature,.missingRequiredProperties] { e(x) }
print([Product.ProductType.consumable,.nonConsumable,.nonRenewable,.autoRenewable,.init(rawValue:"zz")].map{($0.rawValue,$0.localizedDescription)})
print([Product.SubscriptionInfo.RenewalState.subscribed,.expired,.inBillingRetryPeriod,.inGracePeriod,.revoked,.init(rawValue:9)].map{($0.rawValue,$0.localizedDescription)})
typealias R = Product.SubscriptionInfo.RenewalInfo
print([R.ExpirationReason.autoRenewDisabled,.billingError,.didNotConsentToPriceIncrease,.productUnavailable,.unknown,.init(rawValue:77)].map{($0.rawValue,$0.localizedDescription)})
print([R.PriceIncreaseStatus.noIncreasePending,.pending,.agreed].map{$0.localizedDescription})
print([Product.SubscriptionOffer.OfferType.introductory,.promotional,.winBack,.init(rawValue:"q")].map{($0.rawValue,$0.localizedDescription)})
print([Transaction.OfferType.introductory,.promotional,.code,.winBack,.init(rawValue:8)].map{($0.rawValue,$0.localizedDescription)})
print([Product.SubscriptionOffer.PaymentMode.payAsYouGo,.payUpFront,.freeTrial,.init(rawValue:"q")].map{($0.rawValue,$0.localizedDescription)})
print([Product.SubscriptionPeriod.Unit.day,.week,.month,.year].map{($0.debugDescription,$0.localizedDescription,"\($0)")})
print([Transaction.RevocationReason.developerIssue,.other,.init(rawValue:8)].map{($0.rawValue,$0.localizedDescription)})
print([Transaction.OwnershipType.purchased,.familyShared,.init(rawValue:"Q")].map{($0.rawValue,$0.localizedDescription)})
print([Transaction.Reason.purchase,.renewal].map(\.rawValue),[Transaction.RevocationType.familyRevocation,.fullRefund,.proratedRefund].map(\.rawValue),[Transaction.Offer.PaymentMode.freeTrial,.payAsYouGo,.payUpFront,.oneTime].map(\.rawValue))
print([AppStore.Environment.production,.sandbox,.xcode].map(\.rawValue),[AppStore.Platform.iOS,.macOS,.tvOS,.visionOS].map(\.rawValue))
typealias A = Transaction.AdvancedCommerceInfo
print([A.Offer.Reason.acquisition,.retention,.winBack].map(\.rawValue),[A.Refund.Reason.legal,.modifyItems,.unintended,.unfulfilled,.unsatisfied,.other].map(\.rawValue),[A.Refund.RefundType.custom,.proRated,.full].map(\.rawValue))
typealias P = R.AdvancedCommerceInfo.Item.PriceIncreaseInfo.Status
print([P.pending,.accepted,.scheduled].map(\.rawValue))
print(Transaction.Reason.purchase, String(reflecting: AppStore.Environment.xcode))
for p in [Product.SubscriptionPeriod.weekly,.monthly,.yearly,.everyThreeDays,.everyTwoWeeks,.everyTwoMonths,.everyThreeMonths,.everySixMonths] {
 let us = Locale(identifier:"en_US"); let r = Date(timeIntervalSince1970: 1_700_000_000)
 print(p, p.debugDescription, p.value, DateComponents(subscriptionPeriod:p), p.formatted(.units(width:.wide).locale(us), referenceDate:r), p.formatted(.components(style:.wide).locale(us), referenceDate:r), p.dateRange(referenceDate:r))
}
for l in ["en_US","fr_FR","de_DE","ja_JP","ar"] { let f = Product.SubscriptionPeriod.Unit.FormatStyle.self; let j = try! JSONDecoder().decode(f, from: try! JSONEncoder().encode(Locale(identifier:"en_US"))); print(l,[Product.SubscriptionPeriod.Unit.day,.week,.month,.year].map{$0.formatted(j.locale(Locale(identifier:l)))}, (try! JSONDecoder().decode(f, from: JSONEncoder().encode(j)))==j, j==j.locale(Locale(identifier:l))) }
print(Product.SubscriptionPeriod.Unit.day < .week, Product.SubscriptionPeriod.Unit.year < .month)
let u = UUID(uuidString:"70B89F27-1634-3580-A695-57CDB41D7743")!
let sig = Product.SubscriptionOffer.Signature(keyID:"k",nonce:u,timestamp:5,signature:Data([1,2]))
let opts: [Product.PurchaseOption] = [.appAccountToken(u),.custom(key:"a",value:"b"),.custom(key:"a",value:2.5),.custom(key:"a",value:true),.custom(key:"a",value:Data([1,2])),.onStorefrontChange{_ in true},.promotionalOffer(offerID:"o",keyID:"k",nonce:u,signature:Data([1,2]),timestamp:5),.promotionalOffer(offerID:"o",signature:sig),.quantity(3),.simulatesAskToBuyInSandbox(true),.introductoryOfferEligibility(compactJWS:"x.y.z")]+Product.PurchaseOption.promotionalOffer("o",compactJWS:"x.y.z")
for o in opts { print(String(o.debugDescription.sorted()), "|", o.debugDescription.count, "|", o.debugDescription.contains("[") ? "" : "\(o)") }
print(opts[1]==opts[2], opts[2]==opts[3], opts[6]==opts[7], Set(opts).count, opts[5]==Product.PurchaseOption.onStorefrontChange{_ in false}, Product.PurchaseOption.quantity(1)==Product.PurchaseOption.quantity(2))
print(AdvancedCommerceProduct.PurchaseOption.onStorefrontChange{_ in true}.debugDescription, AdvancedCommerceProduct.PurchaseOption.onStorefrontChange{_ in true}==AdvancedCommerceProduct.PurchaseOption.onStorefrontChange{_ in false})
print(ExternalPurchase.NoticeResult.cancelled, ExternalPurchaseCustomLink.NoticeType.browser.rawValue, ExternalPurchaseCustomLink.NoticeType(rawValue:5) as Any)
print(AppStoreMerchandisingKind.subscriptionBundle("g"))

// What is listed: nothing. What waits for news goes on waiting.
func count<S: AsyncSequence & Sendable>(_ name: String, _ all: S) async {
    let said = await withTaskGroup(of: String.self) { group in
        group.add(all)
        group.addTask {
            try? await Task.sleep(for: .seconds(1))
            return "waits"
        }
        let first = await group.next()!
        group.cancelAll()
        return first
    }
    print(name, said)
}
extension TaskGroup<String> {
    mutating func add<S: AsyncSequence & Sendable>(_ all: S) {
        addTask {
            var n = 0
            do { for try await _ in all { n += 1 } } catch { return "threw" }
            return "ended after \(n)"
        }
    }
}
await count("all", Transaction.all)
await count("entitlements", Transaction.currentEntitlements)
await count("unfinished", Transaction.unfinished)
await count("all of one", Transaction.all(for: "a"))
await count("entitlements to one", Transaction.currentEntitlements(for: "a"))
await count("news of purchases", Transaction.updates)
await count("news of the storefront", Storefront.updates)
await count("news of subscriptions", Product.SubscriptionInfo.Status.updates)
await count("subscriptions", Product.SubscriptionInfo.Status.all)
await count("purchases begun elsewhere", PurchaseIntent.intents)
print("storefront", await Storefront.current == nil, "latest", await Transaction.latest(for: "a") == nil, "entitled", await Transaction.currentEntitlement(for: "a") == nil)
print("status", (try? await Product.SubscriptionInfo.status(for: "g").count) as Any, (try? await Product.SubscriptionInfo.status(transactionID: 5)) as Any)
print("introductory offer", await Product.SubscriptionInfo.isEligibleForIntroOffer(for: "g"), "age", await AppStore.ageRatingCode as Any)
print("elsewhere", await ExternalPurchase.canPresent, await ExternalPurchaseLink.canOpen, await ExternalPurchaseLink.eligibleURLs as Any, await ExternalPurchaseCustomLink.isEligible)
do { print("products", try await Product.products(for: ["a"])) } catch { print("products threw a", type(of: error)) }
do { print("advanced", try await AdvancedCommerceProduct(id: "a")) } catch { print("advanced threw a", type(of: error)) }
// (Foundation's, which subscription periods are written with)
let us=Locale(identifier:"en_US")
var utc=Calendar(identifier:.gregorian); utc.timeZone=TimeZone(identifier:"UTC")!
for (n,c) in [("current",Calendar.current),("utc",utc)] {
let r=Date(timeIntervalSince1970:1_700_000_000)
for (k,v) in [(Calendar.Component.year,1),(.month,2),(.month,3),(.month,6),(.day,40),(.hour,30),(.weekOfYear,5),(.second,100000),(.year,3)] {
 let e=c.date(byAdding:k,value:v,to:r)!
 print(n,k,v,(r..<e).formatted(.components(style:.wide).locale(us)), "|", (r..<e).formatted(Date.ComponentsFormatStyle(style:.abbreviated,locale:us,calendar:c)), "|", (r..<e).formatted(Date.ComponentsFormatStyle(style:.narrow,locale:us,calendar:c,fields:[.month,.day])), "|", (r..<e).formatted(Date.ComponentsFormatStyle(style:.condensedAbbreviated,locale:us,calendar:c,fields:[.week,.hour])),"|",(r..<e).formatted(Date.ComponentsFormatStyle(style:.spellOut,locale:us,calendar:c)))
}}
