/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * What an extension sees of Safari's windows, tabs and pages. Each object is only the name
 * of something in Safari, so without one nothing can be asked of it.
 */
#import <SafariServices/SafariServices.h>

extern void SFFinchNoSafari(SEL selector);

#define NAMED_OBJECT(NAME)                                                                                  \
    {                                                                                                   \
        NSUUID *_uuid;                                                                                  \
    }                                                                                                   \
    -(instancetype)_initWithUUID : (NSUUID *)uuid {                                                     \
        if ((self = [super init])) _uuid = uuid;                                                        \
        return self;                                                                                    \
    }                                                                                                   \
    -(NSUUID *)_uuid { return _uuid; }                                                                  \
    +(BOOL)supportsSecureCoding { return YES; }                                                         \
    -(instancetype)initWithCoder : (NSCoder *)coder {                                                   \
        return [self _initWithUUID:[coder decodeObjectOfClass:NSUUID.class forKey:@"identifier"]];      \
    }                                                                                                   \
    -(void)encodeWithCoder : (NSCoder *)coder { [coder encodeObject:_uuid forKey:@"identifier"]; }      \
    -(id)copyWithZone : (NSZone *)zone { return self; }                                                 \
    -(NSUInteger)hash { return _uuid.hash; }                                                            \
    -(BOOL)isEqual : (id)other {                                                                        \
        return [other isKindOfClass:NAME.class] && [_uuid isEqual:[other _uuid]];        \
    }

@interface NSObject (SFFinchNamed)
- (NSUUID *)_uuid;
@end

@implementation SFSafariWindow
NAMED_OBJECT(SFSafariWindow)
- (void)getActiveTabWithCompletionHandler:(void (^)(SFSafariTab *))handler { SFFinchNoSafari(_cmd); }
- (void)getAllTabsWithCompletionHandler:(void (^)(NSArray<SFSafariTab *> *))handler { SFFinchNoSafari(_cmd); }
- (void)openTabWithURL:(NSURL *)url makeActiveIfPossible:(BOOL)active completionHandler:(void (^)(SFSafariTab *))handler {
    SFFinchNoSafari(_cmd);
}
- (void)getToolbarItemWithCompletionHandler:(void (^)(SFSafariToolbarItem *))handler { SFFinchNoSafari(_cmd); }
- (void)close { SFFinchNoSafari(_cmd); }
@end

@implementation SFSafariTab
NAMED_OBJECT(SFSafariTab)
- (void)getActivePageWithCompletionHandler:(void (^)(SFSafariPage *))handler { SFFinchNoSafari(_cmd); }
- (void)getPagesWithCompletionHandler:(void (^)(NSArray<SFSafariPage *> *))handler { SFFinchNoSafari(_cmd); }
- (void)getContainingWindowWithCompletionHandler:(void (^)(SFSafariWindow *))handler { SFFinchNoSafari(_cmd); }
- (void)activateWithCompletionHandler:(void (^)(void))handler { SFFinchNoSafari(_cmd); }
- (void)navigateToURL:(NSURL *)url { SFFinchNoSafari(_cmd); }
- (void)close { SFFinchNoSafari(_cmd); }
@end

@implementation SFSafariPage
NAMED_OBJECT(SFSafariPage)
- (void)dispatchMessageToScriptWithName:(NSString *)name userInfo:(NSDictionary<NSString *, id> *)info { SFFinchNoSafari(_cmd); }
- (void)reload { SFFinchNoSafari(_cmd); }
- (void)getPagePropertiesWithCompletionHandler:(void (^)(SFSafariPageProperties *))handler { SFFinchNoSafari(_cmd); }
- (void)getContainingTabWithCompletionHandler:(void (^)(SFSafariTab *))handler { SFFinchNoSafari(_cmd); }
- (void)getScreenshotOfVisibleAreaWithCompletionHandler:(void (^)(NSImage *))handler { SFFinchNoSafari(_cmd); }
@end

@implementation SFSafariToolbarItem
NAMED_OBJECT(SFSafariToolbarItem)
- (void)setEnabled:(BOOL)enabled withBadgeText:(NSString *)text { SFFinchNoSafari(_cmd); }
- (void)setEnabled:(BOOL)enabled { SFFinchNoSafari(_cmd); }
- (void)setBadgeText:(NSString *)text { SFFinchNoSafari(_cmd); }
- (void)setImage:(NSImage *)image { SFFinchNoSafari(_cmd); }
- (void)setLabel:(NSString *)label { SFFinchNoSafari(_cmd); }
- (void)showPopover { SFFinchNoSafari(_cmd); }
@end

@interface SFSafariPageProperties ()
@property (nonatomic, nullable) NSURL *url;
@property (nonatomic, copy, nullable) NSString *title;
@property (nonatomic) BOOL usesPrivateBrowsing;
@property (nonatomic, getter=isActive) BOOL active;
@end

@implementation SFSafariPageProperties
+ (BOOL)supportsSecureCoding { return YES; }
- (instancetype)initWithCoder:(NSCoder *)coder {
    if (!(self = [super init])) return nil;
    _url = [coder decodeObjectOfClass:NSURL.class forKey:@"url"];
    _title = [[coder decodeObjectOfClass:NSString.class forKey:@"title"] copy];
    _usesPrivateBrowsing = [coder decodeBoolForKey:@"private"];
    _active = [coder decodeBoolForKey:@"active"];
    return self;
}
- (void)encodeWithCoder:(NSCoder *)coder {
    [coder encodeObject:_url forKey:@"url"];
    [coder encodeObject:_title forKey:@"title"];
    [coder encodeBool:_usesPrivateBrowsing forKey:@"private"];
    [coder encodeBool:_active forKey:@"active"];
}
@end
