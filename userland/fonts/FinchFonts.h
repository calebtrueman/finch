/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Shared by CoreText's and CoreGraphics' font registries: where installed
 * fonts are looked for, and Apple's font names with the fonts Finch ships in
 * their place (userland/fonts/build.sh).
 *
 * Font directories: /System/Library/Fonts, /Library/Fonts and
 * ~/Library/Fonts, as on macOS. FINCH_FONT_DIRS, a colon-separated list,
 * replaces them (for running Finch's frameworks on a macOS host against
 * build/root/System/Library/Fonts instead of Apple's fonts); it is ignored in
 * set-id processes.
 *
 * Aliases: a name resolves to an alias only when no installed or
 * registered font has that name, so apps that bundle the real font, or a
 * host with Apple's fonts installed, get the real one. Keys are PostScript,
 * full and family names, compared ignoring case (as CoreText compares font
 * names); values are PostScript names of fonts Finch ships.
 *
 * Only names. No Apple font data is used or shipped.
 */
#ifndef FINCH_FONTS_H
#define FINCH_FONTS_H

#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <unistd.h>
#include <string>
#include <vector>

/* The directories to index for installed fonts, in order. */
static inline std::vector<std::string>
finch_font_dirs(void)
{
    std::vector<std::string> dirs;
    const char *env = issetugid() ? NULL : getenv("FINCH_FONT_DIRS");
    if (env && *env) {
        std::string all(env);
        size_t start = 0;
        while (start <= all.size()) {
            size_t end = all.find(':', start);
            if (end == std::string::npos)
                end = all.size();
            if (end > start)
                dirs.push_back(all.substr(start, end - start));
            start = end + 1;
        }
        return dirs;
    }
    dirs.push_back("/System/Library/Fonts");
    dirs.push_back("/Library/Fonts");
    if (const char *home = getenv("HOME"))
        dirs.push_back(std::string(home) + "/Library/Fonts");
    return dirs;
}

/*
 * The text styles: "UICTFontTextStyle" and a name, macOS's sizes and weights,
 * and how tall their lines are, which their fonts' leading makes up.
 */
struct FinchTextStyle {
    const char *name;
    double size, weight, line;
    bool italic;
};

static inline const struct FinchTextStyle *
finch_text_style(const char *name)
{
    static const struct FinchTextStyle styles[] = {
        {"UICTFontTextStyleTitle0", 26, 0, 32, false},
        {"UICTFontTextStyleTitle1", 22, 0, 26, false},
        {"UICTFontTextStyleTitle2", 17, 0, 22, false},
        {"UICTFontTextStyleTitle3", 15, 0, 20, false},
        {"UICTFontTextStyleHeadline", 13, 0.4, 16, false},
        {"UICTFontTextStyleSubhead", 11, 0, 14, false},
        {"UICTFontTextStyleBody", 13, 0, 16, false},
        {"UICTFontTextStyleCallout", 12, 0, 15, false},
        {"UICTFontTextStyleFootnote", 10, 0, 13, false},
        {"UICTFontTextStyleFootnote2", 10, -0.4, 13, false},
        {"UICTFontTextStyleCaption1", 10, 0, 13, false},
        {"UICTFontTextStyleCaption2", 10, 0.23, 13, false},
        {"UICTFontTextStyleCaption3", 10.5, 0.23, 14, false},
        {"UICTFontTextStyleExtraLargeTitle", 36, 0.4, 42, false},
        {"UICTFontTextStyleExtraLargeTitle2", 28, 0.4, 34, false},
        {"UICTFontTextStyleTitle4", 38, 0, 48, false},
    };
    for (const struct FinchTextStyle &s : styles)
        if (!strcmp(s.name, name))
            return &s;
    return NULL;
}

/* The style a usage asks for, which may have Short or Tall (lines two points less or more), Emphasized
 * and Italic, in that order, before the style's name. */
static inline bool
finch_text_style_for_usage(const char *usage, struct FinchTextStyle *style)
{
    static const char prefix[] = "UICTFontTextStyle";
    if (strncmp(usage, prefix, sizeof prefix - 1))
        return false;
    const char *rest = usage + sizeof prefix - 1;
    auto modifier = [&](const char *word) {
        size_t n = strlen(word);
        if (strncmp(rest, word, n))
            return false;
        rest += n;
        return true;
    };
    double more = modifier("Short") ? -2 : modifier("Tall") ? 2 : 0;
    bool emphasized = modifier("Emphasized"), italic = modifier("Italic");
    const struct FinchTextStyle *s = finch_text_style((std::string(prefix) + rest).c_str());
    if (!s)
        return false;
    *style = *s;
    style->line += more;
    style->italic = italic;
    if (emphasized)
        style->weight = !strncmp(rest, "Title", 5) ? 0.4 : !strcmp(rest, "Headline") ? 0.56 : 0.3;
    return true;
}

/* A name in the table below for the system's font in a design ("", "Rounded", "Mono", "Serif"), a weight and a slant. */
static inline std::string
finch_system_font_name(const std::string &design, double weight, bool italic)
{
    if (design == "Rounded")
        italic = false; /* (it has no italics) */
    if (design == "Mono" || design == "Serif") {
        std::string family = design == "Mono" ? "SFMono-" : ".NewYork-";
        return family + (weight >= 0.3 ? (italic ? "BoldItalic" : "Bold") : (italic ? "RegularItalic" : "Regular"));
    }
    const char *face = weight >= 0.6 ? "Black" : weight >= 0.5 ? "Heavy" : weight >= 0.4 ? "Bold" : weight >= 0.3 ? "Semibold" : weight >= 0.2 ? "Medium"
                     : weight > -0.2 || design == "Rounded" || italic ? "Regular" : weight > -0.5 ? "Light" : weight > -0.7 ? "Thin" : "Ultralight";
    return (design == "Rounded" ? ".SFNSRounded-" : ".SFNS-") + std::string(face) + (italic ? "Italic" : "");
}

struct FinchFontAlias {
    const char *apple, *finch;
};

static const struct FinchFontAlias finch_font_aliases[] = {
    /* Helvetica, Helvetica Neue, Arial: Liberation Sans (Arial's metrics) */
    {"Helvetica", "LiberationSans"},
    {"Helvetica-Light", "LiberationSans"},
    {"Helvetica-Bold", "LiberationSans-Bold"},
    {"Helvetica-Oblique", "LiberationSans-Italic"},
    {"Helvetica-LightOblique", "LiberationSans-Italic"},
    {"Helvetica-BoldOblique", "LiberationSans-BoldItalic"},
    {"Helvetica Bold", "LiberationSans-Bold"},
    {"Helvetica Oblique", "LiberationSans-Italic"},
    {"Helvetica Bold Oblique", "LiberationSans-BoldItalic"},
    {"Helvetica Neue", "LiberationSans"},
    {"HelveticaNeue", "LiberationSans"},
    {"HelveticaNeue-UltraLight", "LiberationSans"},
    {"HelveticaNeue-Thin", "LiberationSans"},
    {"HelveticaNeue-Light", "LiberationSans"},
    {"HelveticaNeue-Medium", "LiberationSans"},
    {"HelveticaNeue-Bold", "LiberationSans-Bold"},
    {"HelveticaNeue-CondensedBold", "LiberationSans-Bold"},
    {"HelveticaNeue-CondensedBlack", "LiberationSans-Bold"},
    {"HelveticaNeue-Italic", "LiberationSans-Italic"},
    {"HelveticaNeue-UltraLightItalic", "LiberationSans-Italic"},
    {"HelveticaNeue-ThinItalic", "LiberationSans-Italic"},
    {"HelveticaNeue-LightItalic", "LiberationSans-Italic"},
    {"HelveticaNeue-MediumItalic", "LiberationSans-Italic"},
    {"HelveticaNeue-BoldItalic", "LiberationSans-BoldItalic"},
    {"Helvetica Neue Bold", "LiberationSans-Bold"},
    {"Helvetica Neue Italic", "LiberationSans-Italic"},
    {"Helvetica Neue Bold Italic", "LiberationSans-BoldItalic"},
    /* Verdana (AppleScript's source styles): Liberation Sans too */
    {"Verdana", "LiberationSans"},
    {"Verdana-Bold", "LiberationSans-Bold"},
    {"Verdana-Italic", "LiberationSans-Italic"},
    {"Verdana-BoldItalic", "LiberationSans-BoldItalic"},
    {"Geneva", "LiberationSans"},
    {"Arial", "LiberationSans"},
    {"ArialMT", "LiberationSans"},
    {"Arial-BoldMT", "LiberationSans-Bold"},
    {"Arial-ItalicMT", "LiberationSans-Italic"},
    {"Arial-BoldItalicMT", "LiberationSans-BoldItalic"},
    {"Arial Bold", "LiberationSans-Bold"},
    {"Arial Italic", "LiberationSans-Italic"},
    {"Arial Bold Italic", "LiberationSans-BoldItalic"},

    /* Times, Times New Roman: Liberation Serif (Times New Roman's metrics) */
    {"Times", "LiberationSerif"},
    {"Times-Roman", "LiberationSerif"},
    {"Times-Bold", "LiberationSerif-Bold"},
    {"Times-Italic", "LiberationSerif-Italic"},
    {"Times-BoldItalic", "LiberationSerif-BoldItalic"},
    {"Times Roman", "LiberationSerif"},
    {"Times Bold", "LiberationSerif-Bold"},
    {"Times Italic", "LiberationSerif-Italic"},
    {"Times Bold Italic", "LiberationSerif-BoldItalic"},
    {"Times New Roman", "LiberationSerif"},
    {"TimesNewRomanPSMT", "LiberationSerif"},
    {"TimesNewRomanPS-BoldMT", "LiberationSerif-Bold"},
    {"TimesNewRomanPS-ItalicMT", "LiberationSerif-Italic"},
    {"TimesNewRomanPS-BoldItalicMT", "LiberationSerif-BoldItalic"},
    {"Times New Roman Bold", "LiberationSerif-Bold"},
    {"Times New Roman Italic", "LiberationSerif-Italic"},
    {"Times New Roman Bold Italic", "LiberationSerif-BoldItalic"},

    /* Courier, Courier New: Liberation Mono (Courier New's metrics) */
    {"Courier", "LiberationMono"},
    {"Courier-Bold", "LiberationMono-Bold"},
    {"Courier-Oblique", "LiberationMono-Italic"},
    {"Courier-BoldOblique", "LiberationMono-BoldItalic"},
    {"Courier Bold", "LiberationMono-Bold"},
    {"Courier Oblique", "LiberationMono-Italic"},
    {"Courier Bold Oblique", "LiberationMono-BoldItalic"},
    {"Courier New", "LiberationMono"},
    {"CourierNewPSMT", "LiberationMono"},
    {"CourierNewPS-BoldMT", "LiberationMono-Bold"},
    {"CourierNewPS-ItalicMT", "LiberationMono-Italic"},
    {"CourierNewPS-BoldItalicMT", "LiberationMono-BoldItalic"},
    {"Courier New Bold", "LiberationMono-Bold"},
    {"Courier New Italic", "LiberationMono-Italic"},
    {"Courier New Bold Italic", "LiberationMono-BoldItalic"},

    /* Menlo and Monaco: DejaVu Sans Mono (Menlo is derived from it) */
    {"Menlo", "DejaVuSansMono"},
    {"Menlo-Regular", "DejaVuSansMono"},
    {"Menlo-Bold", "DejaVuSansMono-Bold"},
    {"Menlo-Italic", "DejaVuSansMono-Oblique"},
    {"Menlo-BoldItalic", "DejaVuSansMono-BoldOblique"},
    {"Menlo Regular", "DejaVuSansMono"},
    {"Menlo Bold", "DejaVuSansMono-Bold"},
    {"Menlo Italic", "DejaVuSansMono-Oblique"},
    {"Menlo Bold Italic", "DejaVuSansMono-BoldOblique"},
    {"Monaco", "DejaVuSansMono"},

    /* SF Mono: Fragment Mono; keep DejaVu for the missing bold faces. */
    {"SF Mono", "FragmentMono-Regular"},
    {"SFMono-Light", "FragmentMono-Regular"},
    {"SFMono-Regular", "FragmentMono-Regular"},
    {"SFMono-Medium", "FragmentMono-Regular"},
    {"SFMono-Semibold", "DejaVuSansMono-Bold"},
    {"SFMono-Bold", "DejaVuSansMono-Bold"},
    {"SFMono-Heavy", "DejaVuSansMono-Bold"},
    {"SFMono-RegularItalic", "FragmentMono-Italic"},
    {"SFMono-BoldItalic", "DejaVuSansMono-BoldOblique"},
    {".AppleSystemUIFontMonospaced", "FragmentMono-Regular"},
    {".SFNSMono-Regular", "FragmentMono-Regular"},
    {"SF Mono Regular", "FragmentMono-Regular"},
    {"SF Mono Italic", "FragmentMono-Italic"},
    {"SF Mono Bold", "DejaVuSansMono-Bold"},
    {"SF Mono Bold Italic", "DejaVuSansMono-BoldOblique"},
    {"SFMono-LightItalic", "FragmentMono-Italic"},
    {"SFMono-MediumItalic", "FragmentMono-Italic"},
    {"SFMono-SemiboldItalic", "DejaVuSansMono-BoldOblique"},
    {"SFMono-HeavyItalic", "DejaVuSansMono-BoldOblique"},
    {".AppleSystemUIFontMonospaced-Regular", "FragmentMono-Regular"},
    {".AppleSystemUIFontMonospaced-Italic", "FragmentMono-Italic"},
    {".AppleSystemUIFontMonospaced-Bold", "DejaVuSansMono-Bold"},
    {".AppleSystemUIFontMonospaced-BoldItalic", "DejaVuSansMono-BoldOblique"},
    {".SFNSMono-RegularItalic", "FragmentMono-Italic"},
    {".SFNSMono-Bold", "DejaVuSansMono-Bold"},
    {".SFNSMono-BoldItalic", "DejaVuSansMono-BoldOblique"},

    /* The system font (SF Pro), Lucida Grande: Inter, weight for weight */
    {".AppleSystemUIFont", "Inter-Regular"},
    {".AppleSystemUIFontBold", "Inter-Bold"},
    {".AppleSystemUIFontEmphasized", "Inter-Bold"},
    {".AppleSystemUIFontItalic", "Inter-Italic"},
    {".AppleSystemUIFontEmphasizedItalic", "Inter-BoldItalic"},
    {".AppleSystemUIFontDemi", "Inter-SemiBold"},
    {".AppleSystemUIFontHeavy", "Inter-ExtraBold"},
    {".AppleSystemUIFontBlack", "Inter-Black"},
    {".AppleSystemUIFontLight", "Inter-Light"},
    {".AppleSystemUIFontThin", "Inter-ExtraLight"},
    {".AppleSystemUIFontUltraLight", "Inter-Thin"},
    {".AppleSystemUIFontMedium", "Inter-Medium"},
    {"System Font", "Inter-Regular"},
    {".SF NS", "Inter-Regular"},
    {".SFNS-Ultralight", "Inter-Thin"},
    {".SFNS-Thin", "Inter-ExtraLight"},
    {".SFNS-Light", "Inter-Light"},
    {".SFNS-Regular", "Inter-Regular"},
    {".SFNS-Medium", "Inter-Medium"},
    {".SFNS-Semibold", "Inter-SemiBold"},
    {".SFNS-Bold", "Inter-Bold"},
    {".SFNS-Heavy", "Inter-ExtraBold"},
    {".SFNS-Black", "Inter-Black"},
    {".SFNS-RegularItalic", "Inter-Italic"},
    {".SFNS-MediumItalic", "Inter-MediumItalic"},
    {".SFNS-SemiboldItalic", "Inter-SemiBoldItalic"},
    {".SFNS-BoldItalic", "Inter-BoldItalic"},
    {".SFNS-HeavyItalic", "Inter-ExtraBoldItalic"},
    {".SFNS-BlackItalic", "Inter-BlackItalic"},
    {"SF Pro", "Inter-Regular"},
    {"SF Pro Text", "Inter-Regular"},
    {"SF Pro Display", "Inter-Regular"},
    {"SFPro-Regular", "Inter-Regular"},
    {"SFPro-Bold", "Inter-Bold"},
    {"SFProText-Ultralight", "Inter-Thin"},
    {"SFProText-Thin", "Inter-ExtraLight"},
    {"SFProText-Light", "Inter-Light"},
    {"SFProText-Regular", "Inter-Regular"},
    {"SFProText-Medium", "Inter-Medium"},
    {"SFProText-Semibold", "Inter-SemiBold"},
    {"SFProText-Bold", "Inter-Bold"},
    {"SFProText-Heavy", "Inter-ExtraBold"},
    {"SFProText-Black", "Inter-Black"},
    {"SFProText-RegularItalic", "Inter-Italic"},
    {"SFProText-BoldItalic", "Inter-BoldItalic"},
    {"SFProDisplay-Ultralight", "Inter-Thin"},
    {"SFProDisplay-Thin", "Inter-ExtraLight"},
    {"SFProDisplay-Light", "Inter-Light"},
    {"SFProDisplay-Regular", "Inter-Regular"},
    {"SFProDisplay-Medium", "Inter-Medium"},
    {"SFProDisplay-Semibold", "Inter-SemiBold"},
    {"SFProDisplay-Bold", "Inter-Bold"},
    {"SFProDisplay-Heavy", "Inter-ExtraBold"},
    {"SFProDisplay-Black", "Inter-Black"},
    {".Keyboard", "Inter-Regular"},
    {"Lucida Grande", "Inter-Regular"},
    {"LucidaGrande", "Inter-Regular"},
    {"LucidaGrande-Bold", "Inter-Bold"},
    {"Lucida Grande Bold", "Inter-Bold"},

    /* SF Pro Rounded: Open Runde's four weights; use the nearest weight. */
    {"SF Pro Rounded", "OpenRunde-Regular"},
    {".AppleSystemUIFontRounded", "OpenRunde-Regular"},
    {".AppleSystemUIFontRoundedBold", "OpenRunde-Bold"},
    {".AppleSystemUIFontRoundedEmphasized", "OpenRunde-Bold"},
    {".AppleSystemUIFontRoundedDemi", "OpenRunde-Semibold"},
    {".AppleSystemUIFontRoundedMedium", "OpenRunde-Medium"},
    {"SFProRounded-Ultralight", "OpenRunde-Regular"},
    {"SFProRounded-Thin", "OpenRunde-Regular"},
    {"SFProRounded-Light", "OpenRunde-Regular"},
    {"SFProRounded-Regular", "OpenRunde-Regular"},
    {"SFProRounded-Medium", "OpenRunde-Medium"},
    {"SFProRounded-Semibold", "OpenRunde-Semibold"},
    {"SFProRounded-Bold", "OpenRunde-Bold"},
    {"SFProRounded-Heavy", "OpenRunde-Bold"},
    {"SFProRounded-Black", "OpenRunde-Bold"},
    {".SFNSRounded-Ultralight", "OpenRunde-Regular"},
    {".SFNSRounded-Thin", "OpenRunde-Regular"},
    {".SFNSRounded-Light", "OpenRunde-Regular"},
    {".SFNSRounded-Regular", "OpenRunde-Regular"},
    {".SFNSRounded-Medium", "OpenRunde-Medium"},
    {".SFNSRounded-Semibold", "OpenRunde-Semibold"},
    {".SFNSRounded-Bold", "OpenRunde-Bold"},
    {".SFNSRounded-Heavy", "OpenRunde-Bold"},
    {".SFNSRounded-Black", "OpenRunde-Bold"},
    {".AppleSystemUIFontRounded-Ultralight", "OpenRunde-Regular"},
    {".AppleSystemUIFontRounded-Thin", "OpenRunde-Regular"},
    {".AppleSystemUIFontRounded-Light", "OpenRunde-Regular"},
    {".AppleSystemUIFontRounded-Regular", "OpenRunde-Regular"},
    {".AppleSystemUIFontRounded-Medium", "OpenRunde-Medium"},
    {".AppleSystemUIFontRounded-Semibold", "OpenRunde-Semibold"},
    {".AppleSystemUIFontRounded-Bold", "OpenRunde-Bold"},
    {".AppleSystemUIFontRounded-Heavy", "OpenRunde-Bold"},
    {".AppleSystemUIFontRounded-Black", "OpenRunde-Bold"},
    {"SF Pro Rounded Regular", "OpenRunde-Regular"},
    {"SF Pro Rounded Medium", "OpenRunde-Medium"},
    {"SF Pro Rounded Semibold", "OpenRunde-Semibold"},
    {"SF Pro Rounded Bold", "OpenRunde-Bold"},

    /* New York (the system font's serif design): Liberation Serif */
    {".NewYork-Regular", "LiberationSerif"},
    {".NewYork-Semibold", "LiberationSerif-Bold"},
    {".NewYork-Bold", "LiberationSerif-Bold"},
    {".NewYork-RegularItalic", "LiberationSerif-Italic"},
    {".NewYork-BoldItalic", "LiberationSerif-BoldItalic"},

    /* Charter and Palatino: open fonts from the same design families. */
    {"Charter", "XCharter-Roman"},
    {"Charter-Roman", "XCharter-Roman"},
    {"Charter-Bold", "XCharter-Bold"},
    {"Charter-Italic", "XCharter-Italic"},
    {"Charter-BoldItalic", "XCharter-BoldItalic"},
    {"Charter Roman", "XCharter-Roman"},
    {"Charter Bold", "XCharter-Bold"},
    {"Charter Italic", "XCharter-Italic"},
    {"Charter Bold Italic", "XCharter-BoldItalic"},
    {"Palatino", "TeXGyrePagella-Regular"},
    {"Palatino-Roman", "TeXGyrePagella-Regular"},
    {"Palatino-Bold", "TeXGyrePagella-Bold"},
    {"Palatino-Italic", "TeXGyrePagella-Italic"},
    {"Palatino-BoldItalic", "TeXGyrePagella-BoldItalic"},
    {"Palatino Roman", "TeXGyrePagella-Regular"},
    {"Palatino Bold", "TeXGyrePagella-Bold"},
    {"Palatino Italic", "TeXGyrePagella-Italic"},
    {"Palatino Bold Italic", "TeXGyrePagella-BoldItalic"},

    /* Emoji and symbols */
    {"Apple Color Emoji", "NotoColorEmoji"},
    {"AppleColorEmoji", "NotoColorEmoji"},
    {".Apple Color Emoji UI", "NotoColorEmoji"},
    {"Apple Symbols", "NotoSansSymbols-Regular"},
    {"AppleSymbols", "NotoSansSymbols-Regular"},

    /* Chinese, Japanese, Korean: Noto Sans CJK SC (every Noto CJK face covers all three) */
    {"PingFang SC", "NotoSansCJKsc-Regular"},
    {"PingFang TC", "NotoSansCJKsc-Regular"},
    {"PingFang HK", "NotoSansCJKsc-Regular"},
    {"PingFangSC-Ultralight", "NotoSansCJKsc-Regular"},
    {"PingFangSC-Thin", "NotoSansCJKsc-Regular"},
    {"PingFangSC-Light", "NotoSansCJKsc-Regular"},
    {"PingFangSC-Regular", "NotoSansCJKsc-Regular"},
    {"PingFangSC-Medium", "NotoSansCJKsc-Regular"},
    {"PingFangSC-Semibold", "NotoSansCJKsc-Bold"},
    {"PingFangTC-Regular", "NotoSansCJKsc-Regular"},
    {"PingFangTC-Medium", "NotoSansCJKsc-Regular"},
    {"PingFangTC-Semibold", "NotoSansCJKsc-Bold"},
    {"PingFangHK-Regular", "NotoSansCJKsc-Regular"},
    {"PingFangHK-Medium", "NotoSansCJKsc-Regular"},
    {"PingFangHK-Semibold", "NotoSansCJKsc-Bold"},
    {"Hiragino Sans", "NotoSansCJKsc-Regular"},
    {"HiraginoSans-W3", "NotoSansCJKsc-Regular"},
    {"HiraginoSans-W6", "NotoSansCJKsc-Bold"},
    {"Hiragino Kaku Gothic ProN", "NotoSansCJKsc-Regular"},
    {"HiraKakuProN-W3", "NotoSansCJKsc-Regular"},
    {"HiraKakuProN-W6", "NotoSansCJKsc-Bold"},
    {"Hiragino Kaku Gothic Pro", "NotoSansCJKsc-Regular"},
    {"HiraKakuPro-W3", "NotoSansCJKsc-Regular"},
    {"HiraKakuPro-W6", "NotoSansCJKsc-Bold"},
    {"Hiragino Mincho ProN", "NotoSansCJKsc-Regular"},
    {"HiraMinProN-W3", "NotoSansCJKsc-Regular"},
    {"HiraMinProN-W6", "NotoSansCJKsc-Bold"},
    {"Apple SD Gothic Neo", "NotoSansCJKsc-Regular"},
    {"AppleSDGothicNeo-Regular", "NotoSansCJKsc-Regular"},
    {"AppleSDGothicNeo-Bold", "NotoSansCJKsc-Bold"},
    {"Heiti SC", "NotoSansCJKsc-Regular"},
    {"STHeitiSC-Light", "NotoSansCJKsc-Regular"},
    {"STHeitiSC-Medium", "NotoSansCJKsc-Bold"},

    /* Arabic and Hebrew */
    {"Geeza Pro", "NotoSansArabic-Regular"},
    {"GeezaPro", "NotoSansArabic-Regular"},
    {"GeezaPro-Bold", "NotoSansArabic-Bold"},
    {"SF Arabic", "NotoSansArabic-Regular"},
    {".SFArabic-Regular", "NotoSansArabic-Regular"},
    {"Arial Hebrew", "NotoSansHebrew-Regular"},
    {"ArialHebrew", "NotoSansHebrew-Regular"},
    {"ArialHebrew-Bold", "NotoSansHebrew-Bold"},
    {"SF Hebrew", "NotoSansHebrew-Regular"},
    {".SFHebrew-Regular", "NotoSansHebrew-Regular"},
};

/* The PostScript name of the font Finch ships for an Apple font name, or NULL. */
static inline const char *
finch_font_alias(const char *name)
{
    for (size_t i = 0; i < sizeof finch_font_aliases / sizeof finch_font_aliases[0]; i++)
        if (!strcasecmp(finch_font_aliases[i].apple, name))
            return finch_font_aliases[i].finch;
    return 0;
}

/*
 * A font's ascent, descent and leading, in ems. Programs lay out by those of the fonts they ask for, so the ones in
 * their place report theirs instead of their own. The same file stands for several (Liberation Sans for Helvetica,
 * Helvetica Neue, Arial and Verdana), so it is the name a font was asked for by that decides, not its family; one
 * asked for by its own name keeps its own.
 */
struct FinchFontHeights {
    double ascent, descent, leading;
    bool solid; /* set solid, as Helvetica, Times, Courier and Palatino are: lines give them a fifth of their height more, above */
};

/* The heights of Apple's fonts, by the beginning of their names without spaces and hyphens: the longest that fits
 * counts. Those whose stand-in is as tall as they are (Arial, Menlo) aren't here, but where a shorter one would fit. */
static inline const struct FinchFontHeights *
finch_apple_font_heights(const char *asked)
{
    static const struct {
        const char *name;
        bool own;
        struct FinchFontHeights heights;
    } fonts[] = {
        {"helvetica", false, {1577 / 2048.0, 471 / 2048.0, 0, true}},
        {"helveticaneue", false, {.952, .213, .028, false}},
        {"helveticaneueitalic", false, {.957, .213, .028, false}},
        {"helveticaneuebold", false, {.975, .217, .029, false}},
        {"helveticaneuemedium", false, {.975, .217, .029, false}},
        {"helveticaneuelight", false, {.967, .213, .029, false}},
        {"helveticaneuelightitalic", false, {.951, .213, .028, false}},
        {"helveticaneuethin", false, {.967, .213, .029, false}},
        {"helveticaneueultralight", false, {.931, .213, .027, false}},
        {"helveticaneuecondensedbold", false, {.961, .221, .028, false}},
        {"helveticaneuecondensedblack", false, {.972, .227, .028, false}},
        {"times", false, {.75, .25, 0, true}},
        {"timesnewroman", true, {}},
        {"courier", false, {1544 / 2048.0, 504 / 2048.0, 0, true}},
        {"couriernew", true, {}},
        {"verdana", false, {2059 / 2048.0, 430 / 2048.0, 0, false}},
        {"geneva", false, {1, .25, 171 / 2048.0, false}},
        {"monaco", false, {1, .25, 171 / 2048.0, false}},
        {"charter", false, {2007 / 2048.0, 492 / 2048.0, 0, false}},
        {"palatino", false, {1685 / 2048.0, 568 / 2048.0, 0, true}},
        {"sfmono", false, {1980 / 2048.0, 432 / 2048.0, 0, false}},
        {".applesystemuifontmonospaced", false, {1980 / 2048.0, 432 / 2048.0, 0, false}},
        {".sfnsmono", false, {1980 / 2048.0, 432 / 2048.0, 0, false}},
        {".newyork", false, {1950 / 2048.0, 494 / 2048.0, 0, false}},
    };
    char plain[128];
    size_t n = 0;
    for (const char *c = asked; *c && n < sizeof plain - 1; c++)
        if (*c != ' ' && *c != '-')
            plain[n++] = *c;
    plain[n] = 0;
    const struct FinchFontHeights *found = NULL;
    size_t longest = 0;
    for (auto &f : fonts) {
        size_t len = strlen(f.name);
        if (len > longest && !strncasecmp(plain, f.name, len)) {
            longest = len;
            found = f.own ? NULL : &f.heights;
        }
    }
    return found;
}

/* The heights an installed font reports, by its PostScript name and the name it was asked for by
 * (NULL: its own), or NULL for its own. */
static inline const struct FinchFontHeights *
finch_font_heights(const char *finch, const char *asked)
{
    static const struct FinchFontHeights sf = {1980 / 2048.0, 432 / 2048.0, 0, false};
    for (const char *family : {"Inter-", "FragmentMono-", "OpenRunde-"})
        if (!strncmp(finch, family, strlen(family)))
            return &sf;
    return asked ? finch_apple_font_heights(asked) : NULL;
}

static inline bool
finch_font_same_heights(const struct FinchFontHeights *a, const struct FinchFontHeights *b)
{
    return a == b || (a && b && a->ascent == b->ascent && a->descent == b->descent && a->leading == b->leading && a->solid == b->solid);
}

/* The name that finds a font with these heights again, where its own name finds it as another
 * font's stand-in; else its own. */
static inline const char *
finch_font_name_with_heights(const char *finch, const struct FinchFontHeights *heights)
{
    if (!heights || finch_font_same_heights(heights, finch_font_heights(finch, NULL)))
        return finch;
    const char *found = finch;
    int best = 0;
    for (const struct FinchFontAlias &a : finch_font_aliases) {
        if (strcmp(a.finch, finch) || strchr(a.apple, ' ') || !finch_font_same_heights(heights, finch_font_heights(finch, a.apple)))
            continue;
        /* (a plain face before those of another weight that it stands for too, and light before thin) */
        const char *face = strchr(a.apple, '-');
        static const char *const plain[] = {"-Regular", "-Roman", "-Bold", "-Italic", "-Oblique", "-BoldItalic", "-BoldOblique", "-RegularItalic"};
        static const char *const nearly[] = {"-Light", "-Medium", "-LightItalic", "-MediumItalic"};
        int good = face ? 1 : 3;
        for (const char *p : plain)
            if (face && !strcmp(face, p))
                good = 4;
        for (const char *p : nearly)
            if (face && !strcmp(face, p))
                good = 2;
        if (good > best)
            best = good, found = a.apple;
    }
    return found;
}

/* The name another face of a font's family goes by, given the one the font was asked for by: Helvetica-Bold for
 * Liberation Sans's bold face and Helvetica. NULL when that family has no such face. */
static inline const char *
finch_font_name_in_family(const char *finch, const char *asked)
{
    auto family = [](const char *name) {
        std::string f;
        for (; *name && *name != '-'; name++)
            if (*name != ' ')
                f += *name;
        return f;
    };
    std::string wanted = family(asked);
    for (const struct FinchFontAlias &a : finch_font_aliases)
        if (!strcmp(a.finch, finch) && !strchr(a.apple, ' ') && !strcasecmp(family(a.apple).c_str(), wanted.c_str()))
            return a.apple;
    return NULL;
}

/* The other way: the Apple PostScript name a Finch font stands in for, for
 * documents that name fonts (RTF). The first of its names that is a
 * PostScript name (no spaces, not a private ".name"), preferring "X-Regular"
 * or "X-Roman" over "X" when both are listed; 0 if it stands in for none. */
static inline const char *
finch_font_apple_name(const char *finch)
{
    const char *found = 0;
    for (size_t i = 0; i < sizeof finch_font_aliases / sizeof finch_font_aliases[0]; i++) {
        const char *apple = finch_font_aliases[i].apple;
        if (strcmp(finch_font_aliases[i].finch, finch) || apple[0] == '.' || strchr(apple, ' '))
            continue;
        if (!found) {
            found = apple;
        } else {
            size_t n = strlen(found);
            if (!strncmp(apple, found, n) && (!strcmp(apple + n, "-Regular") || !strcmp(apple + n, "-Roman")))
                return apple;
        }
    }
    return found;
}

/*
 * Font collections (.ttc): one file holding several faces, each with its own
 * table directory (macOS's Helvetica.ttc has Helvetica, Helvetica-Bold and
 * four more). The registries index every face, and a face after the first is
 * handed to CoreGraphics as a font file of its own, so everything past them
 * reads a single face.
 */

static inline uint32_t
finch_font_be32(const uint8_t *p)
{
    return (uint32_t)p[0] << 24 | (uint32_t)p[1] << 16 | (uint32_t)p[2] << 8 | p[3];
}

/* How many faces a font file holds: a collection's count, else 1. */
static inline uint32_t
finch_font_face_count(const uint8_t *d, size_t n)
{
    if (n < 12 || finch_font_be32(d) != 0x74746366 /* 'ttcf' */)
        return 1;
    uint32_t count = finch_font_be32(d + 8);
    return 12 + 4 * (size_t)count <= n ? count : 0;
}

/* Where face i's table directory starts in a font file (0 for a single font), or SIZE_MAX. */
static inline size_t
finch_font_face_offset(const uint8_t *d, size_t n, uint32_t i)
{
    if (n < 12 || finch_font_be32(d) != 0x74746366)
        return i == 0 ? 0 : SIZE_MAX;
    if (i >= finch_font_face_count(d, n))
        return SIZE_MAX;
    size_t off = finch_font_be32(d + 12 + 4 * (size_t)i);
    return off + 12 <= n ? off : SIZE_MAX;
}

/* Face i of a collection as a font file of its own: its table directory with the
 * tables it names copied after it (4-byte aligned). Empty when there's no such face. */
static inline std::vector<uint8_t>
finch_font_face_file(const uint8_t *d, size_t n, uint32_t i)
{
    std::vector<uint8_t> out;
    size_t dir = finch_font_face_offset(d, n, i);
    if (dir == SIZE_MAX)
        return out;
    size_t tables = (size_t)d[dir + 4] << 8 | d[dir + 5];
    size_t head = 12 + 16 * tables;
    if (dir + head > n)
        return out;
    size_t total = head;
    for (size_t t = 0; t < tables; t++) {
        const uint8_t *rec = d + dir + 12 + 16 * t;
        size_t off = finch_font_be32(rec + 8), len = finch_font_be32(rec + 12);
        if (off > n || len > n - off)
            return out;
        total += (len + 3) & ~(size_t)3;
    }
    out.assign(total, 0);
    memcpy(out.data(), d + dir, head);
    size_t at = head;
    for (size_t t = 0; t < tables; t++) {
        uint8_t *rec = out.data() + 12 + 16 * t;
        size_t off = finch_font_be32(rec + 8), len = finch_font_be32(rec + 12);
        memcpy(out.data() + at, d + off, len);
        rec[8] = (uint8_t)(at >> 24), rec[9] = (uint8_t)(at >> 16), rec[10] = (uint8_t)(at >> 8), rec[11] = (uint8_t)at;
        at += (len + 3) & ~(size_t)3;
    }
    return out;
}

#endif
