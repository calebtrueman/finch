/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* Writing the boxes of QuickTime and ISO base media files. */
#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>

@class AVMetadataItem;

static inline void
w8(NSMutableData *d, uint32_t v)
{
    uint8_t b = (uint8_t)v;
    [d appendBytes:&b length:1];
}

static inline void
w16(NSMutableData *d, uint32_t v)
{
    uint8_t b[2] = {(uint8_t)(v >> 8), (uint8_t)v};
    [d appendBytes:b length:2];
}

static inline void
w32(NSMutableData *d, uint32_t v)
{
    uint8_t b[4] = {(uint8_t)(v >> 24), (uint8_t)(v >> 16), (uint8_t)(v >> 8), (uint8_t)v};
    [d appendBytes:b length:4];
}

static inline void
w64(NSMutableData *d, uint64_t v)
{
    w32(d, (uint32_t)(v >> 32));
    w32(d, (uint32_t)v);
}

static inline uint16_t
writer_language_code(NSString *language)
{
    if (language.length != 3) return 0x55C4; /* und */
    unichar a = [language characterAtIndex:0], b = [language characterAtIndex:1], c = [language characterAtIndex:2];
    if (a >= 'A' && a <= 'Z') a += 'a' - 'A';
    if (b >= 'A' && b <= 'Z') b += 'a' - 'A';
    if (c >= 'A' && c <= 'Z') c += 'a' - 'A';
    if (a < 'a' || a > 'z' || b < 'a' || b > 'z' || c < 'a' || c > 'z') return 0x55C4;
    return (uint16_t)(((a - 0x60) << 10) | ((b - 0x60) << 5) | (c - 0x60));
}

static inline NSData *
box(uint32_t type, NSData *body)
{
    NSMutableData *d = [NSMutableData data];
    w32(d, (uint32_t)(8 + body.length));
    w32(d, type);
    [d appendData:body];
    return d;
}

static inline NSData *
boxes(uint32_t type, NSArray<NSData *> *children)
{
    NSMutableData *body = [NSMutableData data];
    for (NSData *c in children)
        [body appendData:c];
    return box(type, body);
}

static inline NSData *
full_box(uint32_t type, uint32_t versionFlags, void (^fill)(NSMutableData *))
{
    NSMutableData *d = [NSMutableData data];
    w32(d, versionFlags);
    fill(d);
    return box(type, d);
}

static inline void
matrix(NSMutableData *d, CGAffineTransform t)
{
    w32(d, (uint32_t)(int32_t)lround(t.a * 65536)), w32(d, (uint32_t)(int32_t)lround(t.b * 65536)), w32(d, 0);
    w32(d, (uint32_t)(int32_t)lround(t.c * 65536)), w32(d, (uint32_t)(int32_t)lround(t.d * 65536)), w32(d, 0);
    w32(d, (uint32_t)(int32_t)lround(t.tx * 65536)), w32(d, (uint32_t)(int32_t)lround(t.ty * 65536)), w32(d, 0x40000000);
}

static inline NSData *
hdlr_box(BOOL quickTime, uint32_t component, uint32_t subtype, NSString *name)
{
    return full_box('hdlr', 0, ^(NSMutableData *d) {
        w32(d, quickTime ? component : 0);
        w32(d, subtype);
        w32(d, quickTime ? 'appl' : 0);
        /* (media other than pictures and sound have a flag) */
        w32(d, quickTime && component == 'mhlr' && subtype != 'vide' && subtype != 'soun'), w32(d, 0);
        NSData *n = [name dataUsingEncoding:NSUTF8StringEncoding];
        if (quickTime)
            w8(d, (uint32_t)n.length);
        [d appendData:n];
        if (!quickTime)
            w8(d, 0);
    });
}

/* 'meta' and 'udta' for metadata items in a file's or a track's (AVFMetadataWriting.m). */
NSArray<NSData *> *AVFMetadataBoxes(NSArray<AVMetadataItem *> *metadata, NSString *fileType, BOOL track);
