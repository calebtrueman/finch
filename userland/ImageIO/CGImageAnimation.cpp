/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* CGAnimateImage*WithBlock: a GIF's frames handed to a block on the main queue, in their time. */
#include "ImageIOInternal.h"
#include <Block.h>
#include <dispatch/dispatch.h>
#include <stdlib.h>

struct Animation {
    CGImageSourceRef source;
    CGImageSourceAnimationBlock block;
    size_t count;
    size_t start;
    size_t index;
    size_t cycle;
    size_t cycles;
    double delayOverride;
    bool hasDelayOverride;
};

static bool
option_number(CFDictionaryRef options, CFStringRef key, double *value)
{
    CFTypeRef item = options ? CFDictionaryGetValue(options, key) : NULL;
    return item && CFGetTypeID(item) == CFNumberGetTypeID() && CFNumberGetValue((CFNumberRef)item, kCFNumberDoubleType, value);
}

static void
animation_finish(Animation *animation)
{
    Block_release(animation->block);
    CFRelease(animation->source);
    free(animation);
}

static double
animation_delay(Animation *animation, size_t index)
{
    if (animation->hasDelayOverride)
        return animation->delayOverride;
    CFDictionaryRef properties = CGImageSourceCopyPropertiesAtIndex(animation->source, index, NULL);
    CFDictionaryRef gif = properties ? (CFDictionaryRef)CFDictionaryGetValue(properties, kCGImagePropertyGIFDictionary) : NULL;
    CFTypeRef delay = gif ? CFDictionaryGetValue(gif, kCGImagePropertyGIFUnclampedDelayTime) : NULL;
    if (!delay && gif)
        delay = CFDictionaryGetValue(gif, kCGImagePropertyGIFDelayTime);
    double seconds = 0.1;
    if (delay && CFGetTypeID(delay) == CFNumberGetTypeID())
        CFNumberGetValue((CFNumberRef)delay, kCFNumberDoubleType, &seconds);
    if (properties)
        CFRelease(properties);
    if (seconds < 0.02)
        seconds = 0.1;
    return seconds;
}

static void animation_tick(Animation *animation);

static void
animation_schedule(Animation *animation, double delay)
{
    int64_t nanoseconds = delay <= 0 ? 0 : (int64_t)(delay * (double)NSEC_PER_SEC);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, nanoseconds), dispatch_get_main_queue(), ^{
        animation_tick(animation);
    });
}

static void
animation_tick(Animation *animation)
{
    if (animation->index >= animation->count) {
        animation_finish(animation);
        return;
    }
    size_t index = animation->index;
    CGImageRef image = CGImageSourceCreateImageAtIndex(animation->source, index, NULL);
    if (!image) {
        animation_finish(animation);
        return;
    }
    bool stop = false;
    animation->block(index, image, &stop);
    CGImageRelease(image);
    if (stop) {
        animation_finish(animation);
        return;
    }
    double delay = animation_delay(animation, index);
    animation->index++;
    if (animation->index == animation->count) {
        animation->cycle++;
        if (animation->cycles && animation->cycle >= animation->cycles) {
            animation_finish(animation);
            return;
        }
        animation->index = animation->start;
    }
    animation_schedule(animation, delay);
}

static OSStatus
animate_source(CGImageSourceRef source, CFDictionaryRef options, CGImageSourceAnimationBlock block)
{
    if (!source || !block) {
        if (source) CFRelease(source);
        return -50; /* Apple's ImageIO reports paramErr for missing arguments. */
    }
    size_t count = CGImageSourceGetCount(source);
    CFStringRef type = CGImageSourceGetType(source);
    if (!count || !type) {
        CFRelease(source);
        return kCGImageAnimationStatus_CorruptInputImage;
    }
    if (!CFEqual(type, CFSTR("com.compuserve.gif"))) {
        OSStatus status = CFEqual(type, CFSTR("public.png")) ?
            kCGImageAnimationStatus_CorruptInputImage : kCGImageAnimationStatus_UnsupportedFormat;
        CFRelease(source);
        return status;
    }

    Animation *animation = (Animation *)calloc(1, sizeof(Animation));
    if (!animation) {
        CFRelease(source);
        return kCGImageAnimationStatus_AllocationFailure;
    }
    animation->source = source;
    animation->block = (CGImageSourceAnimationBlock)Block_copy(block);
    animation->count = count;
    double start = 0;
    if (option_number(options, kCGImageAnimationStartIndex, &start) && start >= 0)
        animation->start = (size_t)start % count;
    animation->index = animation->start;
    if (option_number(options, kCGImageAnimationDelayTime, &animation->delayOverride))
        animation->hasDelayOverride = true;
    double loops = -1;
    if (option_number(options, kCGImageAnimationLoopCount, &loops)) {
        animation->cycles = loops < 0 ? 0 : (size_t)loops + 1;
    } else {
        CFDictionaryRef properties = CGImageSourceCopyProperties(source, NULL);
        CFDictionaryRef gif = properties ? (CFDictionaryRef)CFDictionaryGetValue(properties, kCGImagePropertyGIFDictionary) : NULL;
        CFTypeRef value = gif ? CFDictionaryGetValue(gif, kCGImagePropertyGIFLoopCount) : NULL;
        double gifLoops = 0;
        if (value && CFGetTypeID(value) == CFNumberGetTypeID() && CFNumberGetValue((CFNumberRef)value, kCFNumberDoubleType, &gifLoops))
            animation->cycles = gifLoops > 0 ? (size_t)gifLoops : 0;
        else
            animation->cycles = 1;
        if (properties)
            CFRelease(properties);
    }
    animation_schedule(animation, 0);
    return noErr;
}

OSStatus
CGAnimateImageDataWithBlock(CFDataRef data, CFDictionaryRef options, CGImageSourceAnimationBlock block)
{
    if (!data || !block)
        return -50; /* Apple's ImageIO reports paramErr for missing arguments. */
    return animate_source(CGImageSourceCreateWithData(data, NULL), options, block);
}

OSStatus
CGAnimateImageAtURLWithBlock(CFURLRef url, CFDictionaryRef options, CGImageSourceAnimationBlock block)
{
    if (!url || !block)
        return -50; /* Apple's ImageIO reports paramErr for missing arguments. */
    CGImageSourceRef source = CGImageSourceCreateWithURL(url, NULL);
    if (!source)
        return kCGImageAnimationStatus_CorruptInputImage;
    return animate_source(source, options, block);
}
