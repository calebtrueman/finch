/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * CGImageDestination: images and their properties collected until
 * CGImageDestinationFinalize writes the file (PNG, JPEG, TIFF or GIF) to a CFData, a
 * URL or a data consumer. As Apple's: finalizing with no image, or with more
 * images than the count given at creation (0: any number), fails and writes
 * nothing.
 */
#include "IIOMetadata.h"
#include <math.h>
#include <dlfcn.h>
#include <fcntl.h>
#include <pthread.h>
#include <unistd.h>
#include <algorithm>

struct DestImage {
    CGImageRef image;
    CFDictionaryRef props;
    CGImageMetadataRef metadata;
};

struct CGImageDestination {
    IIORuntimeBase base;
    int format;  /* 0 PNG, 1 JPEG, 2 TIFF, 3 GIF */
    size_t count;
    CFMutableDataRef data;
    CFURLRef url;
    CGDataConsumerRef consumer;
    CFDictionaryRef props;
    std::vector<DestImage> *images;
    bool finalized;
};

/*
 * Writing to a CGDataConsumer: Apple's CoreGraphics exports
 * CGDataConsumerPutBytes (privately) for this. Looked up at run time, so
 * consumer destinations fail cleanly where CoreGraphics lacks it.
 */
typedef size_t (*PutBytes)(CGDataConsumerRef, const void *, size_t);

static PutBytes
put_bytes(void)
{
    static PutBytes fn;
    static pthread_once_t once = PTHREAD_ONCE_INIT;
    pthread_once(&once, [] { fn = (PutBytes)dlsym(RTLD_DEFAULT, "CGDataConsumerPutBytes"); });
    return fn;
}

static CFTypeID dest_type_id;

static void
dest_finalize(CFTypeRef cf)
{
    CGImageDestinationRef d = (CGImageDestinationRef)cf;
    if (d->images) {
        for (DestImage &i : *d->images) {
            CGImageRelease(i.image);
            if (i.props)
                CFRelease(i.props);
            if (i.metadata)
                CFRelease(i.metadata);
        }
        delete d->images;
    }
    if (d->data)
        CFRelease(d->data);
    if (d->url)
        CFRelease(d->url);
    if (d->consumer)
        CGDataConsumerRelease(d->consumer);
    if (d->props)
        CFRelease(d->props);
}

static const IIORuntimeClass dest_class = {
    0, "CGImageDestination", NULL, NULL, dest_finalize, NULL, NULL, NULL, NULL, NULL, NULL, 0,
};

CFTypeID
CGImageDestinationGetTypeID(void)
{
    return IIOTypeRegister(&dest_class, &dest_type_id);
}

CFArrayRef
CGImageDestinationCopyTypeIdentifiers(void)
{
    const void *v[] = {CFSTR("public.jpeg"), CFSTR("public.png"), CFSTR("com.compuserve.gif"),
                       CFSTR("public.tiff")};
    return CFArrayCreate(NULL, v, 4, &kCFTypeArrayCallBacks);
}

static CGImageDestinationRef
dest_create(CFStringRef type, size_t count)
{
    int format;
    if (!type)
        return NULL;
    if (CFEqual(type, CFSTR("public.png")))
        format = 0;
    else if (CFEqual(type, CFSTR("public.jpeg")))
        format = 1;
    else if (CFEqual(type, CFSTR("public.tiff")))
        format = 2;
    else if (CFEqual(type, CFSTR("com.compuserve.gif")))
        format = 3;
    else
        return NULL;
    if (format == 1 && count > 1)  /* the one format Apple's refuses here */
        return NULL;
    CGImageDestinationRef d =
        (CGImageDestinationRef)IIOTypeCreateInstance(CGImageDestinationGetTypeID(), sizeof(struct CGImageDestination));
    if (!d)
        return NULL;
    d->format = format;
    d->count = count;
    d->images = new std::vector<DestImage>;
    return d;
}

CGImageDestinationRef
CGImageDestinationCreateWithData(CFMutableDataRef data, CFStringRef type, size_t count, CFDictionaryRef options)
{
    if (!data)
        return NULL;
    CGImageDestinationRef d = dest_create(type, count);
    if (d)
        d->data = (CFMutableDataRef)CFRetain(data);
    return d;
}

CGImageDestinationRef
CGImageDestinationCreateWithURL(CFURLRef url, CFStringRef type, size_t count, CFDictionaryRef options)
{
    if (!url)
        return NULL;
    CGImageDestinationRef d = dest_create(type, count);
    if (d)
        d->url = (CFURLRef)CFRetain(url);
    return d;
}

CGImageDestinationRef
CGImageDestinationCreateWithDataConsumer(CGDataConsumerRef consumer, CFStringRef type, size_t count,
                                         CFDictionaryRef options)
{
    if (!consumer)
        return NULL;
    CGImageDestinationRef d = dest_create(type, count);
    if (d)
        d->consumer = CGDataConsumerRetain(consumer);
    return d;
}

void
CGImageDestinationSetProperties(CGImageDestinationRef d, CFDictionaryRef properties)
{
    if (!d || !d->images->empty())  /* too late once there is an image, as Apple's */
        return;
    if (d->props)
        CFRelease(d->props);
    d->props = properties ? CFDictionaryCreateCopy(NULL, properties) : NULL;
}

void
CGImageDestinationAddImage(CGImageDestinationRef d, CGImageRef image, CFDictionaryRef properties)
{
    if (!d || !image || d->finalized)
        return;
    d->images->push_back({CGImageRetain(image), properties ? CFDictionaryCreateCopy(NULL, properties) : NULL, NULL});
}

void
CGImageDestinationAddImageFromSource(CGImageDestinationRef d, CGImageSourceRef isrc, size_t index,
                                     CFDictionaryRef properties)
{
    if (!d || !isrc)
        return;
    CGImageRef im = CGImageSourceCreateImageAtIndex(isrc, index, NULL);
    if (!im)
        return;
    CFDictionaryRef sp = CGImageSourceCopyPropertiesAtIndex(isrc, index, NULL);
    CFMutableDictionaryRef merged = sp ? CFDictionaryCreateMutableCopy(NULL, 0, sp)
                                       : CFDictionaryCreateMutable(NULL, 0, &kCFTypeDictionaryKeyCallBacks,
                                                                   &kCFTypeDictionaryValueCallBacks);
    if (sp)
        CFRelease(sp);
    if (properties) {
        CFIndex n = CFDictionaryGetCount(properties);
        std::vector<const void *> k(n), v(n);
        CFDictionaryGetKeysAndValues(properties, k.data(), v.data());
        for (CFIndex i = 0; i < n; i++)
            CFDictionarySetValue(merged, k[i], v[i]);
    }
    /* here the properties given win over the source's tags */
    CGImageMetadataRef own = CGImageSourceCopyMetadataAtIndex(isrc, index, NULL);
    CGMutableImageMetadataRef metadata = own ? CGImageMetadataCreateMutableCopy(own) : NULL;
    if (own)
        CFRelease(own);
    if (metadata && properties)
        IIOOverrideMetadata(metadata, properties);
    CGImageDestinationAddImageAndMetadata(d, im, metadata, merged);
    if (metadata)
        CFRelease(metadata);
    CFRelease(merged);
    CGImageRelease(im);
}

void
CGImageDestinationAddImageAndMetadata(CGImageDestinationRef d, CGImageRef image, CGImageMetadataRef metadata,
                                      CFDictionaryRef options)
{
    if (!d || !image || d->finalized)
        return;
    CGImageDestinationAddImage(d, image, options);
    if (metadata)
        d->images->back().metadata = CGImageMetadataCreateMutableCopy(metadata);
}

/* What was made, to wherever the destination goes. */
static bool
write_out(CGImageDestinationRef d, const std::vector<uint8_t> &out)
{
    if (d->data) {
        CFDataAppendBytes(d->data, out.data(), (CFIndex)out.size());
    } else if (d->consumer) {
        CGDataConsumerRef c = d->consumer;
        PutBytes put = put_bytes();
        if (!put)
            return false;
        size_t done = 0;
        while (done < out.size()) {
            size_t n = put(c, out.data() + done, out.size() - done);
            if (!n)
                return false;
            done += n;
        }
    } else if (d->url) {
        char path[PATH_MAX];
        if (!CFURLGetFileSystemRepresentation(d->url, true, (UInt8 *)path, sizeof path))
            return false;
        int fd = open(path, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0644);
        if (fd < 0)
            return false;
        size_t done = 0;
        while (done < out.size()) {
            ssize_t n = write(fd, out.data() + done, out.size() - done);
            if (n <= 0)
                break;
            done += n;
        }
        close(fd);
        if (done != out.size())
            return false;
    }
    return true;
}

static bool
fail(CFErrorRef *err, CFStringRef domain, CFIndex code, CFStringRef why)
{
    if (err) {
        CFStringRef key = kCFErrorDescriptionKey;
        CFDictionaryRef info = CFDictionaryCreate(NULL, (const void **)&key, (const void **)&why, 1,
                                                  &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
        *err = CFErrorCreate(NULL, domain, code, info);
        CFRelease(info);
    }
    return false;
}

/*
 * The source's file with its image as it is and other metadata: the tags
 * given instead of its own or merged with them, another orientation, or other
 * dates. Leaving out XMP or GPS on their own leaves out all the rest, too:
 * there are no tags given to replace the source's.
 */
bool
CGImageDestinationCopyImageSource(CGImageDestinationRef d, CGImageSourceRef isrc, CFDictionaryRef options,
                                  CFErrorRef *err)
{
    if (err)
        *err = NULL;
    if (!d || !isrc || d->finalized)
        return fail(err, kCFErrorDomainOSStatus, -50, CFSTR("bad argument"));
    static const CFStringRef types[] = {CFSTR("public.png"), CFSTR("public.jpeg"), CFSTR("public.tiff"), CFSTR("com.compuserve.gif")};
    static const IIOFormat formats[] = {kIIOPNG, kIIOJPEG, kIIOTIFF, kIIOGIF};
    CFStringRef type = CGImageSourceGetType(isrc), domain = kCFErrorDomainCGImageMetadata;
    if (!type || !CFEqual(type, types[d->format]))
        return fail(err, kCFErrorDomainOSStatus, -50, CFSTR("image destination UTType does not match image source UTType\n"));
    std::vector<uint8_t> out;
    CFDataRef data = IIOSourceCopyData(isrc);
    if (!data)
        return fail(err, kCFErrorDomainOSStatus, -50, CFSTR("no image data"));
    const uint8_t *p = CFDataGetBytePtr(data);
    size_t n = (size_t)CFDataGetLength(data);
    bool ok;
    if (!options) {
        out.assign(p, p + n);
        ok = write_out(d, out);
        d->finalized = true;
        CFRelease(data);
        return ok;
    }

    CFTypeRef given = CFDictionaryGetValue(options, kCGImageDestinationMetadata);
    CFTypeRef date = CFDictionaryGetValue(options, kCGImageDestinationDateTime);
    CFTypeRef turn = CFDictionaryGetValue(options, kCGImageDestinationOrientation);
    double orientation = 0;
    if (turn && CFGetTypeID(turn) == CFStringGetTypeID())
        orientation = CFStringGetDoubleValue((CFStringRef)turn);
    else
        IIOGetDouble(options, kCGImageDestinationOrientation, &orientation);
    if (!(orientation >= 1 && orientation <= 8 && orientation == floor(orientation)))
        orientation = 0;
    bool merge = IIOGetBool(options, kCGImageDestinationMergeMetadata), no_xmp = IIOGetBool(options, kCGImageMetadataShouldExcludeXMP),
         no_gps = IIOGetBool(options, kCGImageMetadataShouldExcludeGPS);
    CFStringRef why = NULL;
    CFIndex code = kCGImageMetadataErrorConflictingArguments;
    if (given && CFGetTypeID(given) != CGImageMetadataGetTypeID())
        why = CFSTR("Invalid type - kCGImageDestinationMetadata value must be a CGImageMetadataRef"), code = kCGImageMetadataErrorBadArgument;
    else if (date && CFGetTypeID(date) != CFStringGetTypeID() && CFGetTypeID(date) != CFDateGetTypeID())
        why = CFSTR("Invalid type - kCGImageDestinationDateTime value must be a CFStringRef or CFDateRef"), code = kCGImageMetadataErrorBadArgument;
    else if (!given && !date && !orientation && !no_xmp && !no_gps)
        why = CFSTR("One of kCGImageDestinationMetadata, kCGImageDestinationOrientation, kCGImageDestinationDateTime, "
                    "kCGImageMetadataShouldExcludeXMP, or kCGImageMetadataShouldExcludeGPS is required."), code = kCGImageMetadataErrorBadArgument;
    else if (given && orientation)
        why = CFSTR("kCGImageDestinationMetadata cannot be used with kCGImageDestinationOrientation");
    else if (given && date)
        why = CFSTR("kCGImageDestinationMetadata cannot be used with kCGImageDestinationDateTime");
    else if (merge && !given)
        why = CFSTR("kCGImageDestinationMetadata is required if kCGImageDestinationMergeMetadata is true");
    else if (no_gps && (date || orientation))
        why = CFSTR("kCGImageDestinationExcludeGPS cannot be used with kCGImageDestinationDateTime or kCGImageDestinationOrientation");
    CGMutableImageMetadataRef tags = NULL;
    if (!why) {
        CGImageMetadataRef own = merge || date || orientation ? CGImageSourceCopyMetadataAtIndex(isrc, 0, NULL) : NULL;
        tags = own ? CGImageMetadataCreateMutableCopy(own) : CGImageMetadataCreateMutable();
        if (own)
            CFRelease(own);
        if (date && !IIOSetDateTime(tags, date))
            why = CFSTR("Could not parse kCGImageDestinationDateTime string - must be a valid EXIF DateTime or ISO8601 string"),
            code = kCGImageMetadataErrorBadArgument;
    }
    if (!why && d->format == 3) {
        why = CFSTR("image type 'com.compuserve.gif' is not supported for lossless metadata modification at this time.\n");
        code = kCGImageMetadataErrorUnsupportedFormat;
    }
    if (why) {
        CFRelease(data);
        if (tags)
            CFRelease(tags);
        return fail(err, domain, code, why);
    }
    if (given)
        IIOMergeMetadata(tags, (CGImageMetadataRef)given);
    if (orientation) {
        CFNumberRef number = IIONumberI32((int)orientation);
        CGImageMetadataSetValueWithPath(tags, NULL, CFSTR("tiff:Orientation"), number);
        CFRelease(number);
    }
    if (no_gps)
        IIORemoveLocation(tags);
    IIOWriteBlocks blocks;
    if (CFArrayRef all = CGImageMetadataCopyTags(tags)) {
        if (CFArrayGetCount(all))
            IIOMakeBlocks(NULL, tags, formats[d->format], blocks);
        CFRelease(all);
    }
    if (no_xmp)
        blocks.xmp.clear();
    CFRelease(tags);
    ok = IIOReplaceMetadata(p, n, formats[d->format], blocks, out);
    CFRelease(data);
    if (!ok)
        return fail(err, domain, kCGImageMetadataErrorUnknown, CFSTR("the image could not be read"));
    d->finalized = true;
    return write_out(d, out);
}

void
CGImageDestinationAddAuxiliaryDataInfo(CGImageDestinationRef d, CFStringRef type, CFDictionaryRef info)
{
}

/* A format's sub-dictionary of a property dictionary, or NULL. */
static CFDictionaryRef
sub_dictionary(CFDictionaryRef d, CFStringRef key)
{
    CFTypeRef v = d ? CFDictionaryGetValue(d, key) : NULL;
    return v && CFGetTypeID(v) == CFDictionaryGetTypeID() ? (CFDictionaryRef)v : NULL;
}

static bool
encode_gif(CGImageDestinationRef d, const std::vector<CGImageRef> &images, const std::vector<IIOWriteBlocks> &blocks,
           std::vector<uint8_t> &out)
{
    CFDictionaryRef global = sub_dictionary(d->props, kCGImagePropertyGIFDictionary);
    std::vector<IIOGIFFrame> frames;
    for (DestImage &im : *d->images) {
        IIOGIFFrame f;
        CFDictionaryRef gif = sub_dictionary(im.props, kCGImagePropertyGIFDictionary);
        if (!IIOGetDouble(gif, kCGImagePropertyGIFUnclampedDelayTime, &f.delay))
            IIOGetDouble(gif, kCGImagePropertyGIFDelayTime, &f.delay);
        CFTypeRef map = gif ? CFDictionaryGetValue(gif, kCGImagePropertyGIFImageColorMap) : NULL;
        if (map && CFGetTypeID(map) == CFDataGetTypeID())
            f.colors = (CFDataRef)map;
        f.xmp = blocks[frames.size()].xmp;
        frames.push_back(f);
    }
    double loops = 1;
    IIOGetDouble(global, kCGImagePropertyGIFLoopCount, &loops);
    loops = loops >= 0 && loops <= 0x10000 ? loops : 1;
    bool shared = !global || !CFDictionaryContainsKey(global, kCGImagePropertyGIFHasGlobalColorMap) ||
                  IIOGetBool(global, kCGImagePropertyGIFHasGlobalColorMap);
    return IIOEncodeGIF(images, frames, (int)loops, shared, out);
}

bool
CGImageDestinationFinalize(CGImageDestinationRef d)
{
    if (!d || d->finalized || d->images->empty() || (d->count && d->images->size() > d->count))
        return false;
    if (d->format == 1 && d->images->size() > 1)
        return false;
    d->finalized = true;
    std::vector<IIOEncodeOptions> opts;
    std::vector<CGImageRef> images;
    static const IIOFormat formats[] = {kIIOPNG, kIIOJPEG, kIIOTIFF, kIIOGIF};
    std::vector<IIOWriteBlocks> blocks(d->images->size());
    int compression = 1;
    for (DestImage &im : *d->images) {
        IIOEncodeOptions o;
        /* only the image's own: Apple's ignores these on the destination */
        IIOGetDouble(im.props, kCGImageDestinationLossyCompressionQuality, &o.quality);
        CFDictionaryRef props = im.props;
        CGMutableImageMetadataRef tags = im.metadata ? CGImageMetadataCreateMutableCopy(im.metadata) : NULL;
        CFMutableDictionaryRef less = NULL;
        if (IIOGetBool(props, kCGImageMetadataShouldExcludeGPS)) {
            props = less = CFDictionaryCreateMutableCopy(NULL, 0, props);
            CFDictionaryRemoveValue(less, kCGImagePropertyGPSDictionary);
            if (tags)
                IIORemoveLocation(tags);
        }
        IIOMakeBlocks(props, tags, formats[d->format], blocks[opts.size()]);
        if (tags)
            CFRelease(tags);
        if (less)
            CFRelease(less);
        o.blocks = &blocks[opts.size()];
        double v;
        CFTypeRef png = im.props ? CFDictionaryGetValue(im.props, kCGImagePropertyPNGDictionary) : NULL;
        if (png && CFGetTypeID(png) == CFDictionaryGetTypeID() &&
            IIOGetDouble((CFDictionaryRef)png, kCGImagePropertyPNGInterlaceType, &v))
            o.interlace = v != 0;
        if (IIOGetDouble(sub_dictionary(im.props, kCGImagePropertyTIFFDictionary), kCGImagePropertyTIFFCompression, &v))
            compression = (int)v;
        opts.push_back(o);
        /* a smaller image when asked; GIF has nowhere to say which way is up */
        double max = 0;
        if (!IIOGetDouble(im.props, kCGImageDestinationImageMaxPixelSize, &max))
            IIOGetDouble(d->props, kCGImageDestinationImageMaxPixelSize, &max);
        int turn = d->format == 3 ? o.blocks->orientation : 0;
        size_t longer = std::max(CGImageGetWidth(im.image), CGImageGetHeight(im.image));
        if (turn > 1 || (max >= 1 && max < (double)longer)) {
            CGImageRef made = IIOCreateScaledImage(im.image, turn, max >= 1 ? (size_t)max : 0);
            if (made) {
                CGImageRelease(im.image);
                im.image = made;
            }
        }
        images.push_back(im.image);
    }
    std::vector<uint8_t> out;
    bool ok = d->format == 3   ? encode_gif(d, images, blocks, out)
              : d->format == 2   ? IIOEncodeTIFF(images, opts, compression, out)
              : d->format == 0 ? IIOEncodePNG(images[0], opts[0], out)
                               : IIOEncodeJPEG(images[0], opts[0], out);
    if (!ok)
        return false;
    return write_out(d, out);
}
