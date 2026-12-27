/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* The installed and process-registered fonts (CTFontRegistry.cpp). */
#ifndef CT_REGISTRY_H
#define CT_REGISTRY_H

#include "CTInternal.h"
#include <string>

struct CTInstalledFont {
    std::string path, postscript, full, family, style;
    uint32_t face; /* which face of a collection (.ttc), else 0 */
};

CT_PRIVATE const std::vector<CTInstalledFont> &CTInstalledFonts(void);
/* A family's faces, registered and installed, whatever the case of its name. */
struct CTFamilyFace {
    std::string postscript;
    CGFontRef font; /* retained: the caller releases it; NULL if its file can't be read */
};
CT_PRIVATE std::vector<CTFamilyFace> CTFontRegistryFamilyFaces(const std::string &family);
/* The family, or the font by its PostScript name, that stands in for an Apple one; "" if none. */
CT_PRIVATE std::string CTStandInFamily(const std::string &family);
CT_PRIVATE std::string CTStandInName(const std::string &name);
CT_PRIVATE bool CTFontRegistryRemoveGraphicsFont(CGFontRef font);
CT_PRIVATE std::vector<std::string> CTFontRegistryRegisteredNames(void);
/* The installed face of a family with these traits (bold, italic), or NULL. */
CT_PRIVATE CGFontRef CTFontRegistryCopyFamilyFace(CFStringRef family, bool bold, bool italic);

/* The installed face of a family nearest a weight (-1 to 1) and slant, how far from it it is
 * (10 more when the slant differs), or NULL when the family has no faces. */
CT_PRIVATE CGFontRef CTFontRegistryCopyNearestFace(CFStringRef family, CGFloat weight, bool italic, CGFloat *distance);

#endif
