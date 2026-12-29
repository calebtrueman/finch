/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * iTunes Timed Text (TTML with Apple's additions for vertical text and ruby), written from captions.
 *
 * A look that everything in an element has is said once, for the element: from runs of text to their caption, from
 * captions to the body (or, for alignment, to their region). Where the values differ, the most frequent is said for
 * the element, and the others where they are.
 */
#import "AVFClosedCaptions.h"

/* Times count frames, 24 in a second of the file's, of which 999 pass in 1000 seconds. */
enum { FramesPerSecond = 24, FrameNumerator = 2997, FrameDenominator = 125 };

static NSString *
time_of(CMTime t)
{
    __int128 n = (__int128)t.value * FrameNumerator, d = (__int128)t.timescale * FrameDenominator;
    int64_t frame = MAX((int64_t)(n / d), 0), s = frame / FramesPerSecond;
    return [NSString stringWithFormat:@"%02lld:%02lld:%02lld:%02lld", s / 3600, s / 60 % 60, s % 60, frame % FramesPerSecond];
}

static NSString *
escaped(NSString *s, BOOL attribute)
{
    NSMutableString *out = [NSMutableString string];
    for (NSUInteger i = 0; i < s.length; i++) {
        unichar c = [s characterAtIndex:i];
        if (c == '&')
            [out appendString:@"&amp;"];
        else if (c == '<')
            [out appendString:@"&lt;"];
        else if (c == '>')
            [out appendString:@"&gt;"];
        else if (c == '"')
            [out appendString:@"&quot;"];
        else if (attribute && c > 0x7e) {
            UTF32Char whole = c;
            if (CFStringIsSurrogateHighCharacter(c) && i + 1 < s.length)
                whole = CFStringGetLongCharacterForSurrogatePair(c, [s characterAtIndex:++i]);
            [out appendFormat:@"&#x%X;", whole];
        } else
            [out appendFormat:@"%C", c];
    }
    return out;
}

/* Text in an element: its lines are apart by <br/>. */
static NSString *
lines(NSString *text)
{
    text = [text stringByReplacingOccurrencesOfString:@"\r\n" withString:@"\n"];
    NSArray *parts = [text componentsSeparatedByCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"\n\r\u2028"]];
    NSMutableArray *safe = [NSMutableArray array];
    for (NSString *part in parts)
        [safe addObject:escaped(part, NO)];
    return [safe componentsJoinedByString:@"<br/>"];
}

static NSString *
color_name(CGColorRef color)
{
    static const struct { const char *name; uint32_t rgba; } names[] = {
        {"transparent", 0}, {"black", 0xff}, {"silver", 0xc0c0c0ff}, {"gray", 0x808080ff}, {"white", 0xffffffff}, {"red", 0xff0000ff}, {"purple", 0x800080ff},
        {"magenta", 0xff00ffff}, {"green", 0x008000ff}, {"lime", 0x00ff00ff}, {"olive", 0x808000ff}, {"yellow", 0xffff00ff}, {"navy", 0x000080ff},
        {"blue", 0x0000ffff}, {"teal", 0x008080ff}, {"aqua", 0x00ffffff},
    };
    const CGFloat *c = CGColorGetComponents(color);
    if (CGColorGetNumberOfComponents(color) != 4)
        return nil;
    uint32_t v = 0;
    for (int i = 0; i < 4; i++)
        v = v << 8 | (uint32_t)(MIN(MAX(c[i], 0), 1) * 255);
    for (size_t i = 0; i < sizeof names / sizeof *names; i++)
        if (names[i].rgba == v)
            return @(names[i].name);
    return [NSString stringWithFormat:@"rgba(%u,%u,%u,%u)", v >> 24, v >> 16 & 255, v >> 8 & 255, v & 255];
}

/* The attributes for looks, in the order they are written in. */
enum { RubyAlign, RubyKind, RubyPosition, Combine, Color, Slant, Weight, Align, Line, LookCount };
static NSString *const look_names[LookCount] = {
    @"ry:align", @"ry:kind", @"ry:position", @"vt:combine", @"tts:color", @"tts:fontStyle", @"tts:fontWeight", @"tts:textAlign", @"tts:textDecoration",
};
static NSString *const alignments[] = {@"start", @"end", @"center", @"left", @"right"};

/* An element: a run of text, a caption or the body. */
@interface AVFTimedElement : NSObject {
@public
    NSString *look[LookCount];
    NSString *content;                 /* of a run, or nil */
    NSRange range;                     /* and where it is */
    AVCaptionRuby *ruby;
    NSArray<AVFTimedElement *> *parts;
    AVCaption *caption;
}
@end
@implementation AVFTimedElement
@end

static NSString *
looks_of(AVFTimedElement *e)
{
    NSMutableString *out = [NSMutableString string];
    for (int i = 0; i < LookCount; i++)
        if (e->look[i])
            [out appendFormat:@" %@=\"%@\"", look_names[i], e->look[i]];
    return out;
}

/* What all of the parts say of a look: the most frequent, and no longer said by the parts that have it. Of values as
 * frequent it is the first in a dictionary of them, as on macOS. */
static NSString *
common(NSArray<AVFTimedElement *> *parts, int look)
{
    for (AVFTimedElement *part in parts)
        if (!part->look[look])
            return nil;
    CFMutableDictionaryRef said = CFDictionaryCreateMutable(NULL, 0, &kCFTypeDictionaryKeyCallBacks, NULL);
    for (AVFTimedElement *part in parts) {
        const void *key = (__bridge const void *)part->look[look];
        CFDictionarySetValue(said, key, (const void *)((uintptr_t)CFDictionaryGetValue(said, key) + 1));
    }
    CFIndex n = CFDictionaryGetCount(said);
    const void **values = calloc((size_t)(2 * n + 1), sizeof *values), **counts = values + n;
    CFDictionaryGetKeysAndValues(said, values, counts);
    NSString *most = nil; /* (kept: the dictionary goes last) */
    uintptr_t best = 0;
    for (CFIndex i = 0; i < n; i++)
        if ((uintptr_t)counts[i] > best)
            best = (uintptr_t)counts[i], most = (__bridge NSString *)values[i];
    free(values);
    for (AVFTimedElement *part in parts)
        if ([part->look[look] isEqualToString:most])
            part->look[look] = nil;
    CFRelease(said);
    return most;
}

static AVFTimedElement *
element_of(AVCaption *caption)
{
    AVFTimedElement *e = [AVFTimedElement new];
    NSMutableArray<AVFTimedElement *> *runs = [NSMutableArray array];
    NSString *text = caption.text;
    e->caption = caption;
    for (NSUInteger at = 0, end; at < text.length; at = end) {
        AVFTimedElement *run = [AVFTimedElement new];
        NSInteger i = (NSInteger)at;
        NSRange r;
        end = text.length;
        CGColorRef color = [caption textColorAtIndex:i range:&r];
        if (color)
            run->look[Color] = color_name(color);
        end = MIN(end, NSMaxRange(r));
        AVCaptionFontWeight weight = [caption fontWeightAtIndex:i range:&r];
        if (weight != AVCaptionFontWeightUnknown)
            run->look[Weight] = weight == AVCaptionFontWeightBold ? @"bold" : @"normal";
        end = MIN(end, NSMaxRange(r));
        AVCaptionFontStyle style = [caption fontStyleAtIndex:i range:&r];
        if (style != AVCaptionFontStyleUnknown)
            run->look[Slant] = style == AVCaptionFontStyleItalic ? @"italic" : @"normal";
        end = MIN(end, NSMaxRange(r));
        AVCaptionDecoration line = [caption decorationAtIndex:i range:&r];
        NSMutableArray *named = [NSMutableArray array];
        if (line & AVCaptionDecorationUnderline)
            [named addObject:@"underline"];
        if (line & AVCaptionDecorationLineThrough)
            [named addObject:@"lineThrough"];
        if (line & AVCaptionDecorationOverline)
            [named addObject:@"overline"];
        if (named.count)
            run->look[Line] = [named componentsJoinedByString:@" "];
        end = MIN(end, NSMaxRange(r));
        if ([caption textCombineAtIndex:i range:&r] == AVCaptionTextCombineAll) /* (a number of digits can't be said) */
            run->look[Combine] = @"all";
        end = MIN(end, NSMaxRange(r));
        AVCaptionRuby *ruby = [caption rubyAtIndex:i range:&r];
        end = MIN(end, NSMaxRange(r));
        if (ruby) {
            static NSString *const places[] = {@"start", @"center", @"spaceBetween", @"spaceAround"};
            run->look[RubyKind] = @"ruby";
            run->look[RubyAlign] = places[MIN((NSUInteger)ruby.alignment, 3u)];
            run->look[RubyPosition] = ruby.position == AVCaptionRubyPositionAfter ? @"after" : @"before";
        }
        run->ruby = ruby;
        run->range = NSMakeRange(at, end - at);
        AVFTimedElement *last = runs.lastObject;
        BOOL same = last && (last->ruby == ruby || [last->ruby isEqual:ruby]);
        for (int i = 0; i < LookCount && same; i++)
            same = last->look[i] == run->look[i] || [last->look[i] isEqualToString:run->look[i]];
        if (same)
            last->range.length += run->range.length;
        else
            [runs addObject:run];
    }
    for (AVFTimedElement *run in runs) {
        run->content = lines([text substringWithRange:run->range]);
        if (run->ruby)
            run->content = [NSString stringWithFormat:@"<span ry:kind=\"rb\">%@</span><span ry:kind=\"rt\">%@</span>", run->content, escaped(run->ruby.text, NO)];
    }
    for (int look = 0; look < LookCount && runs.count; look++)
        e->look[look] = common(runs, look);
    if (caption._finchAligned)
        e->look[Align] = alignments[MIN((NSUInteger)caption.textAlignment, 4u)];
    e->parts = runs;
    return e;
}

static NSString *
length_of(AVCaptionDimension d)
{
    if (d.units == AVCaptionUnitsTypeUnspecified)
        return @"100%";
    NSString *unit = d.units == AVCaptionUnitsTypeCells ? @"c" : @"%";
    return d.value == trunc(d.value) ? [NSString stringWithFormat:@"%lld%@", (int64_t)d.value, unit] : [NSString stringWithFormat:@"%f%@", d.value, unit];
}

/* What a region is said to be, by attribute. */
enum { RegionOrigin, RegionAlign, RegionWriting, RegionExtent, RegionCount };
static NSString *const region_names[RegionCount] = {@"tts:origin", @"tts:displayAlign", @"tts:writingMode", @"tts:extent"};

@interface AVFTimedChange : NSObject {
@public
    CMTime at;
    NSString *value;
}
@end
@implementation AVFTimedChange
@end

@interface AVFTimedRegion : NSObject {
@public
    NSString *name;
    NSString *first[RegionCount];
    NSMutableArray<AVFTimedChange *> *changes[RegionCount]; /* while the file plays */
    NSMutableArray<AVFTimedElement *> *captions;
    CMTime start, end;
    BOOL changed;
}
@end
@implementation AVFTimedRegion
@end

static void
describe(AVCaptionRegion *region, NSString *__strong said[RegionCount])
{
    AVFCaptionRegionSaid what = region._finchSaid;
    AVCaptionPoint origin = region.origin;
    AVCaptionSize size = region.size;
    static NSString *const places[] = {@"before", @"center", @"after"};
    if ((what & AVFCaptionRegionPreset) && [region.identifier isEqualToString:@"left"])
        origin.x.value = 15; /* (what macOS writes for it) */
    if (what & AVFCaptionRegionOrigin)
        said[RegionOrigin] = [NSString stringWithFormat:@"%@ %@", length_of(origin.x), length_of(origin.y)];
    if ((what & AVFCaptionRegionSize) && (size.width.units != AVCaptionUnitsTypeUnspecified || size.height.units != AVCaptionUnitsTypeUnspecified))
        said[RegionExtent] = [NSString stringWithFormat:@"%@ %@", length_of(size.width), length_of(size.height)];
    if (what & AVFCaptionRegionAlignment)
        said[RegionAlign] = places[MIN((NSUInteger)region.displayAlignment, 2u)];
    if (what & AVFCaptionRegionWritingMode)
        said[RegionWriting] = region.writingMode == AVCaptionRegionWritingModeTopToBottomAndRightToLeft ? @"tbrl" : @"lrtb";
}

static NSString *
region_element(AVFTimedRegion *r)
{
    NSMutableString *out = [NSMutableString stringWithString:@"      <region"], *changes = [NSMutableString string];
    for (int i = 0; i < RegionCount; i++)
        for (AVFTimedChange *change in r->changes[i])
            [changes appendFormat:@"        <set begin=\"%@\" %@=\"%@\"/>\n", time_of(CMTimeSubtract(change->at, r->start)), region_names[i], change->value];
    NSString *align = common(r->captions, Align);
    if (r->changed)
        [out appendFormat:@" begin=\"%@\" end=\"%@\"", time_of(r->start), time_of(r->end)];
    [out appendFormat:@" xml:id=\"%@\"", escaped(r->name, YES)];
    struct { NSString *name, *value; } all[] = {
        {region_names[RegionAlign], r->first[RegionAlign]}, {region_names[RegionExtent], r->first[RegionExtent]}, {region_names[RegionOrigin], r->first[RegionOrigin]},
        {look_names[Align], align}, {region_names[RegionWriting], r->first[RegionWriting]},
    };
    for (size_t i = 0; i < sizeof all / sizeof *all; i++)
        if (all[i].value)
            [out appendFormat:@" %@=\"%@\"", all[i].name, all[i].value];
    if (changes.length)
        [out appendFormat:@">\n%@      </region>\n", changes];
    else
        [out appendString:@"/>\n"];
    return out;
}

/* The regions captions are in, by name, or iTunes' own for none. extent: of what everything is in. */
static NSString *
regions_of(NSArray<AVFTimedElement *> *captions, NSString **extent)
{
    CFMutableDictionaryRef named = CFDictionaryCreateMutable(NULL, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    for (AVFTimedElement *e in captions) {
        AVCaptionRegion *region = e->caption.region;
        if (!region)
            continue;
        NSString *said[RegionCount] = {nil};
        describe(region, said);
        if (!region.identifier) {
            if (e == captions.firstObject)
                *extent = said[RegionExtent];
            continue;
        }
        AVFTimedRegion *r = (__bridge AVFTimedRegion *)CFDictionaryGetValue(named, (__bridge CFStringRef)region.identifier);
        CMTime start = e->caption.timeRange.start;
        if (!r) {
            r = [AVFTimedRegion new];
            r->name = region.identifier;
            r->captions = [NSMutableArray array];
            r->start = start;
            r->end = start;
            for (int i = 0; i < RegionCount; i++)
                r->first[i] = said[i], r->changes[i] = [NSMutableArray array];
            CFDictionarySetValue(named, (__bridge CFStringRef)r->name, (__bridge CFTypeRef)r);
        }
        for (int i = 0; i < RegionCount; i++) {
            if (!said[i])
                continue;
            r->changed |= CMTimeCompare(start, kCMTimeZero) > 0 && ![said[i] isEqualToString:r->changes[i].count ? r->changes[i].lastObject->value : r->first[i]];
            if (CMTimeCompare(start, i == RegionExtent ? r->start : kCMTimeZero) == 0) {
                r->first[i] = said[i];
                continue;
            }
            /* (of what is said for one time, the last counts) */
            if (r->changes[i].count && CMTimeCompare(r->changes[i].lastObject->at, start) == 0)
                [r->changes[i] removeLastObject];
            NSString *now = r->changes[i].count ? r->changes[i].lastObject->value : r->first[i];
            if ([said[i] isEqualToString:now])
                continue;
            AVFTimedChange *change = [AVFTimedChange new];
            change->at = start;
            change->value = said[i];
            [r->changes[i] addObject:change];
        }
        r->end = CMTimeMaximum(r->end, CMTimeRangeGetEnd(e->caption.timeRange));
        [r->captions addObject:e];
    }
    CFIndex n = CFDictionaryGetCount(named);
    NSMutableString *out = [NSMutableString string];
    if (n) {
        const void **all = calloc((size_t)n, sizeof *all);
        CFDictionaryGetKeysAndValues(named, NULL, all);
        for (CFIndex i = 0; i < n; i++)
            [out appendString:region_element((__bridge AVFTimedRegion *)all[i])];
        free(all);
    } else {
        [out appendString:@"      <region xml:id=\"top\" tts:displayAlign=\"before\" tts:extent=\"100% 15%\" tts:origin=\"0% 0%\" tts:textAlign=\"center\"/>\n"
                           "      <region xml:id=\"bottom\" tts:displayAlign=\"after\" tts:extent=\"100% 15%\" tts:origin=\"0% 85%\" tts:textAlign=\"center\"/>\n"
                           "      <region xml:id=\"right\" tts:extent=\"15% 100%\" tts:origin=\"85% 0%\" tts:textAlign=\"start\" tts:writingMode=\"tbrl\"/>\n"
                           "      <region xml:id=\"left\" tts:extent=\"15% 100%\" tts:origin=\"15% 0%\" tts:textAlign=\"start\" tts:writingMode=\"tbrl\"/>\n"];
    }
    CFRelease(named);
    return out;
}

NSString *
AVFTimedText(NSArray<AVCaption *> *given, NSString *language)
{
    AVFTimedElement *body = [AVFTimedElement new];
    NSMutableArray<AVFTimedElement *> *captions = [NSMutableArray array];
    given = [given filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(AVCaption *c, NSDictionary *bindings) {
                       (void)bindings;
                       return CMTimeCompare(c.timeRange.duration, kCMTimeZero) > 0 && CMTimeCompare(c.timeRange.start, kCMTimeZero) >= 0;
                   }]];
    if (!given.count)
        return @"\n";
    for (AVCaption *caption in given)
        if ((caption.region._finchSaid & AVFCaptionRegionOrigin) && caption.region.origin.x.units == AVCaptionUnitsTypeUnspecified)
            return nil; /* (a place that isn't one) */
    for (AVCaption *caption in given)
        [captions addObject:element_of(caption)];
    NSString *extent = nil, *regions = regions_of(captions, &extent);
    BOOL ruby = NO, vertical = [regions containsString:@"\"tbrl\""];
    for (AVFTimedElement *e in captions) {
        ruby |= e->look[RubyKind] != nil;
        for (AVFTimedElement *run in e->parts)
            ruby |= run->look[RubyKind] != nil;
    }
    for (int look = 0; look < LookCount; look++)
        body->look[look] = common(captions, look);

    NSMutableString *out = [NSMutableString stringWithString:
        @"<?xml version=\"1.0\"?>\n"
         "<tt xmlns:vt=\"http://namespace.itunes.apple.com/itt/ttml-extension#vertical\" xmlns:ttp=\"http://www.w3.org/ns/ttml#parameter\""
         " xmlns:ittp=\"http://www.w3.org/ns/ttml/profile/imsc1#parameter\" xmlns:tt_feature=\"http://www.w3.org/ns/ttml/feature/\" xmlns:ebutts=\"urn:ebu:tt:style\""
         " xmlns:tts=\"http://www.w3.org/ns/ttml#styling\" xmlns:tt_extension=\"http://www.w3.org/ns/ttml/extension/\" xmlns:tt_profile=\"http://www.w3.org/ns/ttml/profile/\""
         " xmlns:ttm=\"http://www.w3.org/ns/ttml#metadata\" xmlns:ry=\"http://namespace.itunes.apple.com/itt/ttml-extension#ruby\""
         " xmlns:itts=\"http://www.w3.org/ns/ttml/profile/imsc1#styling\" xmlns=\"http://www.w3.org/ns/ttml\""];
    [out appendFormat:@" xml:lang=\"%@\" ttp:dropMode=\"nonDrop\" ttp:frameRate=\"24\" ttp:frameRateMultiplier=\"999 1000\" ttp:timeBase=\"smpte\"", escaped(language, YES)];
    if (extent)
        [out appendFormat:@" tts:extent=\"%@\"", extent];
    [out appendString:@" xmlns:tt=\"http://www.w3.org/ns/ttml\" xmlns:xsi=\"http://www.w3.org/2001/XMLSchema-instance\">\n  <head>\n"];
    if (vertical || ruby)
        [out appendFormat:@"    <ttp:profile>\n      <ttp:extensions xml:base=\"http://namespace.itunes.apple.com/itt/ttml-extension/\">\n%@%@"
                           "      </ttp:extensions>\n    </ttp:profile>\n",
                          vertical ? @"        <ttp:extension>#vertical</ttp:extension>\n" : @"", ruby ? @"        <ttp:extension>#ruby</ttp:extension>\n" : @""];
    [out appendString:@"    <styling>\n"
                       "      <style xml:id=\"normal\" tts:color=\"white\" tts:fontFamily=\"sansSerif\" tts:fontSize=\"100%\" tts:fontStyle=\"normal\" tts:fontWeight=\"normal\"/>\n"
                       "    </styling>\n    <layout>\n"];
    [out appendFormat:@"%@    </layout>\n  </head>\n  <body%@ region=\"bottom\" style=\"normal\">\n    <div>\n", regions, looks_of(body)];
    for (AVFTimedElement *e in captions) {
        CMTimeRange when = e->caption.timeRange;
        NSString *region = e->caption.region.identifier;
        [out appendFormat:@"      <p begin=\"%@\" end=\"%@\"%@", time_of(when.start), time_of(CMTimeRangeGetEnd(when)), looks_of(e)];
        if (region)
            [out appendFormat:@" region=\"%@\"", escaped(region, YES)];
        if (!e->parts.count) {
            [out appendString:@"/>\n"];
            continue;
        }
        [out appendString:@">"];
        for (AVFTimedElement *run in e->parts) {
            NSString *looks = looks_of(run);
            [out appendFormat:looks.length ? @"<span%2$@>%1$@</span>" : @"%1$@", run->content, looks];
        }
        [out appendString:@"</p>\n"];
    }
    [out appendString:@"    </div>\n  </body>\n</tt>\n"];
    return out;
}
