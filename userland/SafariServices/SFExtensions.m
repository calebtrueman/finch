/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Asking about Safari's extensions and content blockers from the app that contains them.
 * Finch has no Safari and doesn't host app extensions, so none is ever found: the error is
 * the one Apple's gives for an identifier that no installed extension has.
 */
#import <SafariServices/SafariServices.h>
#include <os/log.h>

/* The Swift overlay looks at these two to tell what it runs on. */
void *_SFSafariServicesAvailable;
NSInteger _SFSafariServicesVersion = 5; /* 13.0, the last one that has a number */

static void require(id value, NSString *name) {
    if (!value) [NSException raise:NSInvalidArgumentException format:@"%@ can not be nil", name];
}

/* The answers come later and on another queue, as if from Safari's helper. */
static void answer(void (^block)(NSError *error)) {
    if (!block) return;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), ^{
        block([NSError errorWithDomain:SFErrorDomain code:SFErrorNoExtensionFound userInfo:nil]);
    });
}

/* What an extension asks of the Safari it runs in. Apple's also just logs this, and never
 * calls the completion handler, in a process that isn't an extension of Safari's. */
void SFFinchNoSafari(SEL selector) {
    os_log_error(OS_LOG_DEFAULT, "SafariServices: %{public}s: this process isn't running as a Safari extension",
                 sel_getName(selector));
}

@interface SFContentBlockerState ()
@property (nonatomic, getter=isEnabled) BOOL enabled;
@end

@implementation SFContentBlockerState
- (instancetype)initWithEnabledState:(BOOL)enabled {
    if ((self = [super init])) _enabled = enabled;
    return self;
}
+ (BOOL)supportsSecureCoding { return YES; }
- (instancetype)initWithCoder:(NSCoder *)coder { return [self initWithEnabledState:[coder decodeBoolForKey:@"enabled"]]; }
- (void)encodeWithCoder:(NSCoder *)coder { [coder encodeBool:_enabled forKey:@"enabled"]; }
@end

@interface SFSafariExtensionState ()
@property (nonatomic, getter=isEnabled) BOOL enabled;
@end

@implementation SFSafariExtensionState
- (instancetype)initWithEnabledState:(BOOL)enabled {
    if ((self = [super init])) _enabled = enabled;
    return self;
}
+ (BOOL)supportsSecureCoding { return YES; }
- (instancetype)initWithCoder:(NSCoder *)coder { return [self initWithEnabledState:[coder decodeBoolForKey:@"enabled"]]; }
- (void)encodeWithCoder:(NSCoder *)coder { [coder encodeBool:_enabled forKey:@"enabled"]; }
@end

@implementation SFContentBlockerManager
+ (void)reloadContentBlockerWithIdentifier:(NSString *)identifier completionHandler:(void (^)(NSError *))handler {
    require(identifier, @"identifier");
    answer(handler);
}
+ (void)getStateOfContentBlockerWithIdentifier:(NSString *)identifier
                             completionHandler:(void (^)(SFContentBlockerState *, NSError *))handler {
    require(identifier, @"identifier");
    require(handler, @"completionHandler");
    answer(^(NSError *error) { handler(nil, error); });
}
@end

@implementation SFSafariExtensionManager
+ (void)getStateOfSafariExtensionWithIdentifier:(NSString *)identifier
                              completionHandler:(void (^)(SFSafariExtensionState *, NSError *))handler {
    require(identifier, @"identifier");
    require(handler, @"completionHandler");
    answer(^(NSError *error) { handler(nil, error); });
}
@end

@implementation SFSafariApplication
+ (void)getActiveWindowWithCompletionHandler:(void (^)(SFSafariWindow *))handler { SFFinchNoSafari(_cmd); }
+ (void)getAllWindowsWithCompletionHandler:(void (^)(NSArray<SFSafariWindow *> *))handler { SFFinchNoSafari(_cmd); }
+ (void)openWindowWithURL:(NSURL *)url completionHandler:(void (^)(SFSafariWindow *))handler { SFFinchNoSafari(_cmd); }
+ (void)setToolbarItemsNeedUpdate { SFFinchNoSafari(_cmd); }

+ (void)getHostApplicationWithCompletionHandler:(void (^)(NSRunningApplication *))handler {
    NSRunningApplication *none = nil;
    handler(none);
}

+ (void)showPreferencesForExtensionWithIdentifier:(NSString *)identifier completionHandler:(void (^)(NSError *))handler {
    require(identifier, @"identifier");
    answer(handler);
}

+ (void)dispatchMessageWithName:(NSString *)name toExtensionWithIdentifier:(NSString *)identifier
                       userInfo:(NSDictionary<NSString *, id> *)info completionHandler:(void (^)(NSError *))handler {
    require(identifier, @"identifier");
    require(name, @"messageName");
    answer(handler);
}
@end

@implementation SFSafariExtension
+ (void)getBaseURIWithCompletionHandler:(void (^)(NSURL *))handler { SFFinchNoSafari(_cmd); }
@end

@implementation SFSafariExtensionHandler
- (void)beginRequestWithExtensionContext:(NSExtensionContext *)context { SFFinchNoSafari(_cmd); }
@end

@implementation SFSafariExtensionViewController
- (void)dismissPopover {} /* Safari would be showing it */
@end
