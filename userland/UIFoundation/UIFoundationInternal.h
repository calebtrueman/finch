/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * UIFoundation internals shared between its files.
 */
#ifndef UIFOUNDATION_INTERNAL_H
#define UIFOUNDATION_INTERNAL_H

#import <AppKit/AppKit.h>
#import <CoreText/CoreText.h>

#ifdef __cplusplus
#define UIF_HIDDEN extern "C" __attribute__((visibility("hidden")))
#else
#define UIF_HIDDEN __attribute__((visibility("hidden")))
#endif

/* The concrete classes: Apple's names, as apps see them in class names and
 * descriptions. NSFont and NSFontDescriptor instances are CTFont and
 * CTFontDescriptor objects (toll-free bridged, as on macOS). */
@interface UIFont : NSFont
@end
@interface NSCTFont : UIFont
@end
@interface UIFontDescriptor : NSFontDescriptor
@end
@interface NSCTFontDescriptor : UIFontDescriptor
@end

/* The PostScript name Finch ships in place of an Apple font name, or nil
 * (userland/fonts/FinchFonts.h). */
UIF_HIDDEN NSString *UIFFontAlias(NSString *name);
/* The other way: the Apple font name a shipped font stands in for, or nil. */
UIF_HIDDEN NSString *UIFAppleFontName(NSString *finchName);
/* The name that finds a font again: the Apple font's that it was asked for as, where that is not as tall. */
UIF_HIDDEN NSString *UIFFindingName(CTFontRef font);

/* The text style a UI usage names (with Short, Tall, Emphasized and Italic before its name), if it does. */
UIF_HIDDEN BOOL UIFTextStyleForUsage(NSString *usage, CGFloat *size, CGFloat *weight, BOOL *italic);
/* The name to make a system font by, in a design (nil: the plain one). */
UIF_HIDDEN NSString *UIFSystemFontName(NSString *design, CGFloat weight, BOOL italic);

/* AppKit's classes, found at run time: UIFoundation doesn't link AppKit
 * (AppKit links it). */
UIF_HIDDEN Class UIFClass(const char *name);
/* The current NSGraphicsContext's CGContext, or NULL. */
UIF_HIDDEN CGContextRef UIFCurrentCGContext(void);
/* Whether the current NSGraphicsContext is flipped. */
UIF_HIDDEN BOOL UIFCurrentContextIsFlipped(void);
/* A CGColor (not retained) for an NSColor (or a CGColor passed as one). */
UIF_HIDDEN CGColorRef UIFCGColor(id color);

/* The font NSFont uses for a descriptor with Apple's UI-usage attribute
 * (NSCTFontUIUsageAttribute), or nil. */
UIF_HIDDEN NSFont *UIFSystemFontForUsage(NSString *usage, CGFloat size);
/* The descriptor a system font reports (Apple's usage keys), or nil for
 * other fonts. */
UIF_HIDDEN NSFontDescriptor *UIFSystemFontDescriptor(NSFont *font);

extern NSString *const UIFUIUsageAttribute;     /* NSCTFontUIUsageAttribute */
extern NSString *const UIFSizeCategoryAttribute; /* NSCTFontSizeCategoryAttribute */

/* A family's font for an imported document (NSAttributedStringImport.m). */
UIF_HIDDEN NSFont *UIFImportFont(NSString *family, CGFloat size, BOOL bold, BOOL italic);

/* Word 97 (.doc) documents read and written (NSAttributedStringWordDoc.m). */
UIF_HIDDEN BOOL UIFIsWordDocument(NSData *data);
UIF_HIDDEN NSAttributedString *UIFReadWordDocument(NSData *data, NSDictionary **docAttrs);
UIF_HIDDEN NSData *UIFWriteWordDocument(NSAttributedString *as, NSRange range, NSDictionary *docAttrs);

/* The default font for text without one: Helvetica 12. */
UIF_HIDDEN NSFont *UIFDefaultFont(void);

#endif
