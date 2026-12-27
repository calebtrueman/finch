/* SPDX-License-Identifier: MIT OR Apache-2.0
 * SafariServices: the objects an extension gets from Safari, as names; what's refused; and
 * that nothing answers outside an extension. Safari and its helper aren't asked anything:
 * the calls that would reach them (the state of an extension, reloading a content blocker)
 * are only made with arguments that are refused before that. */
#import <AppKit/AppKit.h>
#import <SafariServices/SafariServices.h>
#include <dlfcn.h>
#include <objc/message.h>
#include <objc/runtime.h>

@interface NSObject (Private)
- (instancetype)_initWithUUID:(NSUUID *)uuid;
- (NSUUID *)_uuid;
- (instancetype)initWithEnabledState:(BOOL)enabled;
- (void)setUrl:(NSURL *)url;
- (void)setTitle:(NSString *)title;
- (void)setUsesPrivateBrowsing:(BOOL)value;
- (void)setActive:(BOOL)value;
@end

static int answers;
#define TRY(e) @try { e; printf("%s: done\n", #e); } @catch (NSException *x) { printf("%s raises %s: %s\n", #e, x.name.UTF8String, x.reason.UTF8String); }

static NSString *keys(NSData *data)
{
	NSDictionary *d = [NSPropertyListSerialization propertyListWithData:data options:0 format:NULL error:NULL];
	NSMutableArray *all = [NSMutableArray new];
	for (id o in d[@"$objects"])
		[all addObject:[o isKindOfClass:NSDictionary.class] ? [[[o allKeys] sortedArrayUsingSelector:@selector(compare:)] componentsJoinedByString:@" "] : [o isKindOfClass:NSData.class] ? @"data" : [o description]];
	return [all componentsJoinedByString:@"; "];
}

static id again(id object)
{
	NSError *error;
	NSData *data = [NSKeyedArchiver archivedDataWithRootObject:object requiringSecureCoding:YES error:&error];
	printf("  archived: %s\n", data ? keys(data).UTF8String : error.localizedDescription.UTF8String);
	return data ? [NSKeyedUnarchiver unarchivedObjectOfClass:[object class] fromData:data error:&error] : nil;
}

static void test_named(void)
{
	NSUUID *u = [[NSUUID alloc] initWithUUIDString:@"01234567-0000-0000-0000-000000000001"], *v = [[NSUUID alloc] initWithUUIDString:@"01234567-0000-0000-0000-000000000002"];
	for (Class c in @[SFSafariWindow.class, SFSafariTab.class, SFSafariPage.class, SFSafariToolbarItem.class]) {
		id a = [[c alloc] _initWithUUID:u], b = [[c alloc] _initWithUUID:[u copy]], other = [[c alloc] _initWithUUID:v];
		id tab = [[(c == SFSafariTab.class ? SFSafariPage.class : SFSafariTab.class) alloc] _initWithUUID:u];
		id copy = [a copy], back = again(a);
		printf("%s: equal %d %d %d %d, hash %d, copy same %d equal %d, back %d %s\n", class_getName(c), [a isEqual:b], [a isEqual:other], [a isEqual:tab], [a isEqual:nil],
			[a hash] == u.hash, copy == a, [copy isEqual:a], [back isEqual:a], [back _uuid].UUIDString.UTF8String);
	}
}

static void test_states(void)
{
	for (Class c in @[SFContentBlockerState.class, SFSafariExtensionState.class])
		for (int on = 0; on < 2; on++) {
			SFContentBlockerState *s = [[c alloc] initWithEnabledState:on];
			printf("%s %d %d\n", class_getName(c), s.enabled, [again(s) isEnabled]);
		}
	SFSafariPageProperties *p = [SFSafariPageProperties new];
	printf("page: %d %d %d %d\n", p.url == nil, p.title == nil, p.usesPrivateBrowsing, p.active);
	again(p);
	p.url = [NSURL URLWithString:@"https://example.com/a"];
	p.title = @"Title";
	p.usesPrivateBrowsing = p.active = YES;
	p = again(p);
	printf("page: %s %s %d %d\n", p.url.absoluteString.UTF8String, p.title.UTF8String, p.usesPrivateBrowsing, p.active);
}

static void test_refused(void)
{
	NSString *none = nil;
	void (^no_block)(void) = nil;
	TRY([SFContentBlockerManager reloadContentBlockerWithIdentifier:none completionHandler:nil]);
	TRY([SFContentBlockerManager getStateOfContentBlockerWithIdentifier:none completionHandler:(id)no_block]);
	TRY([SFContentBlockerManager getStateOfContentBlockerWithIdentifier:@"org.finch.none" completionHandler:(id)no_block]);
	TRY([SFSafariExtensionManager getStateOfSafariExtensionWithIdentifier:none completionHandler:(id)no_block]);
	TRY([SFSafariExtensionManager getStateOfSafariExtensionWithIdentifier:@"org.finch.none" completionHandler:(id)no_block]);
	TRY([SFSafariApplication showPreferencesForExtensionWithIdentifier:none completionHandler:nil]);
	TRY([SFSafariApplication dispatchMessageWithName:@"m" toExtensionWithIdentifier:none userInfo:nil completionHandler:nil]);
	TRY([SFSafariApplication dispatchMessageWithName:none toExtensionWithIdentifier:@"org.finch.none" userInfo:nil completionHandler:nil]);
}

/* Without a request from Safari there's nobody to send these to. */
static void test_outside_an_extension(void)
{
	NSUUID *u = [NSUUID UUID];
	NSURL *url = [NSURL URLWithString:@"https://example.com/"];
	SFSafariWindow *w = [[SFSafariWindow alloc] _initWithUUID:u];
	SFSafariTab *t = [[SFSafariTab alloc] _initWithUUID:u];
	SFSafariPage *p = [[SFSafariPage alloc] _initWithUUID:u];
	SFSafariToolbarItem *i = [[SFSafariToolbarItem alloc] _initWithUUID:u];
	void (^answered)(id) = ^(id value) { (void)value, answers++; };
	[SFSafariApplication getActiveWindowWithCompletionHandler:answered];
	[SFSafariApplication getAllWindowsWithCompletionHandler:answered];
	[SFSafariApplication openWindowWithURL:url completionHandler:answered];
	[SFSafariApplication setToolbarItemsNeedUpdate];
	[SFSafariExtension getBaseURIWithCompletionHandler:answered];
	[w getActiveTabWithCompletionHandler:answered];
	[w getAllTabsWithCompletionHandler:answered];
	[w openTabWithURL:url makeActiveIfPossible:YES completionHandler:answered];
	[w getToolbarItemWithCompletionHandler:answered];
	[w close];
	[t getActivePageWithCompletionHandler:answered];
	[t getPagesWithCompletionHandler:answered];
	[t getContainingWindowWithCompletionHandler:answered];
	[t activateWithCompletionHandler:^{ answers++; }];
	[t navigateToURL:url];
	[t close];
	[p dispatchMessageToScriptWithName:@"m" userInfo:nil];
	[p reload];
	[p getPagePropertiesWithCompletionHandler:answered];
	[p getContainingTabWithCompletionHandler:answered];
	[p getScreenshotOfVisibleAreaWithCompletionHandler:answered];
	[i setEnabled:YES];
	[i setBadgeText:@"1"];
	[i setImage:nil];
	[i setLabel:@"l"];
	[i showPopover];
	usleep(200000);
	printf("answers: %d\n", answers);
	[SFSafariApplication getHostApplicationWithCompletionHandler:^(NSRunningApplication *app) {
		printf("host application: %s\n", app ? "some" : "nil");
	}];
}

int main(void)
{
	@autoreleasepool {
		Dl_info info;
		dladdr((__bridge void *)SFUniversalLink.class, &info);
		printf("%s\n", info.dli_fname);
		printf("%s %s %s\n", SFErrorDomain.UTF8String, SFExtensionMessageKey.UTF8String, SFExtensionProfileKey.UTF8String);
		printf("extension classes: %s %d %d\n", class_getName(class_getSuperclass(SFSafariExtensionViewController.class)),
			[SFSafariExtensionHandler conformsToProtocol:@protocol(NSExtensionRequestHandling)], [SFSafariExtensionHandler conformsToProtocol:@protocol(SFSafariExtensionHandling)]);
		/* This program doesn't have the entitlement a browser needs. */
		printf("link: %d %d\n", [[SFUniversalLink alloc] initWithWebpageURL:[NSURL URLWithString:@"https://example.com/"]] == nil,
			((id (*)(id, SEL))objc_msgSend)(SFUniversalLink.class, sel_registerName("new")) == nil);
		[[SFSafariExtensionViewController alloc] init];
		test_named();
		test_states();
		test_refused();
		test_outside_an_extension();
	}
	return 0;
}
