/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* The cues of WebVTT samples (ISO/IEC 14496-30) as captions, with the places and styles macOS gives them. */
#import "AVFClosedCaptions.h"

static NSData *
child(NSData *data, NSUInteger *at, char type[5])
{
    const uint8_t *p = (const uint8_t *)data.bytes + *at;
    if (data.length < *at + 8)
        return nil;
    size_t n = (size_t)p[0] << 24 | (size_t)p[1] << 16 | (size_t)p[2] << 8 | p[3];
    if (n < 8 || n > data.length - *at)
        return nil;
    memcpy(type, p + 4, 4);
    type[4] = 0;
    *at += n;
    return [data subdataWithRange:NSMakeRange(*at - n + 8, n - 8)];
}

/* "position:20%,line-left align:start": where and how. The size is what is left of the origin, less than nothing, as macOS has it. */
static void
place(AVMutableCaption *caption, NSString *settings)
{
    double line = 100, position = 50;
    BOOL placed = NO, vertical = NO;
    AVCaptionTextAlignment alignment = AVCaptionTextAlignmentCenter;
    for (NSString *setting in [settings componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet]) {
        NSRange colon = [setting rangeOfString:@":"];
        if (!colon.length)
            continue;
        NSString *name = [setting substringToIndex:colon.location], *value = [setting substringFromIndex:NSMaxRange(colon)];
        if ([name isEqualToString:@"line"])
            line = value.doubleValue;
        else if ([name isEqualToString:@"position"])
            position = value.doubleValue, placed = YES;
        else if ([name isEqualToString:@"vertical"])
            vertical = [value isEqualToString:@"rl"] || [value isEqualToString:@"lr"];
        else if ([name isEqualToString:@"align"]) {
            NSUInteger i = [@[ @"start", @"end", @"center", @"left", @"right" ] indexOfObject:value];
            if (i != NSNotFound)
                alignment = (AVCaptionTextAlignment)i;
        }
    }
    if (!placed && alignment == AVCaptionTextAlignmentLeft)
        position = 0;
    if (!placed && alignment == AVCaptionTextAlignmentRight)
        position = 100;
    double x = vertical ? 100 - line : position, y = vertical ? position : line;
    AVCaptionUnitsType percent = AVCaptionUnitsTypePercent;
    caption.region = [[AVCaptionRegion alloc] initWithFinchIdentifier:@"WebVTTRegion" origin:AVCaptionPointMake(AVCaptionDimensionMake(x, percent), AVCaptionDimensionMake(y, percent))
        size:AVCaptionSizeMake(AVCaptionDimensionMake(0 - x, percent), AVCaptionDimensionMake(0 - y, percent)) scroll:AVCaptionRegionScrollNone
        alignment:AVCaptionRegionDisplayAlignmentBefore writingMode:vertical ? AVCaptionRegionWritingModeTopToBottomAndRightToLeft : AVCaptionRegionWritingModeLeftToRightAndTopToBottom];
    caption.textAlignment = alignment;
}

static CGColorRef
copy_named(NSString *name)
{
    NSUInteger i = [@[ @"black", @"red", @"lime", @"yellow", @"blue", @"magenta", @"cyan", @"white" ] indexOfObject:name];
    if (i == NSNotFound)
        return NULL;
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGColorRef color = CGColorCreate(space, (CGFloat[]){i & 1, i >> 1 & 1, i >> 2 & 1, 1});
    CGColorSpaceRelease(space);
    return color;
}

/* A tag that is open, from a place in the text on. */
@interface AVFCueTag : NSObject {
@public
    NSString *name;
    NSArray<NSString *> *classes;
    NSUInteger start;
}
@end
@implementation AVFCueTag
@end

static void
style(AVMutableCaption *caption, AVFCueTag *tag, NSUInteger end)
{
    NSRange range = NSMakeRange(tag->start, end - tag->start);
    if (!range.length)
        return;
    if ([tag->name isEqualToString:@"b"])
        [caption setFontWeight:AVCaptionFontWeightBold inRange:range];
    else if ([tag->name isEqualToString:@"i"])
        [caption setFontStyle:AVCaptionFontStyleItalic inRange:range];
    else if ([tag->name isEqualToString:@"u"])
        [caption setDecoration:AVCaptionDecorationUnderline inRange:range];
    for (NSString *class in tag->classes) {
        BOOL back = [class hasPrefix:@"bg_"];
        CGColorRef color = copy_named(back ? [class substringFromIndex:3] : class);
        if (color && back)
            [caption setBackgroundColor:color inRange:range];
        else if (color)
            [caption setTextColor:color inRange:range];
        CGColorRelease(color);
    }
}

static AVMutableCaption *
caption_of(NSString *payload, CMTimeRange range)
{
    NSMutableString *text = [NSMutableString string], *ruby = nil;
    NSMutableArray<AVFCueTag *> *open = [NSMutableArray array], *closed = [NSMutableArray array];
    NSMutableArray<NSNumber *> *ends = [NSMutableArray array];
    NSMutableArray<NSArray *> *rubies = [NSMutableArray array];
    NSUInteger base = 0;
    static NSDictionary<NSString *, NSString *> *entities;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ entities = @{@"amp;" : @"&", @"lt;" : @"<", @"gt;" : @">", @"nbsp;" : @"\u00A0", @"lrm;" : @"\u200E", @"rlm;" : @"\u200F"}; });
    for (NSUInteger i = 0; i < payload.length;) {
        unichar c = [payload characterAtIndex:i];
        NSMutableString *into = ruby ?: text;
        if (c == '&') { /* (one that isn't known loses its first character) */
            i++;
            for (NSString *e in entities)
                if ([payload compare:e options:0 range:NSMakeRange(i, MIN(e.length, payload.length - i))] == NSOrderedSame) {
                    [into appendString:entities[e]];
                    i += e.length;
                    break;
                }
            continue;
        }
        if (c != '<') {
            BOOL space = [NSCharacterSet.whitespaceAndNewlineCharacterSet characterIsMember:c] && c != 0xA0;
            if (!space) {
                [into appendFormat:@"%C", c];
                i++;
                continue;
            }
            BOOL line = NO;
            for (; i < payload.length && [NSCharacterSet.whitespaceAndNewlineCharacterSet characterIsMember:c = [payload characterAtIndex:i]] && c != 0xA0; i++)
                line |= c == '\n' || c == '\r';
            [into appendString:line ? @"\n" : @" "];
            continue;
        }
        NSRange close = [payload rangeOfString:@">" options:0 range:NSMakeRange(i, payload.length - i)];
        if (!close.length)
            break;
        NSString *tag = [payload substringWithRange:NSMakeRange(i + 1, close.location - i - 1)];
        i = NSMaxRange(close);
        if ([tag hasPrefix:@"/"]) {
            tag = [tag substringFromIndex:1];
            for (NSInteger k = (NSInteger)open.count - 1; k >= 0; k--)
                if ([open[(NSUInteger)k]->name isEqualToString:tag]) {
                    [closed addObject:open[(NSUInteger)k]];
                    [ends addObject:@(text.length)];
                    [open removeObjectAtIndex:(NSUInteger)k];
                    break;
                }
            if ([tag isEqualToString:@"rt"] && ruby) {
                if (text.length > base && ruby.length)
                    [rubies addObject:@[ ruby, [NSValue valueWithRange:NSMakeRange(base, text.length - base)] ]];
                base = text.length;
                ruby = nil;
            }
            continue;
        }
        AVFCueTag *t = [AVFCueTag new];
        NSArray<NSString *> *parts = [[tag componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].firstObject componentsSeparatedByString:@"."];
        t->name = parts[0];
        t->classes = [parts subarrayWithRange:NSMakeRange(1, parts.count - 1)];
        t->start = text.length;
        if ([t->name isEqualToString:@"ruby"])
            base = text.length;
        if ([t->name isEqualToString:@"rt"])
            ruby = [NSMutableString string];
        [open addObject:t];
    }
    if (!text.length)
        return nil;
    AVMutableCaption *caption = [[AVMutableCaption alloc] initWithText:text timeRange:range];
    /* (what is inside another tag comes after it) */
    for (AVFCueTag *t in open)
        style(caption, t, text.length);
    for (NSInteger k = (NSInteger)closed.count - 1; k >= 0; k--)
        style(caption, closed[(NSUInteger)k], ends[(NSUInteger)k].unsignedIntegerValue);
    for (NSArray *r in rubies)
        [caption setRuby:[[AVCaptionRuby alloc] initWithText:r[0]] inRange:[r[1] rangeValue]];
    return caption;
}

AVCaptionGroup *
AVFWebVTTGroup(NSData *sample, CMTimeRange range, CMTime start, BOOL *failed)
{
    NSMutableArray<AVCaption *> *captions = [NSMutableArray array];
    char type[5];
    NSData *cue, *part;
    for (NSUInteger at = 0; (cue = child(sample, &at, type));) {
        if (strcmp(type, "vttc"))
            continue;
        NSString *settings = nil, *payload = nil;
        for (NSUInteger in = 0; (part = child(cue, &in, type));) {
            NSString *text = [[NSString alloc] initWithData:part encoding:NSUTF8StringEncoding];
            if (!strcmp(type, "sttg") && !part.length) { /* (settings that are there say something) */
                *failed = YES;
                return nil;
            }
            if (!strcmp(type, "sttg"))
                settings = text;
            else if (!strcmp(type, "payl"))
                payload = text;
        }
        AVMutableCaption *caption = payload ? caption_of(payload, range) : nil;
        if (!caption)
            continue;
        place(caption, settings);
        [captions addObject:[caption copy]];
    }
    return [[AVCaptionGroup alloc] initWithFinchCaptions:captions timeRange:CMTimeRangeMake(CMTimeMaximum(start, range.start), range.duration)];
}
