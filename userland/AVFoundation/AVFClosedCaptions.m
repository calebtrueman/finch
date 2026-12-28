/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * CEA-608 closed captions, written and read, and Scenarist's files of them.
 *
 * The codes are the standard's. When they are sent is as macOS sends them (found by writing captions with it): a caption
 * that pops on is loaded so that its last word comes with the frame it is shown in, before the one it follows goes away if
 * there is room, and three seconds at most ahead; one that rolls up or is painted on starts with its frame. A code that
 * comes twice in a row counts once.
 */
#import "AVFClosedCaptions.h"
#include <ctype.h>

enum { /* (in the first channel, without parity) */
    LoadCaption = 0x1420, Backspace = 0x1421, DeleteToEnd = 0x1424, RollUp2 = 0x1425, RollUp4 = 0x1427, PaintOn = 0x1429, Text = 0x142A,
    TextOn = 0x142B, EraseShown = 0x142C, Return = 0x142D, EraseHidden = 0x142E, EndCaption = 0x142F
};

enum { Rows = 15, Columns = 32 };

static const uint16_t rowCodes[Rows] = {0x1140, 0x1160, 0x1240, 0x1260, 0x1540, 0x1560, 0x1640, 0x1660, 0x1740, 0x1760, 0x1040, 0x1340, 0x1360, 0x1440, 0x1460};

/* The standard's characters that aren't ASCII's: at 0x27..0x7f, 0x1130.., 0x1220.. and 0x1320... (0: a space nothing shows through) */
static const struct {
    uint8_t code;
    unichar character;
} basics[] = {{0x27, 0x2019}, {0x2A, 0xE1}, {0x5C, 0xE9}, {0x5E, 0xED}, {0x5F, 0xF3}, {0x60, 0xFA}, {0x7B, 0xE7}, {0x7C, 0xF7}, {0x7D, 0xD1}, {0x7E, 0xF1}, {0x7F, 0x2588}};
static const unichar specials[16] = {0xAE, 0xB0, 0xBD, 0xBF, 0x2122, 0xA2, 0xA3, 0x266A, 0xE0, 0, 0xE8, 0xE2, 0xEA, 0xEE, 0xF4, 0xFB};
static const unichar extended[64] = {
    0xC1, 0xC9, 0xD3, 0xDA, 0xDC, 0xFC, 0x2018, 0xA1, '*', '\'', 0x2501, 0xA9, 0x2120, 0x2022, 0x201C, 0x201D,
    0xC0, 0xC2, 0xC7, 0xC8, 0xCA, 0xCB, 0xEB, 0xCE, 0xCF, 0xEF, 0xD4, 0xD9, 0xF9, 0xDB, 0xAB, 0xBB,
    0xC3, 0xE3, 0xCD, 0xCC, 0xEC, 0xD2, 0xF2, 0xD5, 0xF5, '{', '}', '\\', '^', '_', '|', '~',
    0xC4, 0xE4, 0xD6, 0xF6, 0xDF, 0xA5, 0xA4, 0x2503, 0xC5, 0xE5, 0xD8, 0xF8, 0x250F, 0x2513, 0x2517, 0x251B};
/* and what a decoder without them shows instead */
static const char stand_ins[65] = "AEOUUu'!#'-CS-\"\"" "AACEEEeIIiOUuU<>" "AaIIiOoOo()/%-:-" "AaOoBY|:Aa0o[][]";

static uint16_t
parity(uint16_t word)
{
    uint16_t out = 0;
    for (int i = 0; i < 16; i += 8) {
        uint8_t b = (word >> i) & 0x7F;
        out |= (uint16_t)(b | (__builtin_parity(b) ? 0 : 0x80)) << i;
    }
    return out;
}

@implementation AVFCaptionRun
- (NSData *)sampleData
{
    NSMutableData *body = [NSMutableData data];
    const uint16_t *w = words.bytes;
    uint8_t head[8] = {0, 0, (uint8_t)((words.length + 8) >> 8), (uint8_t)(words.length + 8), 'c', 'd', 'a', 't'};
    [body appendBytes:head length:8];
    for (NSUInteger i = 0; i < words.length / 2; i++)
        [body appendBytes:(uint8_t[]){(uint8_t)(w[i] >> 8), (uint8_t)w[i]} length:2];
    return body;
}
@end

#pragma mark Writing

typedef struct {
    int color;      /* the code's three bits, white 0; -1: black */
    BOOL italic, underlined;
    int background; /* the code */
} Look;

enum { OpaqueBlack = 0x102E, Transparent = 0x172D };

/* A colour the codes have: green 1, blue 2, cyan 3, red 4, yellow 5, magenta 6; white 0, black -1. */
static int
color_of(CGColorRef color, CGFloat *alpha)
{
    CGFloat c[4] = {1, 1, 1, 1};
    if (color) {
        CGColorRef rgb = CGColorCreateCopyByMatchingToColorSpace((__bridge CGColorSpaceRef)CFBridgingRelease(CGColorSpaceCreateWithName(kCGColorSpaceSRGB)), kCGRenderingIntentDefault, color, NULL);
        if (rgb && CGColorGetNumberOfComponents(rgb) == 4)
            memcpy(c, CGColorGetComponents(rgb), sizeof c);
        CGColorRelease(rgb);
    }
    *alpha = c[3];
    static const int codes[8] = {-1, 4, 1, 5, 2, 6, 3, 0};
    return codes[(c[0] >= .5) | (c[1] >= .5) << 1 | (c[2] >= .5) << 2];
}

static Look
style_at(AVCaption *caption, NSUInteger i, NSUInteger *end)
{
    Look s = {0, NO, NO, OpaqueBlack};
    NSRange r[4];
    CGColorRef text = [caption textColorAtIndex:(NSInteger)i range:&r[0]], back = [caption backgroundColorAtIndex:(NSInteger)i range:&r[1]];
    CGFloat alpha;
    if (text)
        s.color = color_of(text, &alpha);
    if (back) {
        int color = color_of(back, &alpha);
        s.background = alpha <= .25 ? Transparent : (0x1020 | (color < 0 ? 0xE : color << 1) | (alpha <= .85));
    }
    CGColorRelease(text);
    CGColorRelease(back);
    s.italic = [caption fontStyleAtIndex:(NSInteger)i range:&r[2]] == AVCaptionFontStyleItalic;
    s.underlined = ([caption decorationAtIndex:(NSInteger)i range:&r[3]] & AVCaptionDecorationUnderline) != 0;
    *end = caption.text.length;
    for (int k = 0; k < 4; k++)
        if (NSMaxRange(r[k]) > i)
            *end = MIN(*end, NSMaxRange(r[k]));
    return s;
}

/* Words as they are put together. */
@interface AVFCaptionWords : NSObject {
@public
    NSMutableData *words;
    NSUInteger lead; /* how many come before the first character */
    BOOL started;
    int half;        /* a character waiting for another, or -1 */
}
@end
@implementation AVFCaptionWords
- (instancetype)init
{
    if ((self = [super init]))
        words = [NSMutableData data], half = -1;
    return self;
}
- (void)put:(uint16_t)word
{
    word = parity(word);
    [words appendBytes:&word length:2];
}
- (void)flush
{
    if (half >= 0)
        [self put:(uint16_t)(half << 8)];
    half = -1;
}
- (void)code:(uint16_t)code
{
    [self flush];
    uint16_t last = words.length ? ((const uint16_t *)words.bytes)[words.length / 2 - 1] : 0;
    if (last == parity(code)) /* (the second would be taken for the first said again) */
        [self put:code];
    [self put:code];
    if (!started)
        lead = words.length / 2;
}
- (void)letter:(uint8_t)c
{
    started = YES;
    if (half < 0) {
        half = c;
        return;
    }
    [self put:(uint16_t)(half << 8 | c)];
    half = -1;
}
- (void)character:(unichar)c
{
    started = YES;
    for (size_t i = 0; i < sizeof basics / sizeof *basics; i++)
        if (basics[i].character == c) {
            [self letter:basics[i].code];
            return;
        }
    for (int i = 0; i < 16; i++)
        if (c && specials[i] == c) {
            [self code:(uint16_t)(0x1130 + i)];
            return;
        }
    for (int i = 0; i < 64; i++)
        if (extended[i] == c) {
            [self letter:(uint8_t)stand_ins[i]];
            [self code:(uint16_t)((i < 32 ? 0x1220 : 0x1300) + i)];
            return;
        }
    [self letter:c >= ' ' && c < 0x7F && c != '`' ? (uint8_t)c : 0x7F];
}
@end

/* These take the place of the character before, so that a space is there for them. */
static void
put_background(AVFCaptionWords *w, int background)
{
    [w flush];
    [w letter:' '];
    [w code:(uint16_t)background];
}

/* The colour's code ends italics, and the one for italics keeps the colour. */
static void
put_color(AVFCaptionWords *w, Look s)
{
    if (s.color < 0)
        put_background(w, 0x172E | (s.underlined && !s.italic));
    else
        [w code:(uint16_t)(0x1120 | s.color << 1 | (s.underlined && !s.italic))];
}

/* A caption's text, where it goes and how it looks. */
static void
put_caption(AVFCaptionWords *w, AVCaption *caption)
{
    AVCaptionRegion *region = caption.region;
    int column = 0, row = 0;
    if (region && region.origin.x.units == AVCaptionUnitsTypeCells) {
        column = MIN(MAX((int)region.origin.x.value - 1, 0), Columns - 1);
        row = MIN(MAX((int)region.origin.y.value - 1, 0), Rows - 1);
    }
    NSString *text = caption.text;
    NSUInteger end = 0;
    Look s = {0, NO, NO, OpaqueBlack}, before = s;
    int indent = column / 4;
    for (NSUInteger i = 0; i < text.length; i = end) {
        s = style_at(caption, i, &end);
        BOOL styled = s.color != before.color || s.italic != before.italic || s.underlined != before.underlined;
        if (!i) { /* (a row's first code has a colour or an indent) */
            int color = MAX(s.color, 0);
            uint16_t code = rowCodes[row];
            BOOL back = s.background != before.background, underlined = s.underlined && !s.italic && !back;
            if (indent)
                code |= 0x10 | indent << 1 | underlined;
            else if (s.color < 0)
                code |= 0x10 | underlined;
            else if (s.italic && !color)
                code |= 0xE | s.underlined;
            else
                code |= color << 1 | underlined;
            [w code:code];
            if (column % 4)
                [w code:(uint16_t)(0x1720 | column % 4)];
            if (back)
                put_background(w, s.background);
            if (s.color < 0 || (indent && s.color) || (back && s.underlined && !s.italic))
                put_color(w, s);
            if (s.italic && (indent || s.color || s.underlined))
                [w code:(uint16_t)(0x112E | s.underlined)];
        } else {
            if (s.background != before.background)
                put_background(w, s.background);
            if (styled && (!s.italic || s.color != before.color))
                put_color(w, s);
            if (styled && s.italic)
                [w code:(uint16_t)(0x112E | s.underlined)];
        }
        before = s;
        for (NSUInteger k = i; k < end; k++)
            [w character:[text characterAtIndex:k]];
    }
    [w flush];
}

typedef NS_ENUM(int, CaptionMode) { PopOn, Rolling, Painted };

/* Captions shown at once. */
@interface AVFCaptionScreen : NSObject {
@public
    CMTimeRange range;
    int64_t start, end; /* frames */
    CaptionMode mode;
    int rolls;
    NSMutableArray<AVCaption *> *captions;
    int64_t shown;      /* the frame of its last word */
}
@end
@implementation AVFCaptionScreen
@end

static int64_t
frame_of(CMTime t)
{
    return llround(CMTimeGetSeconds(t) * AVFCaptionScale / AVFCaptionFrame);
}

@implementation AVFCaptionEncoder {
    AVFCaptionScreen *_before, *_next;
    int64_t _free;       /* the first frame nothing is in */
    CaptionMode _mode;
    BOOL _shownFull, _hiddenFull;
    NSMutableArray<AVFCaptionRun *> *_out;
    NSArray<AVFCaptionRun *> *_held;
}

- (void)put:(const uint16_t *)words count:(NSUInteger)count at:(int64_t)frame
{
    if (!count)
        return;
    AVFCaptionRun *run = _out.lastObject;
    if (!run || run->frame + (int64_t)run->words.length / 2 != frame) {
        run = [AVFCaptionRun new];
        run->frame = frame;
        run->words = [NSMutableData data];
        [_out addObject:run];
    }
    [run->words appendBytes:words length:count * 2];
    _free = frame + (int64_t)count;
}

- (void)code:(uint16_t)code at:(int64_t)frame
{
    code = parity(code);
    [self put:&code count:1 at:frame];
}

/* What is shown goes away at a frame. */
- (void)clearAt:(int64_t)frame
{
    if (frame - 1 >= _free) {
        [self code:LoadCaption at:frame - 1];
        _mode = PopOn;
    }
    [self code:EraseShown at:MAX(frame, _free)];
    _shownFull = NO;
}

- (BOOL)popOn:(AVFCaptionScreen *)n after:(AVFCaptionScreen *)p
{
    AVFCaptionWords *w = [AVFCaptionWords new];
    [w code:LoadCaption];
    if (_hiddenFull)
        [w code:EraseHidden];
    for (AVCaption *c in n->captions)
        put_caption(w, c);
    int64_t body = (int64_t)w->words.length / 2;
    const uint16_t *words = w->words.bytes;
    int64_t from = MAX(_free, n->start - body), at;
    int64_t gone = p ? MIN(p->end, n->start) : 0;
    if (!p || gone >= n->start) {
        if (from + body >= n->end) /* (it would be over before it's there) */
            return NO;
        [self put:words count:(NSUInteger)body at:from];
        at = from + body;
    } else if (n->start - gone <= 3 * 30 && gone - body >= _free) {
        [self put:words count:(NSUInteger)body at:gone - body];
        [self code:EraseShown at:gone];
        _shownFull = NO;
        at = MAX(_free, n->start);
    } else if (from > gone) {
        if (from + body >= n->end)
            return NO;
        [self clearAt:gone];
        from = MAX(_free, from);
        [self put:words count:(NSUInteger)body at:from];
        at = from + body;
    } else { /* the one before goes away while this one is loaded */
        from = MAX(_free, n->start - body - 1);
        if (from + body + 1 >= n->end)
            return NO;
        int64_t first = MIN(MAX(gone - from, 0), body);
        [self put:words count:(NSUInteger)first at:from];
        [self code:EraseShown at:from + first];
        [self put:words + first count:(NSUInteger)(body - first) at:from + first + 1];
        _shownFull = NO;
        at = from + body + 1;
    }
    [self code:EndCaption at:at];
    n->shown = at;
    _hiddenFull = _shownFull;
    _shownFull = YES;
    _mode = PopOn;
    return YES;
}

- (OSStatus)start:(AVFCaptionScreen *)n after:(AVFCaptionScreen *)p
{
    BOOL adjacent = p && p->end >= n->start;
    int64_t gone = p ? MIN(p->end, n->start) : 0;
    BOOL clears = p && !(adjacent && p->mode == n->mode);
    AVFCaptionWords *w = [AVFCaptionWords new];
    if (n->mode == Rolling) {
        [w code:(uint16_t)(RollUp2 + MIN(MAX(n->rolls, 2), 4) - 2)];
        [w code:Return];
    } else if (clears || _mode != Painted)
        [w code:PaintOn];
    for (AVCaption *c in n->captions)
        put_caption(w, c);
    if (p && !adjacent && p->mode != PopOn && p->shown >= gone)
        return -16561;
    if (clears && !(n->mode == Rolling && p->mode == PopOn && n->start - (int64_t)w->lead == gone)) /* (rolling clears by itself) */
        [self clearAt:gone];
    int64_t at = MAX(_free, n->start - (int64_t)w->lead);
    [self put:w->words.bytes count:w->words.length / 2 at:at];
    n->shown = _free - 1;
    _shownFull = YES;
    if (n->mode == Rolling)
        _hiddenFull = NO;
    _mode = n->mode;
    return noErr;
}

/* What is next is known in full: write it. */
- (OSStatus)advance
{
    AVFCaptionScreen *n = _next;
    _next = nil;
    if (!n || CMTimeCompare(n->range.duration, kCMTimeZero) <= 0)
        return noErr;
    int rolling = 0, painted = 0;
    for (AVCaption *c in n->captions) {
        AVCaptionRegion *region = c.region;
        if (region && region.origin.x.units == AVCaptionUnitsTypePercent)
            return -16795;
        if (region.scroll == AVCaptionRegionScrollRollUp)
            rolling++, n->rolls = (int)region.size.height.value;
        else if (c.animation == AVCaptionAnimationCharacterReveal)
            painted++;
    }
    int all = (int)n->captions.count;
    if ((rolling && rolling != all) || (painted && painted != all) || (_before && CMTimeCompare(CMTimeRangeGetEnd(n->range), CMTimeRangeGetEnd(_before->range)) < 0))
        return -16561;
    n->mode = rolling ? Rolling : painted ? Painted : PopOn;
    if (n->mode == PopOn) {
        if (_before && _before->mode != PopOn && _before->end < n->start && _before->shown >= _before->end)
            return -16561;
        if ([self popOn:n after:_before])
            _before = n;
        return noErr;
    }
    OSStatus status = [self start:n after:_before];
    if (!status)
        _before = n;
    return status;
}

- (NSArray<AVFCaptionRun *> *)add:(AVCaption *)caption error:(OSStatus *)error
{
    CMTimeRange range = caption.timeRange;
    if (!caption.text.length)
        return @[];
    if (_next && CMTimeRangeEqual(_next->range, range)) {
        [_next->captions addObject:[caption copy]];
        return @[];
    }
    _out = [NSMutableArray array];
    OSStatus status = [self advance];
    if (status) {
        *error = status;
        return nil;
    }
    _next = [AVFCaptionScreen new];
    _next->range = range;
    _next->start = frame_of(range.start);
    _next->end = frame_of(CMTimeRangeGetEnd(range));
    _next->captions = [NSMutableArray arrayWithObject:[caption copy]];
    NSArray *ready = _held ? [_held arrayByAddingObjectsFromArray:_out] : _out;
    _held = self.isTooShort ? ready : nil; /* (what comes next may make it nothing) */
    return _held ? @[] : ready;
}

/* Rolled up or painted for less time than it takes. */
- (BOOL)isTooShort { return _before && _before->mode != PopOn && _before->shown >= _before->end; }

- (NSArray<AVFCaptionRun *> *)finish
{
    _out = [NSMutableArray array];
    if ([self advance])
        return @[];
    NSArray *last = _held ? [_held arrayByAddingObjectsFromArray:_out] : _out;
    _out = [NSMutableArray array];
    if (self.isTooShort)
        last = @[];
    else if (_before)
        [self clearAt:_before->end];
    _before = nil;
    return [last arrayByAddingObjectsFromArray:_out];
}
@end

#pragma mark Reading

typedef struct {
    unichar character; /* 0: nothing */
    uint8_t color;     /* bits as colours have them: red 1, green 2, blue 4 */
    BOOL italic, underlined;
    uint8_t background, alpha; /* the alpha in halves */
} Cell;

/* Text on a row, for as long as it is there. */
@interface AVFShownCaption : NSObject {
@public
    CMTime start, end;
    int row, column, length;
    Cell cells[Columns];
    CaptionMode mode;
    int rolls, base;
}
@end
@implementation AVFShownCaption
@end

static CGColorRef
copy_color(uint8_t bits, CGFloat alpha)
{
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGColorRef color = CGColorCreate(space, (CGFloat[]){bits & 1, bits >> 1 & 1, bits >> 2 & 1, alpha});
    CGColorSpaceRelease(space);
    return color;
}

@implementation AVFCaptionDecoder {
    Cell _shown[Rows][Columns], _hidden[Rows][Columns];
    CaptionMode _mode;
    BOOL _off;           /* in a text service, or data about the programme */
    int _row, _column, _rolls;
    Cell _style;
    uint16_t _last;
    NSMutableArray<AVFShownCaption *> *_live, *_all;
    CMTime _now;
}

- (instancetype)init
{
    if ((self = [super init])) {
        _live = [NSMutableArray array];
        _all = [NSMutableArray array];
        _row = Rows - 1;
        _rolls = 2;
        _style = (Cell){0, 7, NO, NO, 0, 2};
    }
    return self;
}

- (Cell *)line { return _mode == PopOn ? _hidden[_row] : _shown[_row]; }

/* What is shown has changed: which captions go on, which are over, and which are new. */
- (void)look
{
    NSMutableArray<AVFShownCaption *> *live = [NSMutableArray array];
    for (int r = 0; r < Rows; r++)
        for (int c = 0; c < Columns; c++) {
            int from = c;
            while (c < Columns && _shown[r][c].character)
                c++;
            if (c == from)
                continue;
            AVFShownCaption *caption = nil;
            for (AVFShownCaption *old in _live)
                if (old->row == r && old->column < c && old->column + old->length >= from && ![live containsObject:old]) {
                    caption = old;
                    break;
                }
            if (!caption) {
                caption = [AVFShownCaption new];
                caption->start = _now;
                caption->end = kCMTimeInvalid;
                caption->mode = _mode;
                [_all addObject:caption];
            }
            caption->row = r;
            caption->column = from;
            caption->length = c - from;
            memcpy(caption->cells, _shown[r] + from, (size_t)(c - from) * sizeof(Cell));
            [live addObject:caption];
        }
    for (AVFShownCaption *old in _live)
        if (![live containsObject:old])
            old->end = _now;
    _live = live;
    for (AVFShownCaption *c in _live)
        if (c->mode == Rolling && _mode == Rolling)
            c->rolls = _rolls, c->base = _row;
}

- (void)erase
{
    memset(_shown, 0, sizeof _shown);
    [self look];
}

- (void)character:(unichar)c
{
    if (_off)
        return;
    Cell cell = _style;
    cell.character = c;
    self.line[_column] = cell;
    if (_column < Columns - 1)
        _column++;
    if (_mode != PopOn)
        [self look];
}

- (void)back
{
    if (_column > 0)
        _column--;
    if (!_off)
        self.line[_column].character = 0;
}

- (void)rollTo:(int)row
{
    /* (the rows that roll move with their last) */
    if (row != _row && _mode == Rolling) {
        Cell moved[Rows][Columns];
        memset(moved, 0, sizeof moved);
        for (int i = 0; i < _rolls; i++)
            if (_row - i >= 0 && row - i >= 0)
                memcpy(moved[row - i], _shown[_row - i], sizeof moved[0]);
        memcpy(_shown, moved, sizeof moved);
        for (AVFShownCaption *c in _live)
            c->row += row - _row;
    }
    _row = row;
}

- (void)control:(uint16_t)code
{
    if (code != Text && code != TextOn && code != LoadCaption && !(code >= RollUp2 && code <= RollUp4) && code != PaintOn && _off && code != EraseShown && code != EndCaption)
        return;
    switch (code) {
    case LoadCaption:
        _off = NO;
        _mode = PopOn;
        break;
    case Backspace:
        [self back];
        break;
    case DeleteToEnd:
        memset(self.line + _column, 0, (size_t)(Columns - _column) * sizeof(Cell));
        break;
    case RollUp2: case RollUp2 + 1: case RollUp4:
        _off = NO;
        if (_mode != Rolling) {
            _mode = Rolling;
            memset(_hidden, 0, sizeof _hidden);
            _row = Rows - 1;
            _column = 0;
            [self erase];
        }
        _rolls = code - RollUp2 + 2;
        break;
    case PaintOn:
        _off = NO;
        _mode = Painted;
        break;
    case Text: case TextOn:
        _off = YES;
        break;
    case EraseShown:
        [self erase];
        break;
    case EraseHidden:
        memset(_hidden, 0, sizeof _hidden);
        break;
    case Return:
        if (_mode != Rolling)
            break;
        for (int r = 0; r < Rows; r++) {
            BOOL rolling = r > _row - _rolls && r < _row;
            if (rolling)
                memcpy(_shown[r], _shown[r + 1], sizeof _shown[r]);
            else
                memset(_shown[r], 0, sizeof _shown[r]);
        }
        for (AVFShownCaption *c in _live)
            c->row--;
        for (AVFShownCaption *c in [_live copy])
            if (c->row <= _row - _rolls || c->row < 0) {
                c->end = _now;
                [_live removeObject:c];
            }
        _column = 0;
        _style = (Cell){0, 7, NO, NO, 0, 2};
        [self look];
        break;
    case EndCaption:
        _off = NO;
        memcpy(_shown, _hidden, sizeof _shown);
        memset(_hidden, 0, sizeof _hidden);
        for (AVFShownCaption *c in _live)
            c->end = _now;
        [_live removeAllObjects];
        _mode = PopOn;
        [self look];
        break;
    default:
        break;
    }
    if (code == Backspace || code == DeleteToEnd)
        if (_mode != PopOn)
            [self look];
}

- (void)color:(int)code underlined:(BOOL)underlined
{
    static const uint8_t bits[7] = {7, 2, 4, 6, 1, 3, 5};
    if (code == 7)
        _style.italic = YES;
    else
        _style.color = bits[code], _style.italic = NO;
    _style.underlined = underlined;
}

- (void)word:(uint16_t)word
{
    uint8_t a = word >> 8 & 0x7F, b = word & 0x7F;
    if (a >= 1 && a < 0x10) { /* (about the programme, until captions go on) */
        _off = YES;
        return;
    }
    if (a >= 0x20 || a == 0) {
        _last = 0;
        for (int i = 0; i < 2; i++) {
            uint8_t c = i ? b : a;
            if (c < 0x20)
                continue;
            unichar character = c;
            for (size_t k = 0; k < sizeof basics / sizeof *basics; k++)
                if (basics[k].code == c)
                    character = basics[k].character;
            [self character:character];
        }
        return;
    }
    uint16_t code = (uint16_t)((a & 0x17) << 8 | b); /* (whichever of two channels) */
    if (code == _last) {
        _last = 0;
        return;
    }
    _last = code;
    a &= 0x17;
    if (b >= 0x40) {
        int row = -1;
        for (int r = 0; r < Rows; r++)
            if (rowCodes[r] == (code & 0xFF60))
                row = r;
        if (row < 0 || _off)
            return;
        [self rollTo:row];
        _style = (Cell){0, 7, NO, NO, 0, 2};
        _column = 0;
        if (b & 0x10)
            _column = (b >> 1 & 7) * 4, _style.underlined = b & 1;
        else
            [self color:b >> 1 & 7 underlined:b & 1];
    } else if (a == 0x11 && b >= 0x30) {
        unichar c = specials[b & 0xF];
        if (c)
            [self character:c];
        else if (_column < Columns - 1)
            _column++;
    } else if (a == 0x11 && b >= 0x20)
        [self color:b >> 1 & 7 underlined:b & 1];
    else if ((a == 0x12 || a == 0x13) && b >= 0x20) {
        [self back];
        [self character:extended[(b - 0x20) + (a == 0x13 ? 32 : 0)]];
    } else if ((a == 0x14 || a == 0x15) && b >= 0x20 && b < 0x30)
        [self control:(uint16_t)(0x1400 | b)];
    else if (a == 0x17 && b > 0x20 && b < 0x24)
        _column = MIN(_column + b - 0x20, Columns - 1);
    else if (a == 0x10 && b >= 0x20 && b < 0x30) {
        static const uint8_t bits[8] = {7, 2, 4, 6, 1, 3, 5, 0};
        [self back];
        _style.background = bits[b >> 1 & 7];
        _style.alpha = b & 1 ? 1 : 2;
    } else if (code == Transparent) {
        [self back];
        _style.background = 0;
        _style.alpha = 0;
    } else if (a == 0x17 && (b == 0x2E || b == 0x2F)) {
        [self back];
        _style.color = 0;
        _style.italic = NO;
        _style.underlined = b & 1;
    }
}

- (void)addSampleData:(NSData *)data at:(CMTime)time
{
    const uint8_t *p = data.bytes;
    for (size_t at = 0; at + 8 <= data.length;) {
        size_t n = (size_t)p[at] << 24 | (size_t)p[at + 1] << 16 | (size_t)p[at + 2] << 8 | p[at + 3];
        if (n < 8 || n > data.length - at)
            return;
        if (!memcmp(p + at + 4, "cdat", 4))
            for (size_t i = 0; i + 1 < n - 8; i += 2) {
                _now = CMTimeAdd(CMTimeConvertScale(time, AVFCaptionScale, kCMTimeRoundingMethod_RoundHalfAwayFromZero), CMTimeMake((int64_t)(i / 2) * AVFCaptionFrame, AVFCaptionScale));
                [self word:(uint16_t)(p[at + 8 + i] << 8 | p[at + 9 + i])];
            }
        at += n;
    }
}

- (AVCaption *)captionFrom:(AVFShownCaption *)c to:(CMTime)end
{
    NSMutableString *text = [NSMutableString string];
    for (int i = 0; i < c->length; i++)
        [text appendFormat:@"%C", c->cells[i].character];
    CMTime over = CMTIME_IS_VALID(c->end) ? c->end : end;
    BOOL rolls = c->mode == Rolling;
    AVCaptionPoint origin = AVCaptionPointMake(AVCaptionDimensionMake(c->column + 1, AVCaptionUnitsTypeCells), AVCaptionDimensionMake((rolls ? c->base : c->row) + 1, AVCaptionUnitsTypeCells));
    AVCaptionSize size = AVCaptionSizeMake(AVCaptionDimensionMake(0, AVCaptionUnitsTypeUnspecified), AVCaptionDimensionMake(rolls ? c->rolls : 1, AVCaptionUnitsTypeCells));
    AVCaptionRegion *region = [[AVCaptionRegion alloc] initWithFinchIdentifier:nil origin:origin size:size scroll:rolls ? AVCaptionRegionScrollRollUp : AVCaptionRegionScrollNone
                                                                      alignment:AVCaptionRegionDisplayAlignmentBefore writingMode:AVCaptionRegionWritingModeLeftToRightAndTopToBottom];
    AVMutableCaption *styled = [[AVMutableCaption alloc] initWithText:text timeRange:CMTimeRangeFromTimeToTime(c->start, over)];
    for (int from = 0, to; from < c->length; from = to) {
        Cell s = c->cells[from];
        for (to = from + 1; to < c->length; to++) {
            Cell t = c->cells[to];
            if (t.color != s.color || t.italic != s.italic || t.underlined != s.underlined || t.background != s.background || t.alpha != s.alpha)
                break;
        }
        NSRange range = NSMakeRange((NSUInteger)from, (NSUInteger)(to - from));
        CGColorRef color = copy_color(s.color, 1), back = copy_color(s.background, s.alpha / 2.);
        [styled setTextColor:color inRange:range];
        [styled setBackgroundColor:back inRange:range];
        CGColorRelease(color);
        CGColorRelease(back);
        [styled setFontStyle:s.italic ? AVCaptionFontStyleItalic : AVCaptionFontStyleNormal inRange:range];
        [styled setDecoration:s.underlined ? AVCaptionDecorationUnderline : AVCaptionDecorationNone inRange:range];
    }
    styled.region = region;
    if (c->mode != PopOn)
        styled.animation = AVCaptionAnimationCharacterReveal;
    return [styled copy];
}

- (NSArray<AVCaptionGroup *> *)groupsFrom:(CMTime)start to:(CMTime)end
{
    NSMutableArray<AVCaption *> *captions = [NSMutableArray array];
    NSMutableArray<NSValue *> *times = [NSMutableArray arrayWithObjects:[NSValue valueWithCMTime:start], [NSValue valueWithCMTime:end], nil];
    for (AVFShownCaption *c in _all) {
        AVCaption *caption = [self captionFrom:c to:end];
        if (CMTimeCompare(caption.timeRange.duration, kCMTimeZero) <= 0)
            continue;
        [captions addObject:caption];
        [times addObject:[NSValue valueWithCMTime:caption.timeRange.start]];
        [times addObject:[NSValue valueWithCMTime:CMTimeRangeGetEnd(caption.timeRange)]];
    }
    [times sortUsingComparator:^NSComparisonResult(NSValue *a, NSValue *b) { return (NSComparisonResult)CMTimeCompare(a.CMTimeValue, b.CMTimeValue); }];
    NSMutableArray *groups = [NSMutableArray array];
    for (NSUInteger i = 0; i + 1 < times.count; i++) {
        CMTimeRange range = CMTimeRangeFromTimeToTime(times[i].CMTimeValue, times[i + 1].CMTimeValue);
        if (CMTimeCompare(range.duration, kCMTimeZero) <= 0 || CMTimeCompare(range.start, start) < 0 || CMTimeCompare(range.start, end) >= 0)
            continue;
        NSMutableArray *here = [NSMutableArray array];
        for (AVCaption *c in captions)
            if (CMTimeRangeContainsTime(c.timeRange, range.start))
                [here addObject:c];
        [groups addObject:[[AVCaptionGroup alloc] initWithFinchCaptions:here timeRange:range]];
    }
    return groups;
}
@end

#pragma mark Scenarist's files

NSString *const AVFScenaristHeader = @"Scenarist_SCC V1.0\r\n\r\n";

/* (the times count every frame) */
NSString *
AVFScenaristLine(int64_t frame, NSData *sample)
{
    frame = MAX(frame, 0);
    NSMutableString *line = [NSMutableString stringWithFormat:@"%02lld:%02lld:%02lld:%02lld\t", frame / 108000, frame / 1800 % 60, frame / 30 % 60, frame % 30];
    const uint8_t *p = sample.bytes;
    BOOL first = YES;
    for (size_t at = 0; at + 8 <= sample.length;) {
        size_t n = (size_t)p[at] << 24 | (size_t)p[at + 1] << 16 | (size_t)p[at + 2] << 8 | p[at + 3];
        if (n < 8 || n > sample.length - at)
            break;
        if (!memcmp(p + at + 4, "cdat", 4))
            for (size_t i = 0; i + 1 < n - 8; i += 2, first = NO)
                [line appendFormat:@"%s%02x%02x", first ? "" : " ", p[at + 8 + i], p[at + 9 + i]];
        at += n;
    }
    [line appendString:@"\r\n\r\n"];
    return line;
}

/* "hh:mm:ss:ff", or ";ff" for times that leave out numbers to go with the clock. -1 if it isn't one. */
static int64_t
scenarist_frame(NSString *time)
{
    if (time.length != 11)
        return -1;
    int part[4];
    for (NSUInteger i = 0; i < 4; i++) {
        unichar a = [time characterAtIndex:i * 3], b = [time characterAtIndex:i * 3 + 1];
        if (a < '0' || a > '9' || b < '0' || b > '9')
            return -1;
        part[i] = (a - '0') * 10 + b - '0';
    }
    int64_t minutes = part[0] * 60 + part[1], frame = (minutes * 60 + part[2]) * 30 + part[3] % 30;
    if ([time characterAtIndex:8] == ';')
        frame -= 2 * (minutes - minutes / 10);
    return frame;
}

@implementation AVFMovie (Scenarist)

+ (BOOL)isScenarist:(NSData *)data
{
    const char *p = data.bytes;
    size_t n = data.length, i = 0;
    while (i < n && isspace((uint8_t)p[i]))
        i++;
    return n - i >= 18 && !memcmp(p + i, "Scenarist_SCC V1.0", 18);
}

/* Each service in it is a track. */
+ (instancetype)movieWithScenarist:(NSData *)data URL:(NSURL *)url
{
    NSString *text = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] ?: [[NSString alloc] initWithData:data encoding:NSISOLatin1StringEncoding];
    AVFMovie *m = [AVFMovie new];
    NSMutableData *bytes = [NSMutableData data];
    m->rate = 1;
    m->volume = 1;
    m->matrix = CGAffineTransformIdentity;
    m->tracks = [NSMutableArray array];
    m->userData = [NSMutableArray array];
    m->metadata = [NSMutableArray array];
    m->timescale = AVFCaptionScale;

    NSMutableArray<NSNumber *> *services = [NSMutableArray array];
    NSMutableDictionary<NSNumber *, NSMutableArray<AVFCaptionRun *> *> *runs = [NSMutableDictionary dictionary];
    NSCharacterSet *space = NSCharacterSet.whitespaceCharacterSet;
    int64_t next = 0;
    int field = 0, service = 0;
    for (NSString *line in [text componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet]) {
        NSMutableArray<NSString *> *parts = [[line componentsSeparatedByCharactersInSet:space] mutableCopy];
        [parts removeObject:@""];
        int64_t frame = parts.count > 1 ? scenarist_frame(parts[0]) : -1;
        if (frame < 0)
            continue;
        frame = MAX(frame, next);
        AVFCaptionRun *run = nil;
        int ran = -1;
        for (NSUInteger i = 1; i < parts.count; i++, frame++) {
            unsigned word = 0;
            int used = 0;
            if (parts[i].length != 4 || sscanf(parts[i].UTF8String, "%4x%n", &word, &used) != 1 || used != 4)
                word = 0x8080;
            uint8_t a = word >> 8 & 0x7F, b = word & 0x7F;
            if (a >= 0x10 && a < 0x20) {
                if ((a & 0x16) == 0x14 && b >= 0x20 && b < 0x30)
                    field = a & 1;
                service = field << 1 | (a >> 3 & 1);
            }
            if (service != ran) {
                NSNumber *key = @(service);
                if (!runs[key]) {
                    runs[key] = [NSMutableArray array];
                    [services addObject:key];
                }
                run = [AVFCaptionRun new];
                run->frame = frame;
                run->words = [NSMutableData data];
                [runs[key] addObject:run];
                ran = service;
            }
            uint16_t w = (uint16_t)word;
            [run->words appendBytes:&w length:2];
        }
        next = frame;
    }
    for (NSNumber *key in services) {
        AVFTrack *t = [AVFTrack new];
        t->trackID = (uint32_t)m->tracks.count + 1;
        t->handler = 'clcp';
        t->flags = 1;
        t->matrix = CGAffineTransformIdentity;
        t->selfContained = YES;
        t->soundFile = YES; /* (read as sound's are) */
        t->storedDescriptions = [NSMutableArray arrayWithObject:NSNull.null];
        t->files = [NSMutableArray array];
        t->userData = [NSMutableArray array];
        t->metadata = [NSMutableArray array];
        t->trackAssociationTypes = [NSMutableArray array];
        t->trackReferences = [NSMutableDictionary dictionary];
        t->timescale = AVFCaptionScale;
        t->grown = t->grownMedia = kCMTimeInvalid;
        CMFormatDescriptionRef description = NULL;
        CMFormatDescriptionCreate(NULL, kCMMediaType_ClosedCaption, kCMClosedCaptionFormatType_CEA608, NULL, &description);
        t->formatDescriptions = [NSMutableArray arrayWithObject:CFBridgingRelease(description)];
        NSArray<AVFCaptionRun *> *mine = runs[key];
        t->sampleCount = mine.count;
        t->samples = calloc(mine.count, sizeof *t->samples);
        for (NSUInteger i = 0; i < mine.count; i++) {
            NSData *sample = mine[i].sampleData;
            int64_t start = mine[i]->frame, end = i + 1 < mine.count ? mine[i + 1]->frame : start + (int64_t)mine[i]->words.length / 2;
            t->samples[i] = (AVFSample){.offset = bytes.length, .size = (uint32_t)sample.length, .duration = (uint32_t)((end - start) * AVFCaptionFrame), .decodeTime = start * AVFCaptionFrame,
                                        .chunkOffset = bytes.length, .chunkLength = sample.length, .chunkIndex = (uint32_t)i, .chunkSampleCount = 1, .sync = true};
            t->totalBytes += sample.length;
            t->mediaDuration = t->duration = (uint64_t)(end * AVFCaptionFrame);
            [bytes appendData:sample];
        }
        m->duration = MAX(m->duration, t->duration);
        [m->tracks addObject:t];
    }
    (void)url;
    m->data = bytes;
    m->grown = m->durationHint = kCMTimeInvalid;
    return m;
}
@end
