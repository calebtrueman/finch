/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * StoreKit's objects as values: payments, offers, errors, and what empty products and transactions
 * say. Nothing here asks the App Store. On macOS the test first gives up the network and nearly
 * every service for itself, and does nothing if it can't.
 */
#import <AppKit/AppKit.h>
#import <StoreKit/StoreKit.h>
#include <dlfcn.h>
#include <objc/runtime.h>
#include <sandbox.h>
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
#pragma clang diagnostic ignored "-Wnonnull"

/* A product with a name, which only the store can make otherwise. */
@interface Thing : SKProduct
@property (copy) NSString *name;
@end
@implementation Thing
- (NSString *)productIdentifier { return self.name; }
@end

static SKPayment *pay(Class class, NSString *name)
{
	Thing *thing = [Thing new];
	thing.name = name;
	return [class paymentWithProduct:thing];
}
#define T(x) \
	@try { \
		printf("%s: %s\n", #x, [[[NSString stringWithFormat:@"%@", (x)] stringByReplacingOccurrencesOfString:@"\n" withString:@" "] UTF8String]); \
	} @catch (NSException *e) { printf("%s: raises %s\n", #x, e.name.UTF8String); }

int main(void)
{
	setvbuf(stdout, NULL, _IONBF, 0);
	Dl_info info;
	dladdr((__bridge void *)SKPayment.class, &info);
	fprintf(stderr, "StoreKit from %s\n", info.dli_fname);
	char *why = NULL;
	if (!strncmp(info.dli_fname, "/System/", 8) && !access("/System/Library/PrivateFrameworks/SignpostMetrics.framework", F_OK) &&
		sandbox_init("(version 1)(allow default)(deny network*)(deny mach-lookup)(allow mach-lookup (global-name \"com.apple.logd\") (global-name \"com.apple.system.logger\") (global-name \"com.apple.cfprefsd.agent\") (global-name \"com.apple.cfprefsd.daemon\"))(deny file-write* (subpath \"/Users\"))", 0, &why) != 0) { printf("not sealed: %s\n", why); return 1; }
	@autoreleasepool {
	for(int i=-1;i<22;i++){NSError*e=[NSError errorWithDomain:SKErrorDomain code:i userInfo:nil];printf("%d %s | %s | %s\n",i,e.localizedDescription.UTF8String,e.localizedFailureReason.UTF8String,e.localizedRecoverySuggestion.UTF8String);}
SKProduct*p=[SKProduct new];
	T(p.productIdentifier);
	T(p.localizedTitle);
	T(p.localizedDescription);
	T(p.price);
	T(p.priceLocale.localeIdentifier);
	T(p.contentVersion);
	T(p.downloadContentVersion);
	T(p.contentLengths);
	T(p.downloadContentLengths);
	T(p.discounts);
	T(p.subscriptionPeriod);
	T(p.introductoryPrice);
	T(p.subscriptionGroupIdentifier);
	T(@(p.isDownloadable));
	T(@(p.isFamilyShareable));
SKProductDiscount*d=[SKProductDiscount new];
	T(d.price);
	T(d.priceLocale.localeIdentifier);
	T(d.identifier);
	T(d.subscriptionPeriod);
	T(@(d.numberOfPeriods));
	T(@(d.paymentMode));
	T(@(d.type));
SKProductSubscriptionPeriod*q=[SKProductSubscriptionPeriod new];
	T(@(q.numberOfUnits));
	T(@(q.unit));
SKPayment*a=pay([SKPayment class],@"x");
T(a.productIdentifier);
	T(@(a.quantity));
	T(a.requestData);
	T(a.applicationUsername);
	T(a.paymentDiscount);
	T(@(a.simulatesAskToBuyInSandbox));
T(@([a isEqual:pay([SKPayment class],@"x")]));
	T(@(a.hash==pay([SKPayment class],@"x").hash));
	T(@([a copy]==a));
	T([[a copy] class]);
	T([[a mutableCopy] class]);
SKMutablePayment*m=[a mutableCopy];
	T(@([m isEqual:a]));
	T(@([a isEqual:m]));m.quantity=0;
	T(@(m.quantity));m.quantity=5;
	T(@(m.quantity));
	T(@([m isEqual:a]));m.applicationUsername=@"u";m.requestData=[NSData dataWithBytes:"ab" length:2];m.simulatesAskToBuyInSandbox=YES;
	T([[m copy] class]);
	T([[m copy] applicationUsername]);
	T(@([[m copy] quantity]));
	T(@([[m copy] simulatesAskToBuyInSandbox]));m.productIdentifier=nil;
	T(m.productIdentifier);
T([SKPayment paymentWithProduct:p].productIdentifier);
	T([SKPayment new].productIdentifier);
	T(@([SKPayment new].quantity));
	T([SKMutablePayment new].productIdentifier);
	T(@([SKMutablePayment new].quantity));
	T([pay([SKMutablePayment class],@"z") class]);
SKPaymentDiscount*k=[[SKPaymentDiscount alloc]initWithIdentifier:@"i" keyIdentifier:@"k" nonce:[[NSUUID alloc]initWithUUIDString:@"70B89F27-1634-3580-A695-57CDB41D7743"] signature:@"s" timestamp:@5];
	T(k.identifier);
	T(k.nonce);
	T(k.timestamp);m.paymentDiscount=k;
	T(@(m.paymentDiscount==k));
	T(m.paymentDiscount.signature);
	T(@([m.paymentDiscount isEqual:k]));
T([[SKPaymentDiscount alloc]initWithIdentifier:nil keyIdentifier:nil nonce:nil signature:nil timestamp:nil]);
SKPaymentTransaction*t=[SKPaymentTransaction new];
	T(t.payment);
	T(t.error);
	T(@(t.transactionState));
	T(t.transactionDate);
	T(t.transactionIdentifier);
	T(t.originalTransaction);
	T(t.downloads);
SKDownload*o=[SKDownload new];
	T(@(o.state));
	T(o.contentLength);
	T(@(o.expectedContentLength));
	T(o.contentIdentifier);
	T(o.contentURL);
	T(o.contentVersion);
	T(o.error);
	T(@(o.progress));
	T(@(o.timeRemaining));
	T(o.transaction);
SKProductsResponse*r=[SKProductsResponse new];
	T(r.products);
	T(r.invalidProductIdentifiers);
SKStorefront*s=[SKStorefront new];
	T(s.countryCode);
	T(s.identifier);
SKReceiptRefreshRequest*z=[[SKReceiptRefreshRequest alloc]initWithReceiptProperties:nil];
	T(z.receiptProperties);z=[[SKReceiptRefreshRequest alloc]initWithReceiptProperties:@{SKReceiptPropertyIsExpired:@1}];
	T(z.receiptProperties);
T([SKRequest new].delegate);
T(@([SKCloudServiceController authorizationStatus]));
	T(@([SKProductStorePromotionController defaultController]==[SKProductStorePromotionController defaultController]));
for(Class c in @[SKProduct.class,SKPayment.class,SKMutablePayment.class,SKPaymentTransaction.class,SKPaymentDiscount.class,SKProductDiscount.class,SKProductSubscriptionPeriod.class,SKStorefront.class,SKProductsResponse.class,SKDownload.class])printf("%s < %s copying %d coding %d secure %d\n",class_getName(c),class_getName([c superclass]),[c conformsToProtocol:@protocol(NSCopying)],[c conformsToProtocol:@protocol(NSCoding)],[c conformsToProtocol:@protocol(NSSecureCoding)]);
	SKPaymentQueue *queue = SKPaymentQueue.defaultQueue;
	T(@(queue == SKPaymentQueue.defaultQueue));
	T(queue.transactions);
	T(@(queue.transactionObservers.count));
	}
	return 0;
}
