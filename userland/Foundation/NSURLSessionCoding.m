/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* Content codings: gzip and deflate by zlib, Brotli by libcompression. What macOS does with odd
   bodies was found by running it (tests/urlsession-coding-test.m):
   - only the first coding a response lists is undone;
   - a body cut short gives what there was; anything after the coded data is ignored, and so is
     gzip's checksum;
   - a body that isn't in its coding fails the load, but one that goes wrong further on just ends
     there;
   - gzip files (by name, and by a type servers give those) stay as they are. */
#import "NSURLSessionCoding_Finch.h"
#include <compression.h>
#include <stdlib.h>
#include <zlib.h>

enum coding { CODING_GZIP, CODING_DEFLATE, CODING_BROTLI };

struct BodyDecoder {
    enum coding coding;
    BOOL started; /* the library's stream is set up */
    BOOL ended, fed;
    uint8_t first[2]; /* deflate: what tells zlib's wrapping from none */
    int firstCount;
    z_stream z;
    compression_stream brotli;
};

static BOOL
names_gzip(NSString *name)
{
    NSString *extension = [[name pathExtension] length] ? [name pathExtension] : name;
    return [extension caseInsensitiveCompare:@"gz"] == NSOrderedSame || [extension caseInsensitiveCompare:@"tgz"] == NSOrderedSame;
}

/* The file name in a Content-Disposition, or nil. */
static NSString *
disposition_name(NSString *disposition)
{
    NSRange r = [disposition rangeOfString:@"filename=" options:NSCaseInsensitiveSearch];
    if (!disposition || r.location == NSNotFound)
        return nil;
    NSString *name = [[disposition substringFromIndex:NSMaxRange(r)] componentsSeparatedByString:@";"][0];
    return [name stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"\" \t"]];
}

BodyDecoder *
body_decoder_create(NSHTTPURLResponse *response, NSURL *url, NSString **outType)
{
    NSString *codings = [response valueForHTTPHeaderField:@"Content-Encoding"];
    if (!codings)
        return NULL;
    NSString *coding = [[[codings componentsSeparatedByString:@","][0]
        stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]] lowercaseString];
    BodyDecoder d = {0};
    if ([coding isEqualToString:@"gzip"] || [coding isEqualToString:@"x-gzip"])
        d.coding = CODING_GZIP;
    else if ([coding isEqualToString:@"deflate"])
        d.coding = CODING_DEFLATE;
    else if ([coding isEqualToString:@"br"])
        d.coding = CODING_BROTLI;
    else
        return NULL;
    if (d.coding == CODING_GZIP) {
        NSString *name = disposition_name([response valueForHTTPHeaderField:@"Content-Disposition"]);
        NSString *type = [[response valueForHTTPHeaderField:@"Content-Type"] componentsSeparatedByString:@";"][0];
        type = [[type stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]] lowercaseString];
        BOOL file = [@[ @"application/x-gzip", @"application/x-tar", @"application/octet-stream" ] containsObject:type ?: @""];
        if (name ? [[name pathExtension] length] && names_gzip(name) : file && names_gzip([url lastPathComponent] ?: @"")) {
            *outType = @"application/x-gzip";
            return NULL;
        }
    }
    BodyDecoder *out = malloc(sizeof *out);
    if (out)
        *out = d;
    return out;
}

static BOOL
decoder_start(BodyDecoder *d)
{
    if (d->coding == CODING_BROTLI) {
        d->started = compression_stream_init(&d->brotli, COMPRESSION_STREAM_DECODE, COMPRESSION_BROTLI) == COMPRESSION_STATUS_OK;
        return d->started;
    }
    /* "deflate" is zlib's format by the standard, and bare deflate from some servers */
    BOOL wrapped = (d->first[0] & 0xf) == Z_DEFLATED && (d->first[0] << 8 | d->first[1]) % 31 == 0;
    d->started = inflateInit2(&d->z, d->coding == CODING_GZIP ? 16 + MAX_WBITS : wrapped ? MAX_WBITS : -MAX_WBITS) == Z_OK;
    if (d->started && (d->coding == CODING_GZIP || wrapped))
        inflateValidate(&d->z, 0);
    return d->started;
}

/* One piece. NO: the data is wrong. */
static BOOL
decoder_run(BodyDecoder *d, const uint8_t *p, size_t n, NSMutableData *held, void (^emit)(const void *, size_t))
{
    uint8_t out[32768];
    size_t got;
    do {
        BOOL more, wrong;
        if (d->coding == CODING_BROTLI) {
            d->brotli.src_ptr = p;
            d->brotli.src_size = n;
            d->brotli.dst_ptr = out;
            d->brotli.dst_size = sizeof out;
            compression_status status = compression_stream_process(&d->brotli, 0);
            wrong = status == COMPRESSION_STATUS_ERROR;
            d->ended = status == COMPRESSION_STATUS_END;
            got = sizeof out - d->brotli.dst_size;
            p = d->brotli.src_ptr;
            n = d->brotli.src_size;
            more = !d->brotli.dst_size;
        } else {
            uInt take = (uInt)MIN(n, (size_t)UINT_MAX);
            d->z.next_in = (Bytef *)p;
            d->z.avail_in = take;
            d->z.next_out = out;
            d->z.avail_out = sizeof out;
            int status = inflate(&d->z, Z_NO_FLUSH);
            wrong = status != Z_OK && status != Z_STREAM_END && status != Z_BUF_ERROR;
            d->ended = status == Z_STREAM_END;
            got = sizeof out - d->z.avail_out;
            p += take - d->z.avail_in;
            n -= take - d->z.avail_in;
            more = !d->z.avail_out;
        }
        if (got && held)
            [held appendBytes:out length:got];
        else if (got)
            emit(out, got);
        if (wrong)
            return NO;
        if (!more && (!n || !got))
            break;
    } while (!d->ended);
    return YES;
}

BOOL
body_decoder_feed(BodyDecoder *d, const void *bytes, size_t n, void (^emit)(const void *p, size_t n))
{
    const uint8_t *p = bytes;
    if (d->ended || !n)
        return YES;
    BOOL first = !d->fed;
    /* (the first piece comes out only if all of it is right) */
    NSMutableData *held = first ? [NSMutableData data] : nil;
    if (!d->started) {
        if (d->coding == CODING_DEFLATE) {
            /* (zlib gets these two bytes with the rest: given apart, it lets more bad data pass) */
            if (d->firstCount + n < 2) {
                d->first[d->firstCount++] = *p;
                return YES;
            }
            if (d->firstCount) {
                NSMutableData *whole = [NSMutableData dataWithBytes:d->first length:1];
                [whole appendBytes:p length:n];
                p = [whole bytes];
                n++;
            }
            memcpy(d->first, p, 2);
        }
        if (!decoder_start(d))
            return NO;
    }
    d->fed = YES;
    BOOL right = d->ended || decoder_run(d, p, n, held, emit);
    if (first && !right)
        return NO;
    if ([held length])
        emit([held bytes], [held length]);
    if (!right)
        d->ended = YES;
    return YES;
}

void
body_decoder_free(BodyDecoder *d)
{
    if (d && d->started && d->coding == CODING_BROTLI)
        compression_stream_destroy(&d->brotli);
    else if (d && d->started)
        inflateEnd(&d->z);
    free(d);
}

/* The languages macOS sends for the user's first one. Languages it has no translation for are
   followed by English. */
static NSArray *
sent_languages(NSString *user)
{
    static NSDictionary *exact, *regions;
    static NSSet *bare;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        exact = [@{
            @"en-CA" : @[ @"en-CA", @"en-US", @"en" ], @"en-IN" : @[ @"en-IN", @"en-GB", @"en" ],
            @"en-AU" : @[ @"en-AU", @"en" ], @"en-GB" : @[ @"en-GB", @"en" ], @"en-ZA" : @[ @"en-GB", @"en" ],
            @"es" : @[ @"es-ES", @"es" ], @"es-ES" : @[ @"es-ES", @"es" ], @"es-MX" : @[ @"es-MX", @"es-419", @"es" ],
            @"pt" : @[ @"pt-BR", @"pt" ], @"pt-BR" : @[ @"pt-BR", @"pt" ], @"fr-CA" : @[ @"fr-CA", @"fr" ],
            @"zh-HK" : @[ @"zh-HK", @"zh-Hant" ], @"zh-TW" : @[ @"zh-TW", @"zh-Hant" ],
            @"zh-Hant-HK" : @[ @"zh-HK", @"zh-Hant" ], @"zh-Hant-MO" : @[ @"zh-HK", @"zh-Hant" ], @"zh-Hant" : @[ @"zh-TW", @"zh-Hant" ],
        } retain];
        regions = [@{
            @"en" : @"en-US", @"es" : @"es-419", @"pt" : @"pt-PT", @"fr" : @"fr-FR", @"de" : @"de-DE", @"it" : @"it-IT", @"ko" : @"ko-KR",
            @"nl" : @"nl-NL", @"sv" : @"sv-SE", @"da" : @"da-DK", @"nb" : @"nb-NO", @"he" : @"he-IL", @"uk" : @"uk-UA", @"tr" : @"tr-TR",
            @"pl" : @"pl-PL", @"fi" : @"fi-FI", @"th" : @"th-TH", @"vi" : @"vi-VN", @"hi" : @"hi-IN", @"id" : @"id-ID", @"cs" : @"cs-CZ",
            @"el" : @"el-GR", @"hu" : @"hu-HU", @"ro" : @"ro-RO", @"sk" : @"sk-SK", @"hr" : @"hr-HR", @"ca" : @"ca-ES", @"ms" : @"ms-MY",
            @"sl" : @"sl-SI",
        } retain];
        bare = [[NSSet alloc] initWithObjects:@"ja", @"ru", @"ar", nil];
    });
    NSArray *parts = [user componentsSeparatedByString:@"-"];
    NSString *language = parts[0];
    if ([language isEqualToString:@"no"])
        language = @"nb";
    if (exact[user])
        return exact[user];
    if ([language isEqualToString:@"yue"])
        return exact[@"zh-HK"];
    if ([language isEqualToString:@"zh"])
        return [parts containsObject:@"Hant"] ? exact[@"zh-Hant"] : @[ @"zh-CN", @"zh-Hans" ];
    if ([language isEqualToString:@"nn"])
        return @[ @"nn-NO", @"nn", @"nb-NO", @"nb" ];
    if ([bare containsObject:language])
        return @[ language ];
    if (regions[language])
        return @[ regions[language], language ];
    static NSString *const elsewhere[] = {@"et-EE", @"bg-BG", @"is-IS", @"az-AZ"};
    for (size_t i = 0; i < sizeof elsewhere / sizeof *elsewhere; i++)
        if ([elsewhere[i] hasPrefix:[language stringByAppendingString:@"-"]])
            return @[ elsewhere[i], language, @"en-US", @"en" ];
    BOOL script = [parts count] > 1 && [parts[1] length] == 4;
    if ([language isEqualToString:@"sr"] && !script)
        return @[ @"sr-RS", @"sr", @"en-US", @"en" ];
    return @[ script ? [NSString stringWithFormat:@"%@-%@", language, parts[1]] : language, @"en-US", @"en" ];
}

NSString *
accept_language(void)
{
    NSArray *user = [NSLocale preferredLanguages];
    NSMutableString *out = [NSMutableString string];
    int tenths = 10;
    for (NSString *language in sent_languages([user count] ? user[0] : @"en"))
        [out appendFormat:tenths == 10 ? @"%@" : @",%@;q=0.%d", language, tenths], tenths--;
    return out;
}
