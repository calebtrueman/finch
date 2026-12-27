/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Web links that open in an app. A browser asks for one before it loads a page, and gets
 * nil when no app claims the address (or the browser hasn't Apple's entitlement to ask).
 * Finch keeps no list of the domains that apps claim, so nil is always the answer.
 */
#import <SafariServices/SFUniversalLink.h>

@implementation SFUniversalLink
@synthesize webpageURL = _webpageURL, applicationURL = _applicationURL, enabled = _enabled;
+ (instancetype)new { return nil; }
- (instancetype)init { return nil; }
- (instancetype)initWithWebpageURL:(NSURL *)url { return nil; }
@end
