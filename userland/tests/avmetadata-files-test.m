/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* What sound files and movies say of themselves, read as AVMetadataItems: ID3 tags of every version, ISO's and
 * QuickTime's user data, iTunes' items and AudioFile's info dictionary. The files are made here. The same lines on
 * macOS and on Finch. (Left out: ID3 frames with a group or a length of their own, which macOS reads as text.) */
#import <AVFoundation/AVFoundation.h>
#import <dlfcn.h>

static NSString *folder;

static NSData *
bytes(const char *b, size_t n)
{
    return [NSData dataWithBytes:b length:n];
}
#define B(literal) bytes(literal, sizeof literal - 1)

static NSData *
joined(NSArray<NSData *> *parts)
{
    NSMutableData *out = [NSMutableData data];
    for (NSData *d in parts)
        [out appendData:d];
    return out;
}

static NSData *
number(uint64_t v, int n)
{
    uint8_t b[8];
    for (int i = 0; i < n; i++)
        b[i] = (uint8_t)(v >> 8 * (n - 1 - i));
    return [NSData dataWithBytes:b length:(NSUInteger)n];
}

static void
show(NSString *space, NSArray<AVMetadataItem *> *items)
{
    for (AVMetadataItem *m in items) {
        id v = m.value;
        NSString *what = [v isKindOfClass:[NSData class]] ? [NSString stringWithFormat:@"%lu bytes %@", (unsigned long)[v length],
                                                             [[v subdataWithRange:NSMakeRange(0, MIN([v length], 12u))] base64EncodedStringWithOptions:0]]
                                                          : [NSString stringWithFormat:@"%@ '%@'", [v isKindOfClass:[NSNumber class]] ? @"number" : @"text",
                                                                                            [[v description] stringByReplacingOccurrencesOfString:@"\0" withString:@"<0>"]];
        NSMutableArray *extra = [NSMutableArray array];
        for (NSString *k in [m.extraAttributes.allKeys sortedArrayUsingSelector:@selector(compare:)])
            if (![k isEqualToString:@"dataTypeNamespace"])
                [extra addObject:[NSString stringWithFormat:@"%@=%@", k, m.extraAttributes[k]]];
        printf("%s%s [%s] %s %s %s (%s) {%s}\n", space.UTF8String, m.identifier.UTF8String ?: "-", [m.key description].UTF8String, m.commonKey.UTF8String ?: "-",
               [m.dataType stringByReplacingOccurrencesOfString:@"com.apple.metadata.datatype." withString:@""].UTF8String ?: "-", what.UTF8String,
               m.extendedLanguageTag.UTF8String ?: "-", [extra componentsJoinedByString:@" "].UTF8String);
    }
}

static void
show_file(NSString *name, NSString *extension, NSData *contents, BOOL sorted, BOOL track)
{
    static int count;
    NSString *path = [folder stringByAppendingPathComponent:[NSString stringWithFormat:@"%d.%@", count++, extension]];
    [contents writeToFile:path atomically:NO];
    AVURLAsset *asset = [AVURLAsset URLAssetWithURL:[NSURL fileURLWithPath:path] options:nil];
    id from = track ? (id)[asset tracks].firstObject : (id)asset;
    printf("== %s: %lu tracks, formats %s\n", name.UTF8String, (unsigned long)[asset tracks].count,
           [[[from availableMetadataFormats] sortedArrayUsingSelector:@selector(compare:)] componentsJoinedByString:@" "].UTF8String);
    NSArray *items = [from metadata];
    if (sorted)
        items = [items sortedArrayUsingComparator:^(AVMetadataItem *a, AVMetadataItem *b) { return [[a.key description] compare:[b.key description]]; }];
    show(@" ", items);
    show(@" common ", [from commonMetadata]);
    for (NSString *f in [[from availableMetadataFormats] sortedArrayUsingSelector:@selector(compare:)])
        printf(" %s: %lu\n", f.UTF8String, (unsigned long)[from metadataForFormat:f].count);
    [[NSFileManager defaultManager] removeItemAtPath:path error:NULL];
}

#pragma mark - ID3

static NSData *
frame(int version, const char *name, NSData *body)
{
    NSUInteger n = body.length;
    NSData *size = version == 4 ? number((n >> 7) << 8 | (n & 127), 4) : number(n, version == 2 ? 3 : 4);
    return joined(@[ bytes(name, version == 2 ? 3 : 4), size, version == 2 ? NSData.data : number(0, 2), body ]);
}

static NSData *
tag(int version, uint8_t flags, NSArray<NSData *> *frames)
{
    NSData *all = joined(frames);
    NSUInteger n = all.length;
    uint8_t head[] = {'I', 'D', '3', (uint8_t)version, 0, flags, (uint8_t)(n >> 21 & 127), (uint8_t)(n >> 14 & 127), (uint8_t)(n >> 7 & 127), (uint8_t)(n & 127)};
    return joined(@[ bytes((char *)head, 10), all ]);
}

static NSData *
sound(void)
{
    NSMutableData *out = [NSMutableData data];
    for (int i = 0; i < 20; i++) {
        [out appendData:B("\xff\xfb\x94\0")];
        [out increaseLengthBy:380];
    }
    return out;
}

static void
test_id3(void)
{
    static const char *const texts[][2] = {
        {"TIT1", "TT1"}, {"TIT2", "TT2"}, {"TIT3", "TT3"}, {"TPE1", "TP1"}, {"TPE2", "TP2"}, {"TPE3", "TP3"}, {"TPE4", "TP4"}, {"TALB", "TAL"}, {"TCOM", "TCM"},
        {"TEXT", "TXT"}, {"TCON", "TCO"}, {"TRCK", "TRK"}, {"TYER", "TYE"}, {"TDAT", "TDA"}, {"TIME", "TIM"}, {"TCOP", "TCR"}, {"TKEY", "TKE"}, {"TBPM", "TBP"},
        {"TSRC", "TRC"}, {"TENC", "TEN"}, {"TSSE", "TSS"}, {"TPOS", "TPA"}, {"TPUB", "TPB"}, {"TOPE", "TOA"}, {"TOFN", "TOF"}, {"TOLY", "TOL"}, {"TORY", "TOR"},
        {"TLAN", "TLA"}, {"TFLT", "TFT"}, {"TMED", "TMT"}, {"TLEN", "TLE"}, {"TDLY", "TDY"},
    };
    NSData *picture = B("\0image/png\0\3cover\0\x89PNGpicture");
    for (int version = 2; version < 6; version++) {
        NSMutableArray *frames = [NSMutableArray array];
        for (size_t i = 0; i < sizeof texts / sizeof *texts; i++)
            [frames addObject:frame(version, texts[i][version == 2], joined(@[ version == 4 ? B("\3") : B("\0"), [@(texts[i][0]) dataUsingEncoding:NSUTF8StringEncoding] ]))];
        [frames addObject:frame(version, version == 2 ? "COM" : "COMM", B("\0engwhat\0A comment"))];
        [frames addObject:frame(version, version == 2 ? "COM" : "COMM", B("\0deu\0Ein Kommentar"))];
        [frames addObject:frame(version, version == 2 ? "ULT" : "USLT", B("\0eng\0La la"))];
        [frames addObject:frame(version, version == 2 ? "PIC" : "APIC", version == 2 ? B("\0JPG\4back\0\xff\xd8picture") : picture)];
        [frames addObject:frame(version, version == 2 ? "TXX" : "TXXX", B("\0own\0value"))];
        [frames addObject:frame(version, version == 2 ? "WXX" : "WXXX", B("\0own\0http://a.b/"))];
        [frames addObject:frame(version, version == 2 ? "WAR" : "WOAR", B("http://a.b/"))];
        [frames addObject:frame(version, version == 2 ? "CNT" : "PCNT", B("\0\0\0\7"))];
        show_file([NSString stringWithFormat:@"ID3 2.%d", version], @"mp3", joined(@[ tag(version, 0, frames), sound() ]), NO, NO);
    }
    show_file(@"ID3 more", @"mp3", joined(@[ tag(3, 0, @[
        frame(3, "GEOB", B("\0text/plain\0file.txt\0what\0data")), frame(3, "PRIV", B("own.er\0\1\2")), frame(3, "UFID", B("http://id\0abc")), frame(3, "POPM", B("a@b\0\x80\0\0\0\1")),
        frame(3, "MCDI", B("abcd")), frame(3, "XYZW", B("zz")), frame(3, "TZZZ", B("\0unknown")), frame(3, "WCOM", B("http://shop")), frame(3, "TIT2", B("\1\xff\xfeH\0i\0\0\0")),
        frame(3, "TALB", B("\2\0H\0i")), frame(3, "TPE1", B("\3caf\xc3\xa9")), frame(3, "TCOM", B("\0")), frame(3, "TIT2", B("\0Second")),
        frame(3, "APIC", B("\0image/GIF\0\x15\0GIF")), frame(3, "APIC", B("\0image/jpg\0\x14x\0\xff\xd8")),
    ]), sound() ]), NO, NO);
    show_file(@"ID3 unsynchronised", @"mp3", joined(@[ tag(3, 0x80, @[ frame(3, "TIT2", B("\0Hello")), frame(3, "TALB", B("\1\xff\xfe" "A\0b\0")) ]), sound() ]), NO, NO);
    NSMutableData *old = [NSMutableData dataWithLength:128];
    [old replaceBytesInRange:NSMakeRange(0, 12) withBytes:"TAGOld title"];
    [old replaceBytesInRange:NSMakeRange(33, 30) withBytes:"Old artist                    "];
    [old replaceBytesInRange:NSMakeRange(63, 9) withBytes:"Old \xe4lbum"];
    [old replaceBytesInRange:NSMakeRange(93, 4) withBytes:"1977"];
    [old replaceBytesInRange:NSMakeRange(97, 11) withBytes:"Old comment"];
    [old replaceBytesInRange:NSMakeRange(126, 2) withBytes:"\7\x11"];
    show_file(@"ID3 1.1", @"mp3", joined(@[ sound(), old ]), NO, NO);
    show_file(@"ID3 both", @"mp3", joined(@[ tag(3, 0, @[ frame(3, "TIT2", B("\0New")) ]), sound(), old ]), NO, NO);
    [old replaceBytesInRange:NSMakeRange(125, 3) withBytes:"xx\xff"];
    show_file(@"ID3 1.0", @"mp3", joined(@[ sound(), old ]), NO, NO);
    show_file(@"no tag", @"mp3", sound(), NO, NO);
    NSMutableArray *genres = [NSMutableArray array];
    for (int i = 0; i < 150; i++)
        [genres addObject:frame(3, "TCON", [[NSString stringWithFormat:@"%c(%d)", 0, i] dataUsingEncoding:NSISOLatin1StringEncoding])];
    for (NSString *g in @[ @"(17)Rock", @"(17)Mine", @"17", @"(17)(18)", @"((17)", @"(RX)", @"(17", @" 17", @"Mine (17)", @"(17x)" ])
        [genres addObject:frame(3, "TCON", joined(@[ B("\0"), [g dataUsingEncoding:NSUTF8StringEncoding] ]))];
    show_file(@"ID3 genres", @"mp3", joined(@[ tag(3, 0, genres), sound() ]), NO, NO);

    NSData *t = tag(3, 0, @[ frame(3, "TIT2", B("\0In a chunk")), frame(3, "APIC", picture) ]);
    uint32_t n = (uint32_t)(t.length + (t.length & 1)), sizes[] = {36 + 1600 + 8 + n, 16, 8000, 16000, 1600, n};
    NSData *even = joined(@[ t, t.length & 1 ? B("\0") : NSData.data ]);
#define L(i) bytes((char *)&sizes[i], 4)
    show_file(@"WAVE with ID3", @"wav", joined(@[ B("RIFF"), L(0), B("WAVEfmt "), L(1), B("\1\0\1\0"), L(2), L(3), B("\2\0\20\0data"), L(4), [NSMutableData dataWithLength:1600], B("id3 "), L(5), even ]), NO, NO);
    NSData *list = B("LIST\x36\0\0\0INFOINAM\6\0\0\0Title\0IART\7\0\0\0Artist\0\0ICOP\2\0\0\0C\0ISFT\2\0\0\0S\0");
    sizes[0] = 36 + 1600 + (uint32_t)list.length;
    show_file(@"WAVE with INFO", @"wav", joined(@[ B("RIFF"), L(0), B("WAVEfmt "), L(1), B("\1\0\1\0"), L(2), L(3), B("\2\0\20\0"), list, B("data"), L(4), [NSMutableData dataWithLength:1600] ]), YES, NO);
    sizes[0] = 36 + 20 + (uint32_t)list.length;
    show_file(@"WAVE without sound", @"wav", joined(@[ B("RIFF"), L(0), B("WAVEfmt "), L(1), B("\1\0\1\0"), L(2), L(3), B("\2\0\20\0"), list ]), YES, NO);
}

#pragma mark - Movies

static NSData *
box(const char *name, NSData *body)
{
    return joined(@[ number(body.length + 8, 4), bytes(name, 4), body ]);
}

static uint32_t
be32(const uint8_t *p)
{
    return (uint32_t)p[0] << 24 | (uint32_t)p[1] << 16 | (uint32_t)p[2] << 8 | p[3];
}

/* A movie of a tenth of a second's sound, made once by an asset writer. */
static NSData *
movie(void)
{
    static NSData *made;
    if (made)
        return made;
    NSURL *url = [NSURL fileURLWithPath:[folder stringByAppendingPathComponent:@"base.mov"]];
    AVAssetWriter *w = [AVAssetWriter assetWriterWithURL:url fileType:AVFileTypeQuickTimeMovie error:NULL];
    AVAssetWriterInput *in = [AVAssetWriterInput assetWriterInputWithMediaType:AVMediaTypeAudio
        outputSettings:@{AVFormatIDKey : @(kAudioFormatLinearPCM), AVSampleRateKey : @8000, AVNumberOfChannelsKey : @1, AVLinearPCMBitDepthKey : @16,
                         AVLinearPCMIsBigEndianKey : @NO, AVLinearPCMIsFloatKey : @NO, AVLinearPCMIsNonInterleaved : @NO}];
    [w addInput:in];
    [w startWriting];
    [w startSessionAtSourceTime:kCMTimeZero];
    AudioStreamBasicDescription d = {8000, kAudioFormatLinearPCM, 12, 2, 1, 2, 1, 16, 0};
    CMFormatDescriptionRef f = NULL;
    CMBlockBufferRef b = NULL;
    CMSampleBufferRef s = NULL;
    CMAudioFormatDescriptionCreate(NULL, &d, 0, NULL, 0, NULL, NULL, &f);
    CMBlockBufferCreateWithMemoryBlock(NULL, NULL, 1600, NULL, NULL, 0, 1600, kCMBlockBufferAssureMemoryNowFlag, &b);
    CMBlockBufferFillDataBytes(0, b, 0, 1600);
    CMAudioSampleBufferCreateReadyWithPacketDescriptions(NULL, b, f, 800, kCMTimeZero, NULL, &s);
    while (!in.readyForMoreMediaData)
        usleep(1000);
    [in appendSampleBuffer:s];
    [in markAsFinished];
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    [w finishWritingWithCompletionHandler:^{ dispatch_semaphore_signal(done); }];
    dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
    made = [NSData dataWithContentsOfURL:url];
    [[NSFileManager defaultManager] removeItemAtURL:url error:NULL];
    return made;
}

/* The movie with other user data in it or in its track, as a file of a brand: the old 'moov' becomes free space. */
static NSData *
with_user_data(const char *brand, NSData *inMovie, NSData *inTrack)
{
    NSData *all = movie();
    const uint8_t *b = all.bytes;
    NSMutableData *out = [NSMutableData data], *moov = [NSMutableData data];
    for (NSUInteger at = 0; at + 8 <= all.length;) {
        uint32_t n = be32(b + at);
        if (n < 8 || n > all.length - at)
            break;
        if (!memcmp(b + at + 4, "ftyp", 4)) {
            [out appendData:joined(@[ number(20, 4), B("ftyp"), bytes(brand, 4), number(0, 4), bytes(brand, 4) ])];
            if (n > 20)
                [out appendData:box("free", [NSMutableData dataWithLength:n - 28])];
        } else if (!memcmp(b + at + 4, "moov", 4)) {
            [out appendData:box("free", [NSMutableData dataWithLength:n - 8])];
            for (uint32_t k = 8; k + 8 <= n; k += be32(b + at + k)) {
                NSData *body = [NSData dataWithBytes:b + at + k + 8 length:be32(b + at + k) - 8];
                if (!memcmp(b + at + k + 4, "trak", 4) && inTrack)
                    body = joined(@[ body, box("udta", inTrack) ]);
                [moov appendData:box((const char *)b + at + k + 4, body)];
            }
        } else {
            [out appendBytes:b + at length:n];
        }
        at += n;
    }
    if (inMovie)
        [moov appendData:box("udta", inMovie)];
    [out appendData:box("moov", moov)];
    return out;
}

static NSData *
item(const char *name, uint32_t kind, NSData *value)
{
    return box(name, box("data", joined(@[ number(kind, 4), number(0, 4), value ])));
}

static void
test_user_data(void)
{
#define EN "\0\0\0\0\x15\xc7"
    NSData *place = joined(@[ B(EN "Place\0\1"), number(2 * 65536 + 32768, 4), number(48 * 65536, 4), number(100 * 65536, 4), B("earth\0note\0") ]);
    NSData *all = joined(@[
        box("titl", B(EN "Title \xc3\xa4\0")), box("auth", B(EN "Author\0")), box("cprt", B(EN "C\0")), box("dscp", B(EN "D\0")), box("gnre", B(EN "G\0")),
        box("perf", B("\0\0\0\0\x1a\x41P\0")), box("coll", B(EN "Coll\0")), box("albm", B(EN "Album\0\7")), box("kywd", B(EN "\1\5one\0x")), box("loci", place),
        box("clsf", B("\0\0\0\0ABCD\0\1\x15\xc7" "Class\0")), box("yrrc", B("\0\0\0\0\x07\xcf")), box("urat", B("\0\0\0\0\0\0\0\4")), box("name", B("Name\0")), box("tagc", B("public.x\0y")),
        box("free", B("xx")), box("skip", B("xx")), box("hinf", B("xx")), box("tnam", B(EN "Track\0")), box("date", B("2001-02-03")), box("chpl", B("abcdef")), box("WLOC", B("\0\1\0\2")),
        box("\xa9nam", B("\0\3\x15\xc7" "abc")), box("\xa9xyz", B("\0\x12\x15\xc7+48.0000+002.5000/")),
    ]);
    NSData *odd = joined(@[
        box("titl", B(EN "no zero")), box("titl", B(EN "\xfe\xff\0A\0B\0\0")), box("titl", B(EN "\xff\xfeL\0\0\0")), box("titl", B(EN "a\0b\0")), box("auth", B("\0\0\0\0\x55\xc4x\0")),
        box("auth", B("\0\0\0\0\0\0x\0")), box("dscp", B(EN "\0")), box("dscp", B(EN)), box("gnre", B("\0\0")), box("cprt", B(EN "L\xe9\0")), box("yrrc", B("\0\0")), box("yrrc", B("\0\0\0\0\1\2\3")),
        box("urat", B("\0\0\0\0\7")), box("loci", B(EN "P\0")), box("coll", B(EN "C\0\5")), box("coll", B(EN "C\0\5\0")), box("date", NSData.data), box("date", B("2001\0x")), box("AllF", B("\1")),
    ]);
    struct { const char *brand; NSString *extension; } kinds[] = {{"M4A ", @"m4a"}, {"mp42", @"mp4"}, {"3gp5", @"3gp"}, {"qt  ", @"mov"}};
    for (size_t i = 0; i < 4; i++) {
        NSString *name = @(kinds[i].brand), *x = kinds[i].extension;
        show_file(name, x, with_user_data(kinds[i].brand, all, nil), NO, NO);
        show_file([name stringByAppendingString:@" odd"], x, with_user_data(kinds[i].brand, odd, nil), NO, NO);
        show_file([name stringByAppendingString:@" track"], x, with_user_data(kinds[i].brand, nil, all), NO, YES);
        show_file([name stringByAppendingString:@" empty"], x, with_user_data(kinds[i].brand, NSData.data, NSData.data), NO, NO);
        show_file([name stringByAppendingString:@" none"], x, with_user_data(kinds[i].brand, nil, nil), NO, NO);
    }
    show_file(@"QuickTime texts", @"mov", with_user_data("qt  ", joined(@[
        box("\xa9nam", B("\0\3\0\0abc")), box("\xa9" "ART", B("\0\2\0\x0e" "ab")), box("\xa9" "cmt", B("\0\3\x7f\xff\x8a" "bc")), box("\xa9inf", B("\0\2\x15\xc7\xc3x")),
        box("\xa9" "alb", B("\0\3\0\1fra\0\3\0\0eng")), box("\xa9" "day", B("\0\4\x55\xc4" "2001")), box("\xa9mak", B("\0\0\x15\xc7")), box("\xa9swr", B("\0\x08\x15\xc7" "ab")),
        box("\xa9prd", B("\0\4\x15\xc7\xfe\xff\0A")), box("\xa9src", B("ab")), box("name", B("Name\0")),
    ]), nil), NO, NO);
    NSData *handler = box("hdlr", B("\0\0\0\0\0\0\0\0mdirappl\0\0\0\0\0\0\0\0\0"));
    NSData *list = joined(@[
        item("\xa9nam", 1, B("Title")), item("\xa9" "ART", 1, B("Artist")), item("\xa9" "ART", 1, B("Second")), item("\xa9" "alb", 2, B("\0A")), item("\xa9" "cmt", 1, NSData.data),
        item("trkn", 0, B("\0\0\0\3\0\14\0\0")), item("tmpo", 21, B("\0\170")), item("tmpo", 21, B("\1")), item("cpil", 21, B("\1")), item("tmpo", 0, B("\0\0\0\120")), item("covr", 14, B("\x89PNG")),
        item("covr", 13, B("\xff\xd8")), item("gnre", 0, B("\0\22")), item("cprt", 1, B("iTunes")), item("\xa9too", 1, B("Tool")),
        box("----", joined(@[ box("mean", B("\0\0\0\0com.apple.iTunes")), box("name", B("\0\0\0\0OWN")), box("data", B("\0\0\0\1\0\0\0\0own")) ])),
    ]);
    NSData *meta = box("meta", joined(@[ number(0, 4), handler, box("ilst", list) ]));
    show_file(@"iTunes' items", @"m4a", with_user_data("M4A ", meta, nil), NO, NO);
    show_file(@"iTunes' items and others", @"m4a", with_user_data("M4A ", joined(@[ box("cprt", B(EN "ISO\0")), box("auth", B(EN "Author\0")), meta ]), nil), NO, NO);
    show_file(@"iTunes' items in QuickTime", @"mov", with_user_data("qt  ", joined(@[ box("\xa9nam", B("\0\3\x15\xc7" "abc")), meta ]), nil), NO, NO);
}

static void
test_keys(void)
{
    for (NSArray *k in @[ @[ @"org.id3", @"TT2" ], @[ @"org.id3", @"TIT2" ], @[ @"org.id3", @"PIC" ], @[ @"caaf", @"info-title" ], @[ @"caaf", @"info-own" ], @[ @"vorb", @"TITLE" ], @[ @"uiso", @"tnam" ] ]) {
        AVMutableMetadataItem *m = [AVMutableMetadataItem metadataItem];
        m.keySpace = k[0];
        m.key = k[1];
        printf("%s %s: %s %s %s\n", [k[0] UTF8String], [k[1] UTF8String], [AVMetadataItem identifierForKey:k[1] keySpace:k[0]].UTF8String ?: "-", m.identifier.UTF8String ?: "-", m.commonKey.UTF8String ?: "-");
    }
}

int
main(void)
{
    @autoreleasepool {
        Dl_info where;
        if (dladdr((__bridge void *)[AVURLAsset class], &where))
            fprintf(stderr, "%s\n", where.dli_fname);
        folder = [NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"finch-avmetadata-%d", getpid()]];
        [[NSFileManager defaultManager] createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:NULL];
        test_id3();
        test_user_data();
        test_keys();
        [[NSFileManager defaultManager] removeItemAtPath:folder error:NULL];
    }
    return 0;
}
