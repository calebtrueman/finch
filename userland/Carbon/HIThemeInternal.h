// SPDX-License-Identifier: MIT OR Apache-2.0
/* What HITheme's answers (HITheme.m) and its drawing (HIThemeDraw.m) share. */
#ifndef HITHEME_INTERNAL_H
#define HITHEME_INTERNAL_H

#include <ApplicationServices/ApplicationServices.h>
#include <HIToolbox/HITheme.h>

#define PRIVATE __attribute__((visibility("hidden")))

enum { kContentArea, kBackgroundArea, kShapeArea, kLabelArea };
/* False if a control of this kind has no such area. */
PRIVATE bool ThemeButtonArea(CGRect bounds, ThemeButtonKind kind, ThemeButtonAdornment adornment, int area, CGRect *out);
PRIVATE bool ThemeButtonKindIsKnown(ThemeButtonKind kind);

typedef struct {
    bool known;
    bool across;
    enum { kBar, kSlider, kProgress, kRelevance } family;
    int size; /* 0 medium, 1 small, 2 mini */
    CGRect whole, bounds, drag;
    CGRect thumb;             /* the shape's extent (empty if there is none) */
    CGRect before, on, after; /* the parts 22, 129 and 23 */
    CGRect up, down;          /* 20 and 21 */
} Track;
PRIVATE Track ThemeTrack(const HIThemeTrackDrawInfo *info);

typedef struct {
    bool known;
    CGRect frame;             /* all of it */
    CGRect bar, title, label; /* (empty if there are none) */
    CGRect close, collapse, zoom, toolbar, grow;
    int corner; /* how round the top is: 0 square, 1 rounded */
    bool small; /* a utility window */
} Frame;
PRIVATE Frame ThemeFrame(CGRect content, ThemeWindowType type, ThemeWindowAttributes attributes, CGFloat title_height, CGFloat title_width);

PRIVATE HIMutableShapeRef ThemeRoundedShape(CGRect r, CGFloat radius, int corners); /* 1 above, 2 below, 3 both */
PRIVATE bool ThemeFill(CGContextRef cg, ThemeBrush brush, bool stroke);
PRIVATE CTFontRef ThemeCopyFont(ThemeFontID id, CTFontRef own);

#endif
