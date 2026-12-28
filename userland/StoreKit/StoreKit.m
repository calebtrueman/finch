/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * StoreKit. Finch has no App Store, so it answers as a Mac signed out of one with
 * payments not allowed: +canMakePayments is NO, product requests fail as offline
 * (SKErrorCloudServiceNetworkConnectionFailed), purchases fail with
 * SKErrorPaymentNotAllowed, and the payment queue holds no transactions. Payments,
 * products and their discounts work as values.
 */
#import <AppKit/AppKit.h>
#import <StoreKit/StoreKit.h>

static NSError *
sk_error(NSInteger code)
{
    return [NSError errorWithDomain:SKErrorDomain code:code
                           userInfo:@{NSLocalizedDescriptionKey : @"The App Store isn't available on this computer."}];
}

/* --- requests --- */

@implementation SKRequest {
    @protected
    __weak id<SKRequestDelegate> _delegate;
    BOOL _cancelled;
}
- (id<SKRequestDelegate>)delegate { return _delegate; }
- (void)setDelegate:(id<SKRequestDelegate>)delegate { _delegate = delegate; }
- (void)cancel { _cancelled = YES; }
- (void)start
{
    id<SKRequestDelegate> d = _delegate;
    dispatch_async(dispatch_get_main_queue(), ^{
      if (self->_cancelled)
          return;
      if ([d respondsToSelector:@selector(request:didFailWithError:)])
          [d request:self didFailWithError:sk_error(SKErrorCloudServiceNetworkConnectionFailed)];
    });
}
@end

@implementation SKProductsRequest {
    NSSet *_identifiers;
}
- (instancetype)initWithProductIdentifiers:(NSSet<NSString *> *)productIdentifiers
{
    if ((self = [super init]))
        _identifiers = [productIdentifiers copy];
    return self;
}
- (id<SKProductsRequestDelegate>)delegate { return (id<SKProductsRequestDelegate>)_delegate; }
- (void)setDelegate:(id<SKProductsRequestDelegate>)delegate { _delegate = delegate; }
@end

@implementation SKReceiptRefreshRequest {
    NSDictionary *_finchProperties;
}
- (instancetype)initWithReceiptProperties:(NSDictionary<NSString *, id> *)properties
{
    if ((self = [super init]))
        _finchProperties = [properties copy];
    return self;
}
- (NSDictionary *)receiptProperties { return _finchProperties; }
@end

/* --- what a store would send: Finch never has any, and an empty one says what macOS's does --- */

@implementation SKProductsResponse
- (NSArray<SKProduct *> *)products { return nil; }
- (NSArray<NSString *> *)invalidProductIdentifiers { return nil; }
@end

@implementation SKProduct
- (NSString *)localizedDescription { return nil; }
- (NSString *)localizedTitle { return nil; }
- (NSDecimalNumber *)price { return nil; }
- (NSLocale *)priceLocale { return nil; }
- (NSString *)productIdentifier { return nil; }
- (BOOL)isDownloadable { return NO; }
- (BOOL)downloadable { return NO; }
- (BOOL)isFamilyShareable { return NO; }
- (NSArray<NSNumber *> *)contentLengths { return nil; }
- (NSArray<NSNumber *> *)downloadContentLengths { return nil; }
- (NSString *)contentVersion { return nil; }
- (NSString *)downloadContentVersion { return nil; }
- (SKProductSubscriptionPeriod *)subscriptionPeriod { return nil; }
- (SKProductDiscount *)introductoryPrice { return nil; }
- (NSString *)subscriptionGroupIdentifier { return nil; }
- (NSArray<SKProductDiscount *> *)discounts { return nil; }
@end

@implementation SKProductSubscriptionPeriod
- (NSUInteger)numberOfUnits { return 0; }
- (SKProductPeriodUnit)unit { return SKProductPeriodUnitDay; }
@end

@implementation SKProductDiscount
- (NSDecimalNumber *)price { return nil; }
- (NSLocale *)priceLocale { return nil; }
- (NSString *)identifier { return nil; }
- (SKProductSubscriptionPeriod *)subscriptionPeriod { return nil; }
- (NSUInteger)numberOfPeriods { return 0; }
- (SKProductDiscountPaymentMode)paymentMode { return SKProductDiscountPaymentModePayAsYouGo; }
- (SKProductDiscountType)type { return SKProductDiscountTypeIntroductory; }
@end

@implementation SKPaymentDiscount {
    NSString *_identifier, *_keyIdentifier, *_signature;
    NSUUID *_nonce;
    NSNumber *_timestamp;
}
- (instancetype)initWithIdentifier:(NSString *)identifier keyIdentifier:(NSString *)keyIdentifier nonce:(NSUUID *)nonce
                         signature:(NSString *)signature timestamp:(NSNumber *)timestamp
{
    if (!identifier || !keyIdentifier || !nonce || !signature || !timestamp) {
        NSLog(@"Found nil parameter when creating SKPaymentDiscount");
        return nil;
    }
    if ((self = [super init])) {
        _identifier = [identifier copy];
        _keyIdentifier = [keyIdentifier copy];
        _nonce = nonce;
        _signature = [signature copy];
        _timestamp = timestamp;
    }
    return self;
}
- (NSString *)identifier { return _identifier; }
- (NSString *)keyIdentifier { return _keyIdentifier; }
- (NSUUID *)nonce { return _nonce; }
- (NSString *)signature { return _signature; }
- (NSNumber *)timestamp { return _timestamp; }
@end

@implementation SKPayment {
    @protected
    NSString *_productIdentifier, *_applicationUsername;
    NSData *_requestData;
    NSInteger _quantity;
    BOOL _simulatesAskToBuyInSandbox;
    SKPaymentDiscount *_paymentDiscount;
}

- (instancetype)init
{
    if ((self = [super init]))
        _quantity = 1;
    return self;
}

+ (instancetype)paymentWithProduct:(SKProduct *)product
{
    SKPayment *p = [self new];
    p->_productIdentifier = [product.productIdentifier copy];
    return p;
}

- (NSString *)productIdentifier { return _productIdentifier; }
- (NSData *)requestData { return _requestData; }
- (NSInteger)quantity { return _quantity; }
- (NSString *)applicationUsername { return _applicationUsername; }
- (BOOL)simulatesAskToBuyInSandbox { return _simulatesAskToBuyInSandbox; }
- (SKPaymentDiscount *)paymentDiscount { return _paymentDiscount; }

- (id)_as:(Class)class
{
    SKPayment *p = [class new];
    p->_productIdentifier = _productIdentifier;
    p->_requestData = _requestData;
    p->_quantity = _quantity;
    p->_applicationUsername = _applicationUsername;
    p->_simulatesAskToBuyInSandbox = _simulatesAskToBuyInSandbox;
    p->_paymentDiscount = _paymentDiscount;
    return p;
}
- (id)copyWithZone:(NSZone *)zone { return [self _as:SKPayment.class]; }
- (id)mutableCopyWithZone:(NSZone *)zone { return [self _as:SKMutablePayment.class]; }

static BOOL
same(id a, id b)
{
    return a == b || [a isEqual:b];
}

- (BOOL)isEqual:(id)object
{
    if (object == self) return YES;
    if (![object isKindOfClass:self.class]) return NO; /* (one way only, as on macOS) */
    SKPayment *p = object;
    return same(_productIdentifier, p->_productIdentifier) && same(_requestData, p->_requestData) && _quantity == p->_quantity &&
           same(_applicationUsername, p->_applicationUsername) && _simulatesAskToBuyInSandbox == p->_simulatesAskToBuyInSandbox;
}
- (NSUInteger)hash { return _productIdentifier.hash ^ _requestData.hash ^ (NSUInteger)_quantity ^ _applicationUsername.hash; }

@end

@implementation SKMutablePayment
- (void)setProductIdentifier:(NSString *)v { _productIdentifier = [v copy]; }
- (void)setRequestData:(NSData *)v { _requestData = [v copy]; }
- (void)setQuantity:(NSInteger)v { _quantity = v; }
- (void)setApplicationUsername:(NSString *)v { _applicationUsername = [v copy]; }
- (void)setSimulatesAskToBuyInSandbox:(BOOL)v { _simulatesAskToBuyInSandbox = v; }
- (void)setPaymentDiscount:(SKPaymentDiscount *)v { _paymentDiscount = v; }
@end

@implementation SKPaymentTransaction {
    SKPayment *_payment;
    NSError *_error;
    NSDate *_date;
}

/* The only kind there is: a purchase that didn't happen. */
+ (instancetype)_finchFailedTransactionFor:(SKPayment *)payment
{
    SKPaymentTransaction *t = [self new];
    t->_payment = payment;
    t->_error = sk_error(SKErrorPaymentNotAllowed);
    t->_date = [NSDate date];
    return t;
}

- (SKPayment *)payment { return _payment; }
- (NSError *)error { return _error; }
- (SKPaymentTransactionState)transactionState { return _error ? SKPaymentTransactionStateFailed : SKPaymentTransactionStatePurchasing; }
- (NSString *)transactionIdentifier { return nil; }
- (NSDate *)transactionDate { return _date; }
- (SKPaymentTransaction *)originalTransaction { return nil; }
- (NSArray<SKDownload *> *)downloads { return @[]; }
@end

@implementation SKDownload
- (SKDownloadState)state { return SKDownloadStateWaiting; }
- (SKDownloadState)downloadState { return self.state; }
- (NSNumber *)contentLength { return nil; }
- (long long)expectedContentLength { return 0; }
- (NSString *)contentIdentifier { return nil; }
- (NSURL *)contentURL { return nil; }
- (NSString *)contentVersion { return nil; }
- (NSError *)error { return nil; }
- (float)progress { return 0; }
- (NSTimeInterval)timeRemaining { return SKDownloadTimeRemainingUnknown; }
- (SKPaymentTransaction *)transaction { return nil; }
+ (NSURL *)contentURLForProductID:(NSString *)productID { return nil; }
+ (void)deleteContentForProductID:(NSString *)productID {}
@end

/* --- the payment queue --- */

@implementation SKPaymentQueue {
    NSHashTable *_observers;
    __weak id<SKPaymentQueueDelegate> _delegate;
    NSMutableArray<SKPaymentTransaction *> *_transactions;
}

+ (BOOL)canMakePayments { return NO; }

+ (instancetype)defaultQueue
{
    static SKPaymentQueue *queue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ queue = [[SKPaymentQueue alloc] init]; });
    return queue;
}

- (instancetype)init
{
    if ((self = [super init])) {
        _observers = [NSHashTable weakObjectsHashTable];
        _transactions = [NSMutableArray array];
    }
    return self;
}

- (id<SKPaymentQueueDelegate>)delegate { return _delegate; }
- (void)setDelegate:(id<SKPaymentQueueDelegate>)delegate { _delegate = delegate; }
- (SKStorefront *)storefront { return nil; }
- (NSArray<SKPaymentTransaction *> *)transactions { return [_transactions copy]; }
- (NSArray *)transactionObservers { return _observers.allObjects; }
- (void)addTransactionObserver:(id<SKPaymentTransactionObserver>)observer { [_observers addObject:observer]; }
- (void)removeTransactionObserver:(id<SKPaymentTransactionObserver>)observer { [_observers removeObject:observer]; }

/* A purchase fails: purchases aren't allowed. */
- (void)addPayment:(SKPayment *)payment
{
    SKPaymentTransaction *t = [SKPaymentTransaction _finchFailedTransactionFor:payment];
    [_transactions addObject:t];
    NSArray *observers = _observers.allObjects;
    dispatch_async(dispatch_get_main_queue(), ^{
      for (id<SKPaymentTransactionObserver> o in observers)
          [o paymentQueue:self updatedTransactions:@[ t ]];
    });
}

- (void)finishTransaction:(SKPaymentTransaction *)transaction
{
    [_transactions removeObject:transaction];
    NSArray *observers = _observers.allObjects;
    dispatch_async(dispatch_get_main_queue(), ^{
      for (id<SKPaymentTransactionObserver> o in observers)
          if ([o respondsToSelector:@selector(paymentQueue:removedTransactions:)])
              [o paymentQueue:self removedTransactions:@[ transaction ]];
    });
}

- (void)restoreCompletedTransactions { [self restoreCompletedTransactionsWithApplicationUsername:nil]; }

- (void)restoreCompletedTransactionsWithApplicationUsername:(NSString *)username
{
    NSArray *observers = _observers.allObjects;
    dispatch_async(dispatch_get_main_queue(), ^{
      for (id<SKPaymentTransactionObserver> o in observers)
          if ([o respondsToSelector:@selector(paymentQueue:restoreCompletedTransactionsFailedWithError:)])
              [o paymentQueue:self restoreCompletedTransactionsFailedWithError:sk_error(SKErrorCloudServiceNetworkConnectionFailed)];
    });
}

- (void)startDownloads:(NSArray<SKDownload *> *)downloads {}
- (void)pauseDownloads:(NSArray<SKDownload *> *)downloads {}
- (void)resumeDownloads:(NSArray<SKDownload *> *)downloads {}
- (void)cancelDownloads:(NSArray<SKDownload *> *)downloads {}
- (void)presentCodeRedemptionSheet {}
- (void)showPriceConsentIfNeeded {}

@end

@implementation SKStorefront
- (NSString *)countryCode { return nil; }
- (NSString *)identifier { return nil; }
@end

/* Review requests: there's no store to review in. */
@implementation SKStoreReviewController
+ (void)requestReview {}
@end

/* --- the rest of the store, which nobody is signed in to --- */

@implementation SKProductStorePromotionController
+ (instancetype)defaultController
{
    static SKProductStorePromotionController *controller;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ controller = [self new]; });
    return controller;
}

static void
off_main(void (^work)(void))
{
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), work);
}

- (void)fetchStorePromotionVisibilityForProduct:(SKProduct *)product
                              completionHandler:(void (^)(SKProductStorePromotionVisibility, NSError *))handler
{
    if (handler) off_main(^{ handler(SKProductStorePromotionVisibilityDefault, sk_error(SKErrorCloudServiceNetworkConnectionFailed)); });
}
- (void)updateStorePromotionVisibility:(SKProductStorePromotionVisibility)visibility forProduct:(SKProduct *)product
                     completionHandler:(void (^)(NSError *))handler
{
    if (handler) off_main(^{ handler(sk_error(SKErrorCloudServiceNetworkConnectionFailed)); });
}
- (void)fetchStorePromotionOrderWithCompletionHandler:(void (^)(NSArray<SKProduct *> *, NSError *))handler
{
    if (handler) off_main(^{ handler(@[], sk_error(SKErrorCloudServiceNetworkConnectionFailed)); });
}
- (void)updateStorePromotionOrder:(NSArray<SKProduct *> *)order completionHandler:(void (^)(NSError *))handler
{
    if (handler) off_main(^{ handler(sk_error(SKErrorCloudServiceNetworkConnectionFailed)); });
}
@end

/* Apple Music: no access, and asking for it changes nothing. */
@implementation SKCloudServiceController
static NSError *
no_access(void)
{
    return [NSError errorWithDomain:SKErrorDomain code:SKErrorCloudServicePermissionDenied
                           userInfo:@{NSLocalizedDescriptionKey : @"The requesting app does not have the necessary permissions"}];
}
+ (SKCloudServiceAuthorizationStatus)authorizationStatus { return SKCloudServiceAuthorizationStatusDenied; }
+ (void)requestAuthorization:(void (^)(SKCloudServiceAuthorizationStatus))handler
{
    if (handler) off_main(^{ handler(self.authorizationStatus); });
}
- (void)requestCapabilitiesWithCompletionHandler:(void (^)(SKCloudServiceCapability, NSError *))handler
{
    if (handler) dispatch_async(dispatch_get_main_queue(), ^{ handler(SKCloudServiceCapabilityNone, no_access()); });
}
static void
refuse(void (^handler)(NSString *, NSError *))
{
    if (handler) dispatch_async(dispatch_get_main_queue(), ^{ handler(nil, no_access()); });
}
- (void)requestStorefrontCountryCodeWithCompletionHandler:(void (^)(NSString *, NSError *))handler { refuse(handler); }
- (void)requestStorefrontIdentifierWithCompletionHandler:(void (^)(NSString *, NSError *))handler { refuse(handler); }
- (void)requestUserTokenForDeveloperToken:(NSString *)token completionHandler:(void (^)(NSString *, NSError *))handler { refuse(handler); }
- (void)requestPersonalizationTokenForClientToken:(NSString *)token withCompletionHandler:(void (^)(NSString *, NSError *))handler
{
    refuse(handler);
}
@end

/* No subscription to Apple Arcade is ever reported. */
@implementation SKArcadeService
+ (void)registerArcadeAppWithRandomFromLib:(NSData *)random randomFromLibLength:(uint32_t)length
                             resultHandler:(void (^)(NSData *, uint32_t, NSData *, uint32_t, NSError *))handler
{
    if (handler) off_main(^{ handler(nil, 0, nil, 0, sk_error(SKErrorCloudServiceNetworkConnectionFailed)); });
}
+ (void)arcadeSubscriptionStatusWithNonce:(uint64_t)nonce
                            resultHandler:(void (^)(NSData *, uint32_t, NSData *, uint32_t, NSError *))handler
{
    if (handler) off_main(^{ handler(nil, 0, nil, 0, sk_error(SKErrorCloudServiceNetworkConnectionFailed)); });
}
+ (void)repairArcadeApp {}
@end

/* A store page can't be fetched: the sheet says so, and closes. */
@implementation SKStoreProductViewController {
    __weak id<SKStoreProductViewControllerDelegate> _delegate;
}
- (id<SKStoreProductViewControllerDelegate>)delegate { return _delegate; }
- (void)setDelegate:(id<SKStoreProductViewControllerDelegate>)delegate { _delegate = delegate; }
- (void)loadView
{
    NSTextField *says = [NSTextField wrappingLabelWithString:sk_error(SKErrorUnknown).localizedDescription];
    NSButton *done = [NSButton buttonWithTitle:@"Done" target:self action:@selector(_finchDone:)];
    done.keyEquivalent = @"\r";
    NSStackView *stack = [NSStackView stackViewWithViews:@[ says, done ]];
    stack.orientation = NSUserInterfaceLayoutOrientationVertical;
    stack.spacing = 20;
    stack.edgeInsets = NSEdgeInsetsMake(20, 20, 20, 20);
    stack.frame = NSMakeRect(0, 0, 360, 120);
    self.view = stack;
}
- (void)_finchDone:(id)sender
{
    id<SKStoreProductViewControllerDelegate> delegate = _delegate;
    if ([delegate respondsToSelector:@selector(productViewControllerDidFinish:)])
        [delegate productViewControllerDidFinish:self];
    else
        [self dismissController:sender];
}
- (void)loadProductWithParameters:(NSDictionary<NSString *, id> *)parameters completionBlock:(void (^)(BOOL, NSError *))block
{
    if (block) dispatch_async(dispatch_get_main_queue(), ^{ block(NO, sk_error(SKErrorStoreProductNotAvailable)); });
}
@end

/* The status that says the receipt is no good. (macOS fetches another; Finch has none to fetch.) */
void
SKTerminateForInvalidReceipt(void)
{
    exit(173);
}
