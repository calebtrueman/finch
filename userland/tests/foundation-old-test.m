/* SPDX-License-Identifier: MIT OR Apache-2.0
 * finch-foundation-old-test: the old methods Foundation's headers still declare: C strings,
 * file attributes, mapped data, URL resources, 10.0 formatters, ordered performs, scripting.
 * For the diff between Apple's Foundation and Finch's. */
#import <Foundation/Foundation.h>
#include <objc/runtime.h>
#include <sys/xattr.h>

#define D(...) [[(id)(__VA_ARGS__) description] UTF8String]
#define TRY(what, ...)                                                               \
    @try {                                                                           \
        printf("%s: ", what);                                                        \
        __VA_ARGS__;                                                                 \
        printf("\n");                                                                \
    } @catch (NSException *x) {                                                      \
        printf("%s | %s\n", x.name.UTF8String, x.reason.UTF8String);                 \
    }

static void
hex(const char *p, size_t n)
{
    for (size_t i = 0; i < n; i++) printf("%02x ", (unsigned char)p[i]);
}

#pragma mark Strings

static void
c_strings(void)
{
    for (NSString *s in @[ @"", @"abc", @"caf\u00e9", @"\u20ac5", @"\u65e5x", @"a\U0001F600b", @"e\u0301", @"a\u201cb\u2122" ]) {
        printf("== %s, %lu\n", s.UTF8String, (unsigned long)[s cStringLength]);
        TRY("cString", hex([s cString], strlen([s cString]) + 1));
        TRY("lossy", hex([s lossyCString], strlen([s lossyCString]) + 1));
        for (NSUInteger max = 0; max < 6; max++) {
            char b[8], c[8];
            memset(b, 'z', 8);
            memset(c, 'z', 8);
            NSRange left = { 77, 77 };
            TRY("bounded", [s getCString:b maxLength:max]; hex(b, 8));
            TRY("range", [s getCString:c maxLength:max range:NSMakeRange(0, s.length) remainingRange:&left]; hex(c, 8);
                printf("%lu %lu", (unsigned long)left.location, (unsigned long)left.length));
        }
        char b[32];
        memset(b, 'z', 32);
        TRY("unbounded", [s getCString:b]; hex(b, 8));
    }
    const char bytes[] = { 'c', (char)0xe9, (char)0x8e, (char)0xca, 0 };
    NSString *(^with)(const char *) = ^(const char *p) { return (NSString *)[NSString stringWithCString:p]; };
    TRY("with", printf("%s", with(bytes).UTF8String));
    TRY("NULL", printf("%s", with(NULL).UTF8String));
    TRY("lengths", for (NSUInteger n = 0; n < 5; n++) printf("%s|", D([NSString stringWithCString:bytes length:n])));
    TRY("a zero", printf("%lu", (unsigned long)[(NSString *)[NSString stringWithCString:"a\0b" length:3] length]));
    TRY("no copy", NSString *s = [[NSString alloc] initWithCStringNoCopy:strdup("caf\x8e") length:4 freeWhenDone:YES]; printf("%s", D(s)));
    TRY("mutable", NSMutableString *s = [NSMutableString stringWithCString:"ab"]; [s appendString:@"c"]; printf("%s", D(s)));
}

static void
string_files(NSString *p)
{
    NSURL *u = [NSURL fileURLWithPath:p];
    const struct { const char *bytes; NSUInteger length; } files[] = {
        { "caf\xc3\xa9", 5 }, { "\xff\xfe" "a\0b\0", 6 }, { "\xfe\xff\0a", 4 }, { "caf\x8e", 4 }, { "\xef\xbb\xbf" "abc", 6 }, { "", 0 },
    };
    for (size_t i = 0; i < sizeof files / sizeof *files; i++) {
        [[NSData dataWithBytes:files[i].bytes length:files[i].length] writeToFile:p atomically:NO];
        printf("file %zu: [%s] [%s] [%s] [%s]\n", i, D([[NSString alloc] initWithContentsOfFile:p]), D([NSString stringWithContentsOfFile:p]),
            D([[NSString alloc] initWithContentsOfURL:u]), D([NSString stringWithContentsOfURL:u]));
    }
    printf("none [%s] [%s]\n", D([NSString stringWithContentsOfFile:@"/nonexistent"]), D([[NSString alloc] initWithContentsOfFile:(id)nil]));
    for (NSString *s in @[ @"abc", @"caf\u00e9", @"\u65e5" ])
        for (int k = 0; k < 4; k++) {
            unlink(p.UTF8String);
            BOOL ok = k < 2 ? [s writeToFile:p atomically:k] : [s writeToURL:u atomically:k - 2];
            char tag[64] = { 0 };
            getxattr(p.UTF8String, "com.apple.TextEncoding", tag, 63, 0, 0);
            printf("write %d %s %s\n", ok, D([NSData dataWithContentsOfFile:p]), tag);
        }
    printf("write %d %d %d\n", [@"a" writeToURL:(id)nil atomically:NO], [@"a" writeToURL:[NSURL fileURLWithPath:@"/nonexistent/x"] atomically:YES],
        [@"a" writeToURL:[NSURL URLWithString:@"http://a/b"] atomically:YES]);
}

#pragma mark Files

static void
files(NSString *d)
{
    NSFileManager *f = [NSFileManager defaultManager];
    NSString *p = [d stringByAppendingPathComponent:@"f"], *l = [d stringByAppendingPathComponent:@"l"], *dangling = [d stringByAppendingPathComponent:@"dangling"];
    [@"abc" writeToFile:p atomically:NO encoding:NSUTF8StringEncoding error:NULL];
    printf("directories %d %d %d %d\n", [f createDirectoryAtPath:[d stringByAppendingPathComponent:@"new"] attributes:@{ NSFilePosixPermissions : @0700 }],
        [f createDirectoryAtPath:d attributes:nil], [f createDirectoryAtPath:[d stringByAppendingPathComponent:@"x/y"] attributes:nil],
        [f createDirectoryAtPath:(id)nil attributes:nil]);
    printf("links %d %d %d\n", [f createSymbolicLinkAtPath:l pathContent:@"f"], [f createSymbolicLinkAtPath:l pathContent:@"f"],
        [f createSymbolicLinkAtPath:dangling pathContent:@"no/where"]);
    printf("contents %s %s %s\n", D([f pathContentOfSymbolicLinkAtPath:l]), D([f pathContentOfSymbolicLinkAtPath:p]), D([f pathContentOfSymbolicLinkAtPath:@"/nonexistent"]));
    printf("directory %s %s %s\n", [[[f directoryContentsAtPath:d] sortedArrayUsingSelector:@selector(compare:)] componentsJoinedByString:@","].UTF8String,
        D([f directoryContentsAtPath:p]), D([f directoryContentsAtPath:(id)nil]));
    for (NSString *q in @[ p, l, dangling, d, @"/nonexistent" ])
        for (int follow = 0; follow < 2; follow++) {
            NSDictionary *a = [f fileAttributesAtPath:q traverseLink:follow];
            printf("attributes %s %s %lo\n", D(a.fileType), [a.fileType isEqual:NSFileTypeDirectory] ? "" : D(a[NSFileSize]), (unsigned long)a.filePosixPermissions);
        }
    printf("system %s %s\n", [[[[f fileSystemAttributesAtPath:d] allKeys] sortedArrayUsingSelector:@selector(compare:)] componentsJoinedByString:@" "].UTF8String,
        D([f fileSystemAttributesAtPath:@"/nonexistent"]));
    printf("change %d %lo", [f changeFileAttributes:@{ NSFilePosixPermissions : @0600 } atPath:p], (unsigned long)[f fileAttributesAtPath:p traverseLink:NO].filePosixPermissions);
    printf(" %d %d\n", [f changeFileAttributes:@{ NSFilePosixPermissions : @0600 } atPath:@"/nonexistent"], [f changeFileAttributes:(id)nil atPath:p]);

    NSData *data = [@"abcd" dataUsingEncoding:NSUTF8StringEncoding];
    char b[5] = { 0 };
    [data getBytes:b];
    printf("data %s %s %s %s\n", b, D([data base64Encoding]), D([NSData dataWithContentsOfMappedFile:p]), D([NSData dataWithContentsOfMappedFile:@"/nonexistent"]));
    for (NSString *s in @[ @"YWJj", @"YW Jj", @"YWJ", @"!!", @"", @"YWJj====", @"YQ==", @"YQ" ]) printf("base64 %s %s\n", s.UTF8String, D([[NSData alloc] initWithBase64Encoding:s]));
    __unsafe_unretained id o[3] = { nil };
    [@[ @1, @2, @3 ] getObjects:o];
    printf("objects %s %s\n", D(o[0]), D(o[2]));

    NSURL *u = [NSURL fileURLWithPath:p];
    printf("resource %s %s %s\n", D([u resourceDataUsingCache:YES]), D([u resourceDataUsingCache:NO]), D([[NSURL fileURLWithPath:@"/nonexistent"] resourceDataUsingCache:NO]));
    printf("property %s %d %s\n", D([u propertyForKey:NSFileSize]), [u setProperty:@1 forKey:@"x"], D([u propertyForKey:@"x"]));
    printf("set %d %s %d\n", [u setResourceData:data], D([NSData dataWithContentsOfFile:p]), [u setResourceData:(id)nil]);
    NSURLHandle *h = [u URLHandleUsingCache:YES];
    printf("handle %s %d %d %s\n", object_getClassName(h), h == [u URLHandleUsingCache:YES], h == [u URLHandleUsingCache:NO],
        object_getClassName([[NSURL URLWithString:@"http://bar"] URLHandleUsingCache:YES]));
    printf("domains %d %d\n", [[[NSUserDefaults standardUserDefaults] persistentDomainNames] containsObject:NSGlobalDomain],
        [[[NSUserDefaults standardUserDefaults] persistentDomainNames] containsObject:@"finch-none"]);
}

#pragma mark Formatters

static void
numbers(void)
{
    NSNumberFormatter *f = [[NSNumberFormatter alloc] init];
    f.locale = [NSLocale localeWithLocaleIdentifier:@"en_US"];
    printf("has %d [%s] localizes %d zero %s nil [%s] nan %s\n", f.hasThousandSeparators, D(f.thousandSeparator), f.localizesFormat, D(f.attributedStringForZero),
        D(f.attributedStringForNil.string), D(f.attributedStringForNotANumber));
    f.hasThousandSeparators = YES;
    printf("%d %s\n", f.usesGroupingSeparator, D([f stringFromNumber:@1234567]));
    f.thousandSeparator = @"_";
    printf("%s %s\n", D(f.groupingSeparator), D([f stringFromNumber:@1234567]));
    f.thousandSeparator = nil;
    printf("%s\n", D(f.thousandSeparator));
    f.hasThousandSeparators = NO;
    printf("%d %s\n", f.usesGroupingSeparator, D([f stringFromNumber:@1234567]));
    f.localizesFormat = NO;
    printf("%d\n", f.localizesFormat);
    NSAttributedString *z = [[NSAttributedString alloc] initWithString:@"z" attributes:@{ @"a" : @1 }];
    f.attributedStringForZero = z;
    printf("%s %s %s %s\n", D(f.zeroSymbol), D(f.textAttributesForZero), D([f stringForObjectValue:@0]), D([f attributedStringForObjectValue:@0 withDefaultAttributes:@{ @"k" : @1 }]));
    f.textAttributesForZero = @{ @"b" : @2 };
    f.zeroSymbol = @"other";
    printf("%s\n", D(f.attributedStringForZero));
    f.attributedStringForZero = nil;
    printf("%s %s\n", D(f.attributedStringForZero), D(f.zeroSymbol));
    f.attributedStringForNil = z;
    printf("%s %s %s %s\n", D(f.nilSymbol), D([f stringForObjectValue:(id)nil]), D([f stringFromNumber:(id)nil]), D([f attributedStringForObjectValue:(id)nil withDefaultAttributes:nil]));
    f.attributedStringForNil = nil;
    printf("%s %s\n", D(f.nilSymbol), D(f.attributedStringForNil));
    f.attributedStringForNotANumber = z;
    printf("%s %s\n", D(f.notANumberSymbol), D([f attributedStringForObjectValue:[NSDecimalNumber notANumber] withDefaultAttributes:nil]));
    f.attributedStringForNotANumber = nil;
    printf("%s\n", D(f.notANumberSymbol));

    NSNumberFormatter *g = [[NSNumberFormatter alloc] init];
    g.locale = f.locale;
    g.numberStyle = NSNumberFormatterDecimalStyle;
    g.textAttributesForZero = @{ @"x" : @"zero" };
    g.textAttributesForNotANumber = @{ @"x" : @"nan" };
    g.textAttributesForPositiveInfinity = @{ @"x" : @"infinite" };
    g.textAttributesForNegativeInfinity = @{ @"x" : @"-infinite" };
    g.textAttributesForPositiveValues = @{ @"x" : @"positive" };
    g.textAttributesForNegativeValues = @{ @"x" : @"negative" };
    for (id n in @[ @0, @3, @-3, @(NAN), @(INFINITY), @(-INFINITY), @"3", [NSNull null] ])
        printf("%s\n", D([[g copy] attributedStringForObjectValue:n withDefaultAttributes:@{ @"k" : @1, @"x" : @0 }]));
    [g setFormat:@"#,##0.00;zip;(#,##0.00)"];
    printf("%s %s %s\n", D([g stringForObjectValue:@1234.5]), D([g stringForObjectValue:@0]), D([g stringForObjectValue:@-3]));

    for (NSUInteger mode = 0; mode < 7; mode++) {
        f.roundingMode = (NSNumberFormatterRoundingMode)mode;
        printf("rounding %lu %lu %d\n", (unsigned long)mode, (unsigned long)f.roundingBehavior.roundingMode, f.roundingBehavior.scale);
    }
    for (NSUInteger mode = 0; mode < 4; mode++) {
        f.roundingBehavior = [NSDecimalNumberHandler decimalNumberHandlerWithRoundingMode:(NSRoundingMode)mode scale:2 raiseOnExactness:YES raiseOnOverflow:NO
            raiseOnUnderflow:NO raiseOnDivideByZero:NO];
        printf("behaviour %lu %lu\n", (unsigned long)mode, (unsigned long)f.roundingMode);
    }

    g = [[NSNumberFormatter alloc] init];
    g.locale = f.locale;
    g.numberStyle = NSNumberFormatterDecimalStyle;
    for (int limited = 0; limited < 2; limited++) {
        if (limited) g.minimum = @5, g.maximum = @20;
        for (NSString *s in @[ @"12", @"12abc", @"abc", @"x12 y", @"1,234.5", @"-3 ", @"" ])
            for (int k = 0; k < 4; k++) {
                NSRange r = k == 1 && s.length ? NSMakeRange(1, s.length - 1) : NSMakeRange(0, k == 2 ? MIN(s.length, (NSUInteger)1) : s.length);
                id o = @"unset";
                NSError *e = nil;
                BOOL ok = [g getObjectValue:&o forString:s range:k == 3 ? NULL : &r error:&e];
                printf("read [%s] %d: %d %s {%lu, %lu} %s %ld %s %s\n", s.UTF8String, k, ok, D(o), (unsigned long)r.location, (unsigned long)r.length, D(e.domain), (long)e.code,
                    D(e.localizedDescription), [[e.userInfo.allKeys sortedArrayUsingSelector:@selector(compare:)] componentsJoinedByString:@","].UTF8String);
            }
    }
}

static void
dates(void)
{
    [NSTimeZone setDefaultTimeZone:[NSTimeZone timeZoneWithName:@"GMT"]];
    NSDateFormatter *plain = [[NSDateFormatter alloc] init];
    plain.dateFormat = @"yyyy-MM-dd HH:mm";
    printf("plain %d\n", [plain allowsNaturalLanguage]);
    NSArray *words = @[ @"2020-01-02 03:04", @"today", @"tomorrow", @"yesterday", @"noon", @"midnight", @"next Tuesday", @"last Tuesday", @"Tuesday", @"this Friday", @"next week",
        @"last month", @"next year", @"tomorrow at noon", @"yesterday at 5 pm", @"5 pm", @"17:30", @"noon tomorrow", @"next Tuesday at 3:15 pm", @"dinner", @"3/4/2020",
        @"4 March 2020", @"March 4, 2020", @"March 4", @"3/4", @"junk", @"" ];
    for (int natural = 0; natural < 2; natural++) {
        NSDateFormatter *f = [[NSDateFormatter alloc] initWithDateFormat:@"%Y-%m-%d %H:%M" allowNaturalLanguage:natural];
        printf("%d %lu %s [%s]\n", [f allowsNaturalLanguage], (unsigned long)f.formatterBehavior, D([f dateFormat]), D([f stringForObjectValue:[NSDate dateWithTimeIntervalSince1970:86400]]));
        for (NSString *s in words) {
            id o = nil;
            BOOL ok = [f getObjectValue:&o forString:s errorDescription:NULL];
            printf("  [%s] %d %s\n", s.UTF8String, ok, o ? D([plain stringFromDate:o]) : "nil");
        }
    }
}

static void
attributed(void)
{
    /* (each character's attributes: how the runs are cut isn't compared) */
    void (^show)(NSAttributedString *) = ^(NSAttributedString *s) {
        for (NSUInteger i = 0; i < s.length; i++) {
            NSDictionary *a = [s attributesAtIndex:i effectiveRange:NULL];
            printf("%s", [s.string substringWithRange:NSMakeRange(i, 1)].UTF8String);
            for (NSString *k in [a.allKeys sortedArrayUsingSelector:@selector(compare:)]) printf("/%s%s", k.UTF8String, D(a[k]));
        }
        printf("\n");
    };
    NSAttributedString *own = [[NSAttributedString alloc] initWithString:@"AB" attributes:@{ @"w" : @2, @"q" : @9 }];
    NSMutableAttributedString *f = [[NSMutableAttributedString alloc] initWithString:@"%% %d of %@" attributes:@{ @"q" : @1 }];
    [f addAttribute:@"v" value:@3 range:NSMakeRange(8, 2)];
    NSAttributedString *moved = [[NSAttributedString alloc] initWithString:@"%2$@, %1$05d" attributes:@{ @"q" : @1 }];
    NSAttributedString *more = [[NSAttributedString alloc] initWithString:@"%*d|%.2f|%s|%c|%lld|%@" attributes:@{ @"q" : @1 }];
    for (NSUInteger options = 0; options < 4; options++) {
        show([NSAttributedString localizedAttributedStringWithFormat:f options:options context:@{}, 3, own]);
        show([NSAttributedString localizedAttributedStringWithFormat:moved options:options context:@{}, 3, own]);
        show([NSAttributedString localizedAttributedStringWithFormat:more options:options context:@{}, 4, 7, 2.5, "str", 'x', 1LL << 40, @"end"]);
    }
    show([NSAttributedString localizedAttributedStringWithFormat:f context:@{}, 3, own]);
    show([own attributedStringByInflectingString]);
}

#pragma mark Run loops

static NSMutableString *heard;

@interface Listener : NSObject <NSMachPortDelegate>
@end
@implementation Listener
- (void)a:(id)x { [heard appendFormat:@"a%@ ", x]; }
- (void)b:(id)x { [heard appendFormat:@"b%@ ", x]; }
- (void)again:(id)x
{
    [heard appendString:@"again "];
    [[NSRunLoop currentRunLoop] performSelector:@selector(a:) target:self argument:x order:0 modes:@[ NSDefaultRunLoopMode ]];
}
- (void)handleMachMessage:(void *)message
{
    (void)message;
    [heard appendString:@"mach "];
}
@end

static void
turn(const char *what, NSRunLoopMode mode)
{
    BOOL ran = [[NSRunLoop currentRunLoop] runMode:mode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
    printf("%s: %d %s\n", what, ran, heard.UTF8String);
    [heard setString:@""];
}

static void
run_loops(void)
{
    heard = [NSMutableString string];
    Listener *p = [[Listener alloc] init];
    NSRunLoop *l = [NSRunLoop currentRunLoop];
    NSArray *modes = @[ NSDefaultRunLoopMode ];
    [l performSelector:@selector(a:) target:p argument:@3 order:3 modes:modes];
    [l performSelector:@selector(a:) target:p argument:@"max" order:NSUIntegerMax modes:modes];
    [l performSelector:@selector(a:) target:p argument:@1 order:1 modes:modes];
    [l performSelector:@selector(a:) target:p argument:@"1b" order:1 modes:modes];
    [l performSelector:@selector(b:) target:p argument:@2 order:2 modes:modes];
    turn("ordered", NSDefaultRunLoopMode);
    turn("once", NSDefaultRunLoopMode);
    [l performSelector:@selector(a:) target:p argument:@1 order:1 modes:modes];
    [l performSelector:@selector(a:) target:p argument:@2 order:1 modes:modes];
    [l performSelector:@selector(b:) target:p argument:@1 order:1 modes:modes];
    [l cancelPerformSelector:@selector(a:) target:p argument:[NSNumber numberWithInt:1]];
    turn("cancelled one", NSDefaultRunLoopMode);
    [l performSelector:@selector(a:) target:p argument:@1 order:1 modes:modes];
    [l performSelector:@selector(b:) target:p argument:@1 order:1 modes:modes];
    [p performSelector:@selector(a:) withObject:@"later" afterDelay:0];
    [l cancelPerformSelectorsWithTarget:p];
    usleep(20000);   /* (until the timer of "later" is due) */
    turn("cancelled all", NSDefaultRunLoopMode);
    [l performSelector:@selector(again:) target:p argument:@1 order:1 modes:modes];
    turn("again", NSDefaultRunLoopMode);
    turn("after", NSDefaultRunLoopMode);
    [l performSelector:@selector(a:) target:p argument:@1 order:1 modes:@[ @"other" ]];
    turn("another mode's", NSDefaultRunLoopMode);
    turn("the empty mode", @"other");
    [l cancelPerformSelectorsWithTarget:p];
    [l performSelector:@selector(a:) target:p argument:@1 order:1 modes:@[ NSRunLoopCommonModes ]];
    [l performSelector:@selector(b:) target:p argument:@1 order:1 modes:@[]];
    turn("common", NSDefaultRunLoopMode);
    NSPort *port = [NSMachPort port];
    port.delegate = (id)p;
    [l addPort:port forMode:@"port"];
    turn("port", @"port");
    [port sendBeforeDate:[NSDate dateWithTimeIntervalSinceNow:1] msgid:7 components:nil from:nil reserved:port.reservedSpaceLength];
    [l performSelector:@selector(a:) target:p argument:@"with the port" order:1 modes:@[ @"port" ]];
    turn("message", @"port");
    [l removePort:port forMode:@"port"];
    turn("removed", @"port");
    [l configureAsServer];
}

#pragma mark Scripting

@interface Kid : NSObject <NSCopying>
@property(copy) NSString *title;
@property int age;
@end
@implementation Kid
- (id)copyWithZone:(NSZone *)zone
{
    Kid *k = [[Kid allocWithZone:zone] init];
    k.title = self.title;
    k.age = self.age;
    return k;
}
- (NSString *)description { return [NSString stringWithFormat:@"<%@ %d>", self.title, self.age]; }
- (void)setScriptingProperties:(NSDictionary *)p
{
    printf("properties %s ", [[p.allKeys sortedArrayUsingSelector:@selector(compare:)] componentsJoinedByString:@","].UTF8String);
    [super setScriptingProperties:p];
}
@end

@interface Box : NSObject
@property(strong) NSMutableArray *kids;
@property(strong) Kid *one;
@end
@implementation Box
@end

static void
scripting(void)
{
    Box *b = [[Box alloc] init];
    Kid *k = [[Kid alloc] init];
    k.title = @"t";
    b.kids = [NSMutableArray arrayWithObject:k];
    b.one = k;
    TRY("none declared", printf("%lu", (unsigned long)b.scriptingProperties.count));
    TRY("set", k.scriptingProperties = @{ @"title" : @"new", @"age" : @"7" }; printf("%s", D(k)));
    TRY("set nothing", k.scriptingProperties = nil);
    TRY("new", printf("%s %lu", D([b newScriptingObjectOfClass:[Kid class] forValueForKey:@"kids" withContentsValue:nil properties:@{}]), (unsigned long)b.kids.count));
    TRY("new with", printf("%s", D([b newScriptingObjectOfClass:[Kid class] forValueForKey:@"zork" withContentsValue:nil properties:@{ @"title" : @"q" }])));
    TRY("copy", printf("%s", D([b copyScriptingValue:k forKey:@"one" withProperties:@{ @"title" : @"cc" }])));
    TRY("copy without", printf("%s", D([b copyScriptingValue:k forKey:@"one" withProperties:(id)nil])));
    TRY("copy what can't be", printf("%s", D([b copyScriptingValue:[[NSObject alloc] init] forKey:@"one" withProperties:@{}])));
    TRY("copy nil", printf("%s", D([b copyScriptingValue:(id)nil forKey:@"one" withProperties:@{}])));
    TRY("specifier nil", printf("%s", D([b scriptingValueForSpecifier:(id)nil])));
}

int
main(void)
{
    @autoreleasepool {
        NSString *d = [NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"finch-old-%d", getpid()]];
        [[NSFileManager defaultManager] createDirectoryAtPath:d withIntermediateDirectories:YES attributes:nil error:NULL];
        c_strings();
        string_files([d stringByAppendingPathComponent:@"text"]);
        files(d);
        [[NSFileManager defaultManager] removeItemAtPath:d error:NULL];
        numbers();
        dates();
        attributed();
        run_loops();
        scripting();
    }
    return 0;
}
