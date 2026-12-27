/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* The Apple events every app handles (FinchAppleEvents.m), and what NSApplication does for them. */
#import <AppKit/AppKit.h>

typedef NS_ENUM(NSInteger, FinchOpenResult) {
    FinchOpenDone,
    FinchOpenFailed,
    FinchOpenUnhandled,
    FinchOpenReplies, /* the delegate says how it went later (replyToOpenOrPrint:) */
};

@interface NSApplication (FinchAppleEvents)
- (void)_finchInstallAppleEventHandlers;
- (BOOL)_finchHandleLaunchEvents; /* YES: there was something to open */
- (void)_finchAnswerQuit:(BOOL)quits;
@end

@interface NSApplication (FinchOpening) /* NSApplication.m */
- (FinchOpenResult)_finchOpenURLs:(NSArray<NSURL *> *)urls;
- (void)_finchOpenUntitled;
@end
