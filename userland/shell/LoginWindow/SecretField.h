/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* The login window's password field (SecretField.m). */
#import <Cocoa/Cocoa.h>

enum { kSecretMax = 1024 };

@interface SecretField : NSView
@property (nonatomic, copy) NSString *label;       /* for accessibility */
@property (nonatomic, copy) NSString *placeholder; /* shown until something is typed */
@property (nonatomic) BOOL enabled;
@property (nonatomic, copy) void (^entered)(void);
@property (nonatomic, copy) void (^changed)(void);
@property (nonatomic, copy) void (^moved)(NSInteger by);       /* the up and down arrows */
@property (nonatomic, copy) void (^capsLockChanged)(BOOL on);
/* The password, as UTF-8 that ends with a zero, until -clear. */
- (const char *)bytes;
- (BOOL)isEmpty;
- (BOOL)isSameAs:(SecretField *)other;
- (NSUInteger)characters;
- (void)clear;
@end
