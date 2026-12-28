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

/* The style sheets of a file's header (WebVTT 8.2), as far as macOS follows them: colours, bold, italics and
 * underlines and combined characters, of all cues (::cue) or of one kind of tag, class or language in them. */
static CGColorRef
copy_color(double r, double g, double b, double a)
{
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGColorRef color = CGColorCreate(space, (CGFloat[]){r, g, b, a});
    CGColorSpaceRelease(space);
    return color;
}

/* The names of CSS Color Module Level 4. */
static const char css_names[] =
    "aliceblue f0f8ff antiquewhite faebd7 aqua 00ffff aquamarine 7fffd4 azure f0ffff beige f5f5dc bisque ffe4c4 black "
    "000000 blanchedalmond ffebcd blue 0000ff blueviolet 8a2be2 brown a52a2a burlywood deb887 cadetblue 5f9ea0 chartreuse "
    "7fff00 chocolate d2691e coral ff7f50 cornflowerblue 6495ed cornsilk fff8dc crimson dc143c cyan 00ffff darkblue 00008b "
    "darkcyan 008b8b darkgoldenrod b8860b darkgray a9a9a9 darkgreen 006400 darkgrey a9a9a9 darkkhaki bdb76b darkmagenta "
    "8b008b darkolivegreen 556b2f darkorange ff8c00 darkorchid 9932cc darkred 8b0000 darksalmon e9967a darkseagreen 8fbc8f "
    "darkslateblue 483d8b darkslategray 2f4f4f darkslategrey 2f4f4f darkturquoise 00ced1 darkviolet 9400d3 deeppink ff1493 "
    "deepskyblue 00bfff dimgray 696969 dimgrey 696969 dodgerblue 1e90ff firebrick b22222 floralwhite fffaf0 forestgreen "
    "228b22 fuchsia ff00ff gainsboro dcdcdc ghostwhite f8f8ff gold ffd700 goldenrod daa520 gray 808080 green 008000 "
    "greenyellow adff2f grey 808080 honeydew f0fff0 hotpink ff69b4 indianred cd5c5c indigo 4b0082 ivory fffff0 khaki f0e68c "
    "lavender e6e6fa lavenderblush fff0f5 lawngreen 7cfc00 lemonchiffon fffacd lightblue add8e6 lightcoral f08080 lightcyan "
    "e0ffff lightgoldenrodyellow fafad2 lightgray d3d3d3 lightgreen 90ee90 lightgrey d3d3d3 lightpink ffb6c1 lightsalmon "
    "ffa07a lightseagreen 20b2aa lightskyblue 87cefa lightslategray 778899 lightslategrey 778899 lightsteelblue b0c4de "
    "lightyellow ffffe0 lime 00ff00 limegreen 32cd32 linen faf0e6 magenta ff00ff maroon 800000 mediumaquamarine 66cdaa "
    "mediumblue 0000cd mediumorchid ba55d3 mediumpurple 9370db mediumseagreen 3cb371 mediumslateblue 7b68ee "
    "mediumspringgreen 00fa9a mediumturquoise 48d1cc mediumvioletred c71585 midnightblue 191970 mintcream f5fffa mistyrose "
    "ffe4e1 moccasin ffe4b5 navajowhite ffdead navy 000080 oldlace fdf5e6 olive 808000 olivedrab 6b8e23 orange ffa500 "
    "orangered ff4500 orchid da70d6 palegoldenrod eee8aa palegreen 98fb98 paleturquoise afeeee palevioletred db7093 "
    "papayawhip ffefd5 peachpuff ffdab9 peru cd853f pink ffc0cb plum dda0dd powderblue b0e0e6 purple 800080 rebeccapurple "
    "663399 red ff0000 rosybrown bc8f8f royalblue 4169e1 saddlebrown 8b4513 salmon fa8072 sandybrown f4a460 seagreen 2e8b57 "
    "seashell fff5ee sienna a0522d silver c0c0c0 skyblue 87ceeb slateblue 6a5acd slategray 708090 slategrey 708090 snow "
    "fffafa springgreen 00ff7f steelblue 4682b4 tan d2b48c teal 008080 thistle d8bfd8 tomato ff6347 turquoise 40e0d0 violet "
    "ee82ee wheat f5deb3 white ffffff whitesmoke f5f5f5 yellow ffff00 yellowgreen 9acd32 ";

static CGColorRef
copy_css_color(NSString *value)
{
    const char *said = value.UTF8String;
    unsigned r, g, b, a = 255;
    size_t length = strlen(said);
    if (said[0] == '#') { /* (the short forms aren't understood) */
        if ((length != 7 && length != 9) || strspn(said + 1, "0123456789abcdefABCDEF") != length - 1)
            return NULL;
        sscanf(said + 1, "%2x%2x%2x%2x", &r, &g, &b, &a);
        return copy_color(r / 255., g / 255., b / 255., a / 255.);
    }
    BOOL alpha = !strncmp(said, "rgba(", 5);
    if (alpha || !strncmp(said, "rgb(", 4)) {
        if (said[length - 1] != ')')
            return NULL;
        NSString *inside = [value substringWithRange:NSMakeRange(alpha ? 5 : 4, value.length - (alpha ? 6 : 5))];
        NSArray<NSString *> *parts = [inside componentsSeparatedByString:@","];
        if (parts.count != (alpha ? 4u : 3u))
            return NULL;
        double v[4] = {0, 0, 0, 1};
        for (NSUInteger i = 0; i < parts.count; i++) {
            NSScanner *scan = [NSScanner scannerWithString:parts[i]];
            NSInteger whole = 0;
            if (i < 3 ? ![scan scanInteger:&whole] || whole < 0 || whole > 255 : ![scan scanDouble:&v[3]] || !(v[3] >= 0 && v[3] <= 1))
                return NULL;
            if (!scan.atEnd)
                return NULL;
            if (i < 3)
                v[i] = whole / 255.;
        }
        return copy_color(v[0], v[1], v[2], v[3]);
    }
    if ([value caseInsensitiveCompare:@"transparent"] == NSOrderedSame)
        return copy_color(0, 0, 0, 0);
    if (!length || strspn(said, "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ") != length)
        return NULL;
    char name[32];
    if (length > sizeof name - 3)
        return NULL;
    name[0] = ' ';
    for (size_t i = 0; i < length; i++)
        name[i + 1] = (char)tolower(said[i]);
    strcpy(name + length + 1, " ");
    const char *at = !strncmp(css_names, name + 1, length + 1) ? css_names - 1 : strstr(css_names, name);
    if (!at)
        return NULL;
    sscanf(at + length + 2, "%2x%2x%2x", &r, &g, &b);
    /* (macOS has them in hundredths) */
    return copy_color(round(r / 2.55) / 100, round(g / 2.55) / 100, round(b / 2.55) / 100, 1);
}

/* Up to one of `ends` that isn't in quotes or braces; the place after it, or the end. */
static NSString *
css_until(NSString *css, NSUInteger *at, NSString *ends, unichar *found)
{
    NSUInteger start = *at, depth = 0;
    unichar quote = 0;
    *found = 0;
    for (NSUInteger i = start; i < css.length; i++) {
        unichar c = [css characterAtIndex:i];
        if (c == '\\')
            i++;
        else if (quote)
            quote = c == quote ? 0 : quote;
        else if (c == '"' || c == '\'')
            quote = c;
        else if (!depth && [ends rangeOfString:[NSString stringWithCharacters:&c length:1]].length) {
            *found = c;
            *at = i + 1;
            return [css substringWithRange:NSMakeRange(start, i - start)];
        } else if (c == '{')
            depth++;
        else if (c == '}' && depth)
            depth--;
    }
    *at = css.length;
    return [css substringFromIndex:start];
}

static void
read_sheet(NSString *css, NSMutableDictionary<NSString *, NSMutableDictionary *> *rules)
{
    NSCharacterSet *space = NSCharacterSet.whitespaceAndNewlineCharacterSet;
    NSMutableString *plain = [NSMutableString string];
    for (NSUInteger i = 0; i < css.length;) { /* (without its comments) */
        NSRange open = [css rangeOfString:@"/*" options:0 range:NSMakeRange(i, css.length - i)];
        [plain appendString:[css substringWithRange:NSMakeRange(i, (open.length ? open.location : css.length) - i)]];
        if (!open.length)
            break;
        NSRange close = [css rangeOfString:@"*/" options:0 range:NSMakeRange(NSMaxRange(open), css.length - NSMaxRange(open))];
        i = close.length ? NSMaxRange(close) : css.length;
    }
    for (NSUInteger at = 0; at < plain.length;) {
        unichar end;
        NSString *selector = [css_until(plain, &at, @"{", &end) stringByTrimmingCharactersInSet:space];
        if (!end)
            return;
        NSString *body = css_until(plain, &at, @"}", &end);
        NSMutableDictionary *said = [NSMutableDictionary dictionary];
        for (NSUInteger in = 0; in < body.length;) {
            NSString *line = [css_until(body, &in, @";", &end) stringByTrimmingCharactersInSet:space];
            if (!line.length)
                continue;
            NSRange colon = [line rangeOfString:@":"];
            if (!colon.length || !colon.location)
                return; /* (what isn't a declaration ends the sheet) */
            said[[[line substringToIndex:colon.location] stringByTrimmingCharactersInSet:space].lowercaseString] =
                [[line substringFromIndex:NSMaxRange(colon)] stringByTrimmingCharactersInSet:space];
        }
        NSString *of = [selector isEqualToString:@"::cue"] ? @"" : nil;
        if ([selector hasPrefix:@"::cue("] && [selector hasSuffix:@")"])
            of = [selector substringWithRange:NSMakeRange(6, selector.length - 7)];
        if (of && !of.length && selector.length > 5)
            of = @"c"; /* (nothing in the brackets is a <c> without a class) */
        else if (!of || (of.length && ![@[ @"b", @"i", @"u", @"v" ] containsObject:of] && ![of hasPrefix:@"."] && ![of hasPrefix:@":lang("]))
            continue;
        NSMutableDictionary *looks = rules[of] ?: (rules[of] = [NSMutableDictionary dictionary]);
        CGColorRef color = said[@"color"] ? copy_css_color(said[@"color"]) : NULL;
        NSNumber *weight = @{@"bold" : @(AVCaptionFontWeightBold), @"normal" : @(AVCaptionFontWeightNormal)}[[said[@"font-weight"] lowercaseString] ?: @""];
        NSNumber *slant = @{@"italic" : @(AVCaptionFontStyleItalic), @"normal" : @(AVCaptionFontStyleNormal)}[[said[@"font-style"] lowercaseString] ?: @""];
        NSNumber *line = @{@"underline" : @(AVCaptionDecorationUnderline), @"none" : @(AVCaptionDecorationNone)}[[said[@"text-decoration"] lowercaseString] ?: @""];
        /* (of rules for the same, the first that says something) */
        if (color && !looks[@"color"])
            looks[@"color"] = (__bridge id)color;
        CGColorRelease(color);
        if (weight && !looks[@"weight"])
            looks[@"weight"] = weight;
        if (slant && !looks[@"slant"])
            looks[@"slant"] = slant;
        if (line && !looks[@"line"])
            looks[@"line"] = line;
        NSUInteger combined = [@[ @"none", @"digits 1", @"digits 2", @"digits 3", @"digits 4", @"all", @"digits" ] indexOfObject:[said[@"text-combine-upright"] lowercaseString] ?: @""];
        if (combined != NSNotFound && !looks[@"combined"])
            looks[@"combined"] = @(combined < 5 ? (NSInteger)combined : AVCaptionTextCombineAll);
    }
}

NSDictionary *
AVFWebVTTStyles(NSString *header)
{
    NSMutableDictionary *rules = [NSMutableDictionary dictionary];
    NSString *text = [[header stringByReplacingOccurrencesOfString:@"\r\n" withString:@"\n"] stringByReplacingOccurrencesOfString:@"\r" withString:@"\n"];
    NSMutableString *sheet = nil;
    for (NSString *line in [text componentsSeparatedByString:@"\n"]) {
        if (!line.length) {
            if (sheet)
                read_sheet(sheet, rules);
            sheet = nil;
        } else if (sheet)
            [sheet appendFormat:@"%@\n", line];
        else if ([line hasPrefix:@"STYLE"] && ![[line substringFromIndex:5] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet].length)
            sheet = [NSMutableString string];
    }
    if (sheet)
        read_sheet(sheet, rules);
    return rules;
}

static void
apply(AVMutableCaption *caption, NSDictionary *looks, NSRange range)
{
    if (looks[@"color"])
        [caption setTextColor:(__bridge CGColorRef)looks[@"color"] inRange:range];
    if (looks[@"weight"])
        [caption setFontWeight:[looks[@"weight"] integerValue] inRange:range];
    if (looks[@"slant"])
        [caption setFontStyle:[looks[@"slant"] integerValue] inRange:range];
    if (looks[@"combined"])
        [caption setTextCombine:[looks[@"combined"] integerValue] inRange:range];
    if (looks[@"line"])
        [caption setDecoration:(AVCaptionDecoration)[looks[@"line"] unsignedIntegerValue] inRange:range];
}

/* A tag that is open, from a place in the text on. */
@interface AVFCueTag : NSObject {
@public
    NSString *name;
    NSArray<NSString *> *classes;
    NSString *language;
    NSUInteger start;
}
@end
@implementation AVFCueTag
@end

static void
style(AVMutableCaption *caption, AVFCueTag *tag, NSUInteger end, NSDictionary *styles)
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
    if (tag->name.length && !([tag->name isEqualToString:@"c"] && tag->classes.count))
        apply(caption, styles[tag->name], range);
    if (tag->language.length)
        apply(caption, styles[[NSString stringWithFormat:@":lang(%@)", tag->language]], range);
    if (![@[ @"b", @"c", @"i", @"u", @"v" ] containsObject:tag->name])
        return;
    for (NSString *class in tag->classes) {
        BOOL back = [class hasPrefix:@"bg_"];
        CGColorRef color = copy_named(back ? [class substringFromIndex:3] : class);
        if (color && back)
            [caption setBackgroundColor:color inRange:range];
        else if (color)
            [caption setTextColor:color inRange:range];
        CGColorRelease(color);
        if ([tag->name isEqualToString:@"c"] && class.length)
            apply(caption, styles[[@"." stringByAppendingString:class]], range);
    }
}

static AVMutableCaption *
caption_of(NSString *payload, CMTimeRange range, NSDictionary *styles)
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
        if ([t->name isEqualToString:@"lang"]) {
            NSRange gap = [tag rangeOfCharacterFromSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
            t->language = gap.length ? [[tag substringFromIndex:gap.location] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] : nil;
        }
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
    apply(caption, styles[@""], NSMakeRange(0, text.length));
    /* (what is inside another tag comes after it) */
    for (AVFCueTag *t in open)
        style(caption, t, text.length, styles);
    for (NSInteger k = (NSInteger)closed.count - 1; k >= 0; k--)
        style(caption, closed[(NSUInteger)k], ends[(NSUInteger)k].unsignedIntegerValue, styles);
    for (NSArray *r in rubies)
        [caption setRuby:[[AVCaptionRuby alloc] initWithText:r[0]] inRange:[r[1] rangeValue]];
    return caption;
}

AVCaptionGroup *
AVFWebVTTGroup(NSData *sample, NSDictionary *styles, CMTimeRange range, CMTime start, BOOL *failed)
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
        AVMutableCaption *caption = payload ? caption_of(payload, range, styles) : nil;
        if (!caption)
            continue;
        place(caption, settings);
        [captions addObject:[caption copy]];
    }
    return [[AVCaptionGroup alloc] initWithFinchCaptions:captions timeRange:CMTimeRangeMake(CMTimeMaximum(start, range.start), range.duration)];
}
