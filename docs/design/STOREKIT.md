# StoreKit

Finch has no App Store and no account to buy with. StoreKit (`userland/StoreKit`) is there so that apps that sell or check something start, and find that nothing was bought and nothing can be.

## The rule

No purchase, receipt or entitlement is ever reported that didn't happen, and nothing contacts a server.

- Payments aren't allowed (`canMakePayments` is false). A payment put in the queue comes back failed, "payment not allowed", with no identifier. Restoring fails.
- `Transaction.all`, `currentEntitlements` and `unfinished` are empty. What waits for news (`Transaction.updates`, `Storefront.updates`, `PurchaseIntent.intents`) waits until its task is cancelled, as on macOS.
- `AppTransaction.shared`, `refresh()`, `AppStore.sync()` and requests for products throw: the store can't be reached.
- No sheet is put up. Refunds, offer codes, merchandising and purchases elsewhere throw; a request for a review does nothing. `SKStoreProductViewController` says that the store isn't available, with a button to close it.
- There is no storefront. Apple Music access is denied, and there is no Apple Arcade subscription.
- `SKTerminateForInvalidReceipt` ends the app with status 173, as macOS does. macOS then fetches a receipt; Finch has none to fetch.

`VerificationResult` fails closed: `payloadValue` throws for anything not verified, and Finch verifies nothing.

## Values

A `Product`, `Transaction`, `RenewalInfo` or `AppTransaction` comes only from a store's signed answer. The types are complete, so that apps load and can hold them, but there is on purpose no way to make one: no decoder from JSON, and no local store for testing. If one is ever added, it has to check signatures before anything is `verified`.

What an app can make itself is macOS's: errors and their texts, names of kinds and offers, subscription periods and how they are written, purchase options (two are equal when their keys are, whatever their values), payments and offers.

## The SwiftUI views

`_StoreKit_SwiftUI` (`userland/_StoreKit_SwiftUI`) is built on that:

- Product tasks go from loading to failure. A subscription's status task gives an empty list, and an entitlement task gives no transaction.
- Product, store and subscription views show their loading look, then say that the store is unavailable. A placeholder icon and the app's own marketing content still show.
- Offer codes, refunds, managing subscriptions and merchandising end at once with the error or as cancelled, and their binding goes back to false. No sheet ever opens.
- Of the store's extra buttons only cancellation, the app's own sign-in and its policies can show.
- Modifiers that describe a purchase's options are kept but have nothing to act on.

## Tests

`storekit-test`, `storekit-swift-test` and `storekit-swiftui-test` run the same on macOS and on Finch. `storekit-nostore-test` and `storekit-swiftui-nostore-test` are Finch's only: they try every way of buying, restoring and proving a purchase, and check that each fails.

On macOS a test that could reach a store or an account must first prove that it's sealed (`userland/tests/sealed.h`, also used by the GameKit and MetricKit tests). It gives up the network and nearly all services, then checks that a connection is refused and that the store's, account's and Game Center's services can't be looked up. If any of that fails, it stops before its first call.

## Open

- `StoreDownloaderExtension` and `SKDownloaderExtension` need BackgroundAssets, which Finch doesn't have.
- The texts are in English, except the names of subscription periods' units.
