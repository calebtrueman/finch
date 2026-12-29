/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* Translation Services: which types are made into which, the data that comes out, and what isn't possible. */
#import <Carbon/Carbon.h>
#import <Foundation/Foundation.h>
#import <ImageIO/ImageIO.h>
#include <dlfcn.h>

#define P(...) printf(__VA_ARGS__)
#define CF(x) ((__bridge CFTypeRef)(x))

static void
perform(NSString *from, NSString *to, NSData *data)
{
    TranslationRef translation = NULL;
    CFDataRef made = NULL;
    P("%s to %s: %d", from.UTF8String, to.UTF8String, TranslationCreate(CF(from), CF(to), kTranslationDataTranslation, &translation));
    if (translation) {
        P(" %d", TranslationPerformForData(translation, CF(data), &made));
        CGImageSourceRef picture = made ? CGImageSourceCreateWithData(made, NULL) : NULL;
        if (picture && CGImageSourceGetCount(picture)) {
            CGImageRef image = CGImageSourceCreateImageAtIndex(picture, 0, NULL);
            P(" %s %zux%zu", ((__bridge NSString *)CGImageSourceGetType(picture)).UTF8String, CGImageGetWidth(image), CGImageGetHeight(image));
        } else if (made) {
            for (NSUInteger i = 0; i < ((__bridge NSData *)made).length; i++)
                P(" %02x", CFDataGetBytePtr(made)[i]);
        }
    }
    P("\n");
}

int
main(void)
{
    setvbuf(stdout, NULL, _IOLBF, 0);
    Dl_info info;
    dladdr((void *)TranslationCreate, &info);
    P("%s\n", info.dli_fname);
    @autoreleasepool {
        NSString *utf8 = @"public.utf8-plain-text", *utf16 = @"public.utf16-plain-text", *external = @"public.utf16-external-plain-text", *mac = @"com.apple.traditional-mac-plain-text";
        NSArray *types = @[ utf8, utf16, external, mac, @"public.rtf", @"public.html", @"com.apple.rtfd", @"public.plain-text", @"public.text", @"com.adobe.pdf", @"com.microsoft.word.doc",
                            @"org.finch.none", @"public.png", @"public.tiff", @"public.jpeg", @"com.compuserve.gif" ];
        for (TranslationFlags flags = 0; flags <= 3; flags++)
            for (NSString *from in types) {
                P("%d %s:", flags, from.UTF8String);
                for (NSString *to in types) {
                    TranslationRef translation = NULL;
                    OSStatus error = TranslationCreate(CF(from), CF(to), flags, &translation);
                    P(" %d", error);
                }
                P("\n");
            }

        TranslationRef translation = NULL;
        CFStringRef type = NULL;
        TranslationFlags flags = 9;
        TranslationCreate(CF(utf8), CF(utf16), kTranslationDataTranslation, &translation);
        P("%s\n", ((__bridge_transfer NSString *)CFStringCreateWithFormat(NULL, NULL, CFSTR("%@"), translation)).UTF8String);
        P("from %d", TranslationCopySourceType(translation, &type));
        P(" %s to %d", ((__bridge NSString *)type).UTF8String, TranslationCopyDestinationType(translation, &type));
        P(" %s flags %d", ((__bridge NSString *)type).UTF8String, TranslationGetTranslationFlags(translation, &flags));
        P(" %d type %d\n", flags, CFGetTypeID(translation) == TranslationGetTypeID());
        P("nothing %d %d %d %d %d\n", TranslationCopySourceType(NULL, &type), TranslationCopySourceType(translation, NULL), TranslationGetTranslationFlags(NULL, &flags),
          TranslationGetTranslationFlags(translation, NULL), TranslationCreate(NULL, CF(utf8), 1, &translation));

        const char *text = "h\xc3\xa9\xe2\x82\xac\xf0\x9f\x98\x80\nx";
        NSData *data = [NSData dataWithBytes:text length:strlen(text)];
        perform(utf8, utf16, data);
        perform(utf8, external, data);
        perform(utf8, mac, [NSData dataWithBytes:"plain\ntext" length:10]);
        perform(utf8, utf16, [NSData dataWithBytes:"a\xff" length:2]);
        perform(utf8, utf16, [NSData data]);
        perform(utf16, external, [@"aé€" dataUsingEncoding:NSUTF16LittleEndianStringEncoding]);
        perform(external, utf16, [NSData dataWithBytes:"\xfe\xff\0a\0b" length:6]);
        perform(external, utf16, [NSData dataWithBytes:"\xff\xfe" "a\0b\0" length:6]);
        perform(external, utf16, [NSData dataWithBytes:"\0a\0b" length:4]);

        CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
        CGContextRef context = CGBitmapContextCreate(NULL, 5, 3, 8, 0, space, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
        CGContextSetRGBFillColor(context, 1, 0, 0, 1);
        CGContextFillRect(context, CGRectMake(0, 0, 5, 3));
        NSMutableData *png = [NSMutableData data];
        CGImageDestinationRef file = CGImageDestinationCreateWithData((__bridge CFMutableDataRef)png, CFSTR("public.png"), 1, NULL);
        CGImageDestinationAddImage(file, CGBitmapContextCreateImage(context), NULL);
        CGImageDestinationFinalize(file);
        for (NSString *to in @[ @"public.tiff", @"public.jpeg", @"com.compuserve.gif" ])
            perform(@"public.png", to, png);
        perform(@"public.png", @"public.tiff", data);

        NSString *folder = [NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"finch-translation-%d", getpid()]];
        [NSFileManager.defaultManager createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:NULL];
        NSString *source = [folder stringByAppendingPathComponent:@"a.txt"];
        [data writeToFile:source atomically:NO];
        FSRef a, parent, made;
        FSPathMakeRef((const UInt8 *)source.fileSystemRepresentation, &a, NULL);
        FSPathMakeRef((const UInt8 *)folder.fileSystemRepresentation, &parent, NULL);
        CFURLRef url = NULL;
        TranslationCreate(CF(utf8), CF(utf16), kTranslationDataTranslation, &translation);
        P("files %d %d nothing %d\n", TranslationPerformForFile(translation, &a, &parent, CFSTR("b.txt"), &made),
          TranslationPerformForURL(translation, CF([NSURL fileURLWithPath:source]), CF([NSURL fileURLWithPath:[folder stringByAppendingPathComponent:@"b.txt"]]), &url),
          TranslationPerformForFile(translation, NULL, &parent, CFSTR("b.txt"), &made));
        P("in the folder: %s\n", [[NSFileManager.defaultManager contentsOfDirectoryAtPath:folder error:NULL] componentsJoinedByString:@" "].UTF8String);
        [NSFileManager.defaultManager removeItemAtPath:folder error:NULL];

        for (NSArray *from in @[ @[ utf8, @"public.png", @"org.finch.none" ], @[ utf16, utf8 ], @[ @"org.finch.none" ], @[] ]) {
            CFArrayRef to = NULL;
            CFDictionaryRef translations = NULL;
            P("from any of %lu: %d", from.count, TranslationCreateWithSourceArray(CF(from), kTranslationDataTranslation, &to, &translations));
            P(" as many types as translations %d\n", to && CFArrayGetCount(to) == CFDictionaryGetCount(translations));
            for (NSString *each in types) { /* (macOS writes more types of picture) */
                TranslationRef one = translations ? (TranslationRef)CFDictionaryGetValue(translations, CF(each)) : NULL;
                if (one) {
                    TranslationCopySourceType(one, &type);
                    P("  %s from %s, listed %d\n", each.UTF8String, ((__bridge NSString *)type).UTF8String, [(__bridge NSArray *)to containsObject:each]);
                }
            }
        }
    }
    return 0;
}
