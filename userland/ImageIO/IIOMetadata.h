/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Image metadata inside ImageIO: the tags behind CGImageMetadata, and the
 * blocks a file carries them in (EXIF, XMP, IPTC). Reading, a file's blocks
 * become one set of tags, and what the property dictionaries say is worked
 * out from those; writing, properties and tags become the blocks again.
 */
#ifndef IIO_METADATA_H
#define IIO_METADATA_H

#include "ImageIOInternal.h"

struct CGImageMetadata {
    IIORuntimeBase base;
    CFMutableArrayRef tags;
    CFMutableDictionaryRef index;       /* "prefix:name" -> the tag */
    CFMutableDictionaryRef namespaces;  /* prefix -> URI */
    CFMutableDictionaryRef registered;  /* URI -> the prefix it was first given here */
};

/* A tag's value: a string; an array of tags named [0], [1]...; a dictionary of tags by name. */
struct CGImageMetadataTag {
    IIORuntimeBase base;
    CFStringRef xmlns;
    CFStringRef prefix;
    CFStringRef name;
    CGImageMetadataType type;
    CFTypeRef value;
    CFArrayRef qualifiers;
};

/* The URI of a prefix ImageIO knows ("dc", "exif", ...), or NULL. */
IIO_PRIVATE CFStringRef IIOKnownNamespace(const char *prefix);

/* A tag as CGImageMetadataTagCreate makes it, with an xml:lang qualifier when `lang` is given. */
IIO_PRIVATE CGImageMetadataTagRef IIOTagCreate(CFStringRef xmlns, CFStringRef prefix, CFStringRef name,
                                               CGImageMetadataType type, CFTypeRef value, const char *lang);
IIO_PRIVATE CFStringRef IIOTagLanguage(CGImageMetadataTagRef tag);

/* The tag's text: its string, an array's first item, the default language's; borrowed, or NULL. */
IIO_PRIVATE CFStringRef IIOTagString(CGImageMetadataTagRef tag);

/* A top-level tag by one of the known prefixes; borrowed, or NULL. */
IIO_PRIVATE CGImageMetadataTagRef IIOMetadataFind(CGImageMetadataRef m, const char *prefix, const char *name);

/* Add a tag (and give up the caller's reference); one of the same name stays unless `replace`. */
IIO_PRIVATE void IIOMetadataPut(CGMutableImageMetadataRef m, CGImageMetadataTagRef tag, bool replace);

/* Take every tag of `from`; one set to kCFNull removes the tag of that name instead. */
IIO_PRIVATE void IIOMergeMetadata(CGMutableImageMetadataRef m, CGImageMetadataRef from);

/*
 * The tags of an XMP packet, normalised as XMP tools do; false when there are
 * none. `lenient` takes what can be read before a mistake in the XML.
 */
IIO_PRIVATE bool IIOMetadataReadXMP(CGMutableImageMetadataRef m, const char *p, size_t n, bool lenient = false);

/* An x:xmpmeta element; as a padded packet to embed when `packet`. Empty with no tags. */
IIO_PRIVATE std::string IIOMetadataWriteXMP(CGImageMetadataRef m, bool packet);

IIO_PRIVATE std::string IIOUTF8(CFStringRef s);

/* What a file holds: borrowed from its bytes. */
struct IIOBlocks {
    const uint8_t *exif = NULL;  /* a TIFF structure */
    size_t exif_size = 0;
    size_t ifd = 0;              /* the image's IFD, or 0 for the header's first */
    std::string xmp;
    std::vector<uint8_t> iptc;   /* IIM data sets */
    bool has_iptc = false;
    bool tiff = false;           /* the container has {TIFF} properties of its own to add */
    bool iptc_changed = false;   /* the digest says IPTC was edited after the XMP */
    std::vector<std::pair<std::string, CFStringRef>> text;  /* PNG text by keyword (owned) */

    IIOBlocks() = default;
    IIOBlocks(const IIOBlocks &) = delete;
    IIOBlocks &operator=(const IIOBlocks &) = delete;
    ~IIOBlocks() { for (auto &t : text) CFRelease(t.second); }
};

/* Photoshop image resources (JPEG APP13, TIFF 34377): the IPTC data sets and their digest. */
IIO_PRIVATE void IIOReadPhotoshop(const uint8_t *p, size_t n, IIOBlocks &out);

IIO_PRIVATE CGMutableImageMetadataRef IIOCreateMetadata(const IIOBlocks &blocks);

/*
 * The {TIFF}, {Exif}, {GPS}, {ExifAux} and {IPTC} dictionaries, Orientation,
 * and DPI (when `dpi`). The tags they came from go to *tags when given (to
 * release).
 */
IIO_PRIVATE void IIOAddMetadataProperties(IIODict &props, const IIOBlocks &blocks, bool dpi, int *orientation,
                                          CGMutableImageMetadataRef *tags);

/* The {PNG} text properties these tags have. */
IIO_PRIVATE void IIOAddPNGText(IIODict &png, CGImageMetadataRef m);

/* ---- writing ------------------------------------------------------------- */

struct IIOEntry {
    uint16_t tag, type;
    uint32_t count;
    std::vector<uint8_t> value;  /* big-endian */
};

struct IIOWriteBlocks {
    std::vector<IIOEntry> tiff, exif, gps;  /* sorted by tag */
    std::string xmp;
    std::vector<uint8_t> iptc;
    std::vector<std::pair<std::string, std::string>> text;  /* PNG keywords, UTF-8 */
    int orientation = 0;
    double dpi_x = 0, dpi_y = 0;
};

enum IIOFormat { kIIOPNG, kIIOJPEG, kIIOTIFF, kIIOGIF };

/* What to write for an image with these properties and tags (either may be NULL). */
IIO_PRIVATE void IIOMakeBlocks(CFDictionaryRef props, CGImageMetadataRef tags, IIOFormat format, IIOWriteBlocks &out);

/* The file with these in place of its metadata and its image untouched. */
IIO_PRIVATE bool IIOReplaceMetadata(const uint8_t *p, size_t n, IIOFormat format, const IIOWriteBlocks &blocks,
                                    std::vector<uint8_t> &out);

/*
 * Drop the tags that these properties are given instead of: those of a
 * property with a value, and of one (or a whole dictionary) that is kCFNull.
 */
IIO_PRIVATE void IIOOverrideMetadata(CGMutableImageMetadataRef m, CFDictionaryRef props);

IIO_PRIVATE void IIORemoveLocation(CGMutableImageMetadataRef m);

/* Set every date to this string (EXIF or ISO 8601) or CFDate; false if it can't be read. */
IIO_PRIVATE bool IIOSetDateTime(CGMutableImageMetadataRef m, CFTypeRef date);

/* An IFD at the end of a big-endian TIFF structure, its values after it. */
IIO_PRIVATE void IIOWriteIFD(std::vector<uint8_t> &b, std::vector<IIOEntry> entries);

/*
 * A TIFF structure of the entries and the pixel size, as EXIF; `rgb` says the
 * colour space is sRGB.
 */
IIO_PRIVATE std::vector<uint8_t> IIOWriteExif(const IIOWriteBlocks &b, size_t w, size_t h, bool rgb);

/* A Photoshop resource block of IPTC data sets with their digest. */
IIO_PRIVATE std::vector<uint8_t> IIOWritePhotoshop(const std::vector<uint8_t> &iptc);

#endif
