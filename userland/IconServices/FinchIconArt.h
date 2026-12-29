/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Finch's generic icons, in Fieldwork's style (docs/design/FIELDWORK.md, "Icons"): a buff
 * archival folder, a sheet of paper, a drive of slate, an app's sheet of tools, a wire
 * basket for the Trash and Settings' machined dial. Drawn with y up, in a square, sharp from 16 pixels on; the same by
 * day and by night, so each has an outline of its own. IconServices, AppKit and Files draw
 * them.
 */
#ifndef FINCH_ICON_ART_H
#define FINCH_ICON_ART_H

#include <CoreGraphics/CoreGraphics.h>
#include <math.h>
#include <stdbool.h>

typedef enum {
    FinchArtApplication,
    FinchArtDocument,
    FinchArtFolder,
    FinchArtVolume,
    FinchArtTrash,
    FinchArtTrashFull,
    FinchArtDial,
} FinchArt;

static inline void
finch_art_color(CGContextRef c, uint32_t rgb, CGFloat alpha)
{
    CGFloat r = (rgb >> 16) / 255., g = (rgb >> 8 & 255) / 255., b = (rgb & 255) / 255.;
    CGContextSetRGBFillColor(c, r, g, b, alpha);
    CGContextSetRGBStrokeColor(c, r, g, b, alpha);
}

/* A shape through points of a 100 x 100 square, its corners rounded a little. */
static inline void
finch_art_shape(CGContextRef c, CGRect sq, CGFloat round, int n, const CGFloat *xy)
{
    CGFloat u = sq.size.width / 100;
#define P(i) CGRectGetMinX(sq) + xy[2 * ((i) % n)] * u, CGRectGetMinY(sq) + xy[2 * ((i) % n) + 1] * u
    CGPoint a = {P(0)}, b = {P(n - 1)};
    CGContextBeginPath(c);
    CGContextMoveToPoint(c, (a.x + b.x) / 2, (a.y + b.y) / 2);
    for (int i = 0; i < n; i++)
        CGContextAddArcToPoint(c, P(i), P(i + 1), round * u);
#undef P
    CGContextClosePath(c);
}
#define FINCH_ART_SHAPE(c, sq, round, ...)                                      \
    do {                                                                        \
        const CGFloat pts_[] = {__VA_ARGS__};                                   \
        finch_art_shape(c, sq, round, (int)(sizeof pts_ / sizeof pts_[0] / 2), pts_); \
    } while (0)

static inline void
finch_art_bar(CGContextRef c, CGRect sq, CGFloat x, CGFloat y, CGFloat w, CGFloat h)
{
    CGFloat u = sq.size.width / 100;
    CGContextFillRect(c, CGRectMake(CGRectGetMinX(sq) + x * u, CGRectGetMinY(sq) + y * u, w * u, h * u));
}

static inline void
finch_art_filled(CGContextRef c, uint32_t fill, uint32_t line, CGFloat width)
{
    CGPathRef p = CGContextCopyPath(c);
    finch_art_color(c, fill, 1);
    CGContextFillPath(c);
    CGContextAddPath(c, p);
    finch_art_color(c, line, 1);
    CGContextSetLineWidth(c, width);
    CGContextStrokePath(c);
    CGPathRelease(p);
}

static inline void
FinchDrawIconArt(CGContextRef c, FinchArt art, CGRect sq)
{
    CGFloat u = sq.size.width / 100, line = u * 1.6;
    /* (a hairline would vanish in the small ones) */
    CGFloat device = CGContextConvertSizeToDeviceSpace(c, CGSizeMake(1, 0)).width;
    if (device > 0 && line * device < 1)
        line = 1 / device;
    bool small = device > 0 && sq.size.width * device < 40;
    CGContextSaveGState(c);
    CGContextSetLineJoin(c, kCGLineJoinRound);
    switch (art) {
    case FinchArtFolder:
        FINCH_ART_SHAPE(c, sq, 3, 8, 16, 92, 16, 92, 76, 46, 76, 39, 85, 8, 85); /* the back, with its tab */
        finch_art_filled(c, 0xB99F66, 0x7A673A, line);
        if (!small) {
            FINCH_ART_SHAPE(c, sq, 1, 14, 30, 86, 30, 86, 72, 14, 72); /* what is in it */
            finch_art_filled(c, 0xFAF9F5, 0xA9A48F, line / 2);
        }
        FINCH_ART_SHAPE(c, sq, 3, 8, 16, 92, 16, 92, small ? 66 : 65, 8, small ? 66 : 65);
        finch_art_filled(c, 0xDDC893, 0x7A673A, line);
        finch_art_color(c, 0xF1E4BF, 1);
        finch_art_bar(c, sq, 10, small ? 60 : 62, 80, small ? 4 : 1.8);
        if (!small) {
            FINCH_ART_SHAPE(c, sq, 1, 30, 32, 70, 32, 70, 49, 30, 49); /* the label */
            finch_art_filled(c, 0xF6F2E4, 0x7A673A, line / 2);
            finch_art_color(c, 0x5E5233, 1);
            finch_art_bar(c, sq, 36, 42, 28, 2);
            finch_art_bar(c, sq, 36, 37, 18, 2);
        }
        break;
    case FinchArtDocument:
        FINCH_ART_SHAPE(c, sq, 1.5, 20, 8, 80, 8, 80, 72, 62, 92, 20, 92);
        finch_art_filled(c, 0xFAF9F5, 0x767E78, line);
        FINCH_ART_SHAPE(c, sq, 0.1, 62, 92, 62, 72, 80, 72);
        finch_art_filled(c, 0xDCDDD4, 0x767E78, line);
        finch_art_color(c, 0x9BA39C, 1);
        for (int i = 0; i < (small ? 3 : 5); i++)
            finch_art_bar(c, sq, 30, small ? 22 + 16 * i : 20 + 10 * i, i == 0 ? 24 : 40, small ? 5 : 2.6);
        break;
    case FinchArtVolume:
        FINCH_ART_SHAPE(c, sq, 4, 8, 24, 92, 24, 92, 48, 80, 76, 20, 76, 8, 48);
        finch_art_filled(c, 0xB9BFB7, 0x4C554F, line);
        FINCH_ART_SHAPE(c, sq, 4, 8, 24, 92, 24, 92, 48, 8, 48);
        finch_art_filled(c, 0x8C958E, 0x4C554F, line);
        finch_art_color(c, 0xE3E5DE, 1);
        finch_art_bar(c, sq, 16, 34, small ? 36 : 44, small ? 5 : 2.6);
        finch_art_color(c, 0x8DD5A0, 1);
        finch_art_bar(c, sq, 76, 32, small ? 10 : 7, small ? 9 : 7);
        break;
    case FinchArtApplication:
        FINCH_ART_SHAPE(c, sq, 5, 11, 11, 89, 11, 89, 89, 11, 89);
        finch_art_filled(c, 0xEDEBE2, 0x5A635D, line);
        finch_art_color(c, 0x3D7058, 1); /* a sheet's head, a list and a dial */
        finch_art_bar(c, sq, 20, 70, 60, small ? 9 : 8);
        finch_art_color(c, 0x3A413C, 1);
        for (int i = 0; i < 3; i++)
            finch_art_bar(c, sq, 20, 24 + 13 * i, i == 1 ? 18 : 25, small ? 5 : 3.2);
        CGContextSetLineWidth(c, small ? line : 3.2 * u);
        CGContextStrokeEllipseInRect(c, CGRectMake(CGRectGetMinX(sq) + 55 * u, CGRectGetMinY(sq) + 25 * u, 24 * u, 24 * u));
        CGContextMoveToPoint(c, CGRectGetMinX(sq) + 67 * u, CGRectGetMinY(sq) + 37 * u);
        CGContextAddLineToPoint(c, CGRectGetMinX(sq) + 73 * u, CGRectGetMinY(sq) + 43 * u);
        CGContextStrokePath(c);
        break;
    case FinchArtDial: {
        CGPoint mid = {CGRectGetMidX(sq), CGRectGetMidY(sq)};
#define DISC(r) CGContextBeginPath(c), CGContextAddEllipseInRect(c, CGRectMake(mid.x - (r) * u, mid.y - (r) * u, 2 * (r) * u, 2 * (r) * u))
        DISC(43); /* the plate, with its marks */
        finch_art_filled(c, 0xEDEBE2, 0x4C554F, line);
        finch_art_color(c, 0x3A413C, 1);
        for (int i = 0; i <= 10; i += small ? 5 : 1) {
            CGFloat a = (225 - 27 * i) * M_PI / 180, in = i % 5 ? 36.5 : 34;
            CGContextSetLineWidth(c, small ? line : (i % 5 ? 1.6 : 2.8) * u);
            CGContextMoveToPoint(c, mid.x + cos(a) * in * u, mid.y + sin(a) * in * u);
            CGContextAddLineToPoint(c, mid.x + cos(a) * 40 * u, mid.y + sin(a) * 40 * u);
            CGContextStrokePath(c);
        }
        if (small) {
            DISC(29);
            finch_art_filled(c, 0x8C958E, 0x4C554F, line);
        } else {
            DISC(31);
            finch_art_filled(c, 0x8C958E, 0x4C554F, line);
            CGContextSetLineWidth(c, 0.9 * u); /* the knob's milled edge */
            for (int i = 0; i < 60; i++) {
                CGFloat a = i * M_PI / 30;
                CGContextMoveToPoint(c, mid.x + cos(a) * 26 * u, mid.y + sin(a) * 26 * u);
                CGContextAddLineToPoint(c, mid.x + cos(a) * 30.5 * u, mid.y + sin(a) * 30.5 * u);
            }
            finch_art_color(c, 0x5A635D, 1);
            CGContextStrokePath(c);
            DISC(25);
            finch_art_filled(c, 0xB9BFB7, 0x5A635D, line / 2);
            DISC(22.5);
            finch_art_filled(c, 0xCDD1C9, 0xE3E5DE, line / 2);
        }
        CGContextSetLineCap(c, kCGLineCapButt); /* where it's set */
        finch_art_color(c, 0x3D7058, 1);
        CGContextSetLineWidth(c, (small ? 11 : 5) * u);
        CGContextMoveToPoint(c, mid.x + (small ? 4 : 8) * u * .7071, mid.y + (small ? 4 : 8) * u * .7071);
        CGContextAddLineToPoint(c, mid.x + 28 * u * .7071, mid.y + 28 * u * .7071);
        CGContextStrokePath(c);
#undef DISC
        break;
    }
    case FinchArtTrash:
    case FinchArtTrashFull:
        if (art == FinchArtTrashFull) {
            FINCH_ART_SHAPE(c, sq, 2, 24, 66, 40, 96, 58, 84, 74, 92, 80, 66);
            finch_art_filled(c, 0xFAF9F5, 0x767E78, line);
        }
        FINCH_ART_SHAPE(c, sq, 3, 26, 8, 74, 8, 84, 72, 16, 72);
        finch_art_filled(c, 0xA7AFA8, 0x4C554F, line);
        CGContextSetLineWidth(c, line);
        for (int i = 1; i < (small ? 3 : 5); i++) {
            CGFloat t = i / (small ? 3. : 5.);
            CGContextMoveToPoint(c, CGRectGetMinX(sq) + (16 + 68 * t) * u, CGRectGetMinY(sq) + 70 * u);
            CGContextAddLineToPoint(c, CGRectGetMinX(sq) + (26 + 48 * t) * u, CGRectGetMinY(sq) + 10 * u);
            CGContextStrokePath(c);
        }
        FINCH_ART_SHAPE(c, sq, 2, 11, 68, 89, 68, 89, 77, 11, 77);
        finch_art_filled(c, 0xD3D7CF, 0x4C554F, line);
        break;
    }
    CGContextRestoreGState(c);
}

#endif
