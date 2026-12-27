/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * NSTextEncapsulation, a frame drawn around a run of text, is CoreText's class,
 * which UIFoundation exports again (as on macOS). Here: the attribute's name,
 * and the setter SwiftUI's text uses. Finch's text drawing doesn't draw the
 * frame yet.
 */
#import "UIFoundationInternal.h"

__attribute__((visibility("default"))) NSString *const NSLanguageIdentifierAttributeName = @"NSLanguage";

@interface NSTextEncapsulation : NSObject
@property (nonatomic, copy) NSObject *color;
@end

@interface NSTextEncapsulation (UIFoundation)
- (void)setPlatformColor:(NSObject *)color;
@end

@implementation NSTextEncapsulation (UIFoundation)

- (void)setPlatformColor:(NSObject *)color { self.color = color; }

@end
