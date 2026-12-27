/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* Apple's font names and the fonts Finch ships in their place: the table
 * CoreText and CoreGraphics resolve names with (userland/fonts/FinchFonts.h). */
#import "UIFoundationInternal.h"
#include "fonts/FinchFonts.h"

NSString *
UIFFontAlias(NSString *name)
{
    const char *alias = name ? finch_font_alias(name.UTF8String) : NULL;
    return alias ? [NSString stringWithUTF8String:alias] : nil;
}

NSString *
UIFAppleFontName(NSString *finchName)
{
    const char *apple = finchName ? finch_font_apple_name(finchName.UTF8String) : NULL;
    return apple ? [NSString stringWithUTF8String:apple] : nil;
}

BOOL
UIFTextStyleForUsage(NSString *usage, CGFloat *size, CGFloat *weight, BOOL *italic)
{
    struct FinchTextStyle s;
    if (![usage isKindOfClass:[NSString class]] || !finch_text_style_for_usage(usage.UTF8String, &s))
        return NO;
    *size = s.size;
    *weight = s.weight;
    *italic = s.italic;
    return YES;
}

NSString *
UIFSystemFontName(NSString *design, CGFloat weight, BOOL italic)
{
    const char *kind = [design isEqual:NSFontDescriptorSystemDesignRounded] ? "Rounded"
                     : [design isEqual:NSFontDescriptorSystemDesignMonospaced] ? "Mono"
                     : [design isEqual:NSFontDescriptorSystemDesignSerif] ? "Serif" : "";
    return [NSString stringWithUTF8String:finch_system_font_name(kind, weight, italic).c_str()];
}
