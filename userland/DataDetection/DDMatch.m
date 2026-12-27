/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * DataDetection's Objective-C classes: one kind of match each, and Finch's way of making
 * them. NSDataDetector finds links, email addresses and phone numbers, and with its finder
 * (Foundation's NSDataDetectorFinder.m) dates, postal addresses and flights; amounts of money,
 * parcels and measurements are found here, by patterns written from what Apple's finds.
 * NSPasteboard's detection and the Swift API (DataDetection.swift) both go through
 * +_finchMatchesInString:date:timeZone:.
 */
#import <DataDetection/DataDetection.h>

@interface NSDataDetector (FinchFinder)
+ (NSArray<NSDictionary *> *)_finchFind:(NSString *)string
                                  range:(NSRange)range
                                  types:(NSTextCheckingTypes)types
                                  taken:(NSIndexSet *)taken
                                    now:(NSDate *)date
                               timeZone:(NSTimeZone *)zone;
@end

@interface DDMatch ()
@property (nonatomic, readonly) NSRange matchedRange;
- (instancetype)initWithString:(NSString *)string range:(NSRange)range;
@end

@interface DDMatch (FinchDetection)
+ (NSArray<DDMatch *> *)_finchMatchesInString:(NSString *)string;
+ (NSArray<DDMatch *> *)_finchMatchesInString:(NSString *)string date:(NSDate *)date timeZone:(NSTimeZone *)zone;
@end

/* (Swift's only: Objective-C has no class for it) */
@interface _FinchMatchMeasurement : DDMatch
@property (nonatomic) double value;
@property (nonatomic, copy) NSString *unit;
@end

@implementation DDMatch
@synthesize matchedString = _matchedString, matchedRange = _matchedRange;

- (instancetype)initWithString:(NSString *)string range:(NSRange)range
{
    if ((self = [super init])) {
        _matchedString = [[string substringWithRange:range] copy];
        _matchedRange = range;
    }
    return self;
}
- (void)dealloc
{
    [_matchedString release];
    [super dealloc];
}
@end

@implementation DDMatchLink
@synthesize URL = _URL;
- (instancetype)initWithString:(NSString *)string range:(NSRange)range URL:(NSURL *)url
{
    if ((self = [super initWithString:string range:range]))
        _URL = [url retain];
    return self;
}
- (void)dealloc
{
    [_URL release];
    [super dealloc];
}
@end

@implementation DDMatchPhoneNumber
@synthesize phoneNumber = _phoneNumber, label = _label;
- (instancetype)initWithString:(NSString *)string range:(NSRange)range label:(NSString *)label
{
    if ((self = [super initWithString:string range:range])) {
        _phoneNumber = [self.matchedString copy];
        _label = [label copy];
    }
    return self;
}
- (void)dealloc
{
    [_phoneNumber release];
    [_label release];
    [super dealloc];
}
@end

@implementation DDMatchEmailAddress
@synthesize emailAddress = _emailAddress, label = _label;
- (instancetype)initWithString:(NSString *)string range:(NSRange)range label:(NSString *)label
{
    if ((self = [super initWithString:string range:range])) {
        _emailAddress = [self.matchedString copy];
        _label = [label copy];
    }
    return self;
}
- (void)dealloc
{
    [_emailAddress release];
    [_label release];
    [super dealloc];
}
@end

@interface DDMatchPostalAddress ()
@property (nonatomic, copy, nullable) NSString *street, *city, *state, *postalCode, *country;
@property (nonatomic, copy, nullable) NSString *regionCode;
@end
@implementation DDMatchPostalAddress
@synthesize street = _street, city = _city, state = _state, postalCode = _postalCode, country = _country,
            regionCode = _regionCode;
- (void)dealloc
{
    [_street release];
    [_city release];
    [_state release];
    [_postalCode release];
    [_country release];
    [_regionCode release];
    [super dealloc];
}
@end

@interface DDMatchCalendarEvent ()
@property (nonatomic, getter=isAllDay) BOOL allDay;
@property (nonatomic, retain, nullable) NSDate *startDate, *endDate;
@property (nonatomic, retain, nullable) NSTimeZone *startTimeZone, *endTimeZone;
@property (nonatomic, getter=isPassing) BOOL passing; /* not worth a highlight: past, or a word such as "today" */
@end
@implementation DDMatchCalendarEvent
@synthesize allDay = _allDay, startDate = _startDate, startTimeZone = _startTimeZone, endDate = _endDate,
            endTimeZone = _endTimeZone, passing = _passing;
- (void)dealloc
{
    [_startDate release];
    [_startTimeZone release];
    [_endDate release];
    [_endTimeZone release];
    [super dealloc];
}
@end

@interface DDMatchShipmentTrackingNumber ()
@property (nonatomic, copy) NSString *carrier, *trackingNumber;
@property (nonatomic, copy, nullable) NSURL *trackingURL;
@end
@implementation DDMatchShipmentTrackingNumber
@synthesize carrier = _carrier, trackingNumber = _trackingNumber, trackingURL = _trackingURL;
- (void)dealloc
{
    [_carrier release];
    [_trackingNumber release];
    [_trackingURL release];
    [super dealloc];
}
@end

@interface DDMatchFlightNumber ()
@property (nonatomic, copy) NSString *airline, *flightNumber;
@end
@implementation DDMatchFlightNumber
@synthesize airline = _airline, flightNumber = _flightNumber;
- (void)dealloc
{
    [_airline release];
    [_flightNumber release];
    [super dealloc];
}
@end

@interface DDMatchMoneyAmount ()
@property (nonatomic, copy) NSString *currency;
@property (nonatomic) double amount;
@end
@implementation DDMatchMoneyAmount
@synthesize currency = _currency, amount = _amount;
- (void)dealloc
{
    [_currency release];
    [super dealloc];
}
@end

@implementation _FinchMatchMeasurement
@synthesize value = _value, unit = _unit;
- (void)dealloc
{
    [_unit release];
    [super dealloc];
}
@end

#pragma mark - Finding them

/* What a word written before a number or an address says it is ("work: ...", "cell ..."),
   as Apple's detector names it. The longest words come first. */
static NSString *
label_before(NSString *string, NSUInteger location, BOOL phone)
{
    static NSRegularExpression *before;
    static NSDictionary *phones, *emails;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        phones = [@{
            @"home" : @"Home", @"h" : @"Home", @"work" : @"Work", @"w" : @"Work", @"office" : @"Work", @"o" : @"Work",
            @"direct" : @"Work", @"mobile" : @"Mobile", @"cell" : @"Mobile", @"cellular" : @"Mobile", @"m" : @"Mobile",
            @"c" : @"Mobile", @"p" : @"Mobile", @"mobile phone" : @"Mobile", @"cell phone" : @"Mobile",
            @"iphone" : @"iPhone", @"pager" : @"Pager", @"fax" : @"WorkFAX", @"f" : @"WorkFAX", @"work fax" : @"WorkFAX",
            @"office fax" : @"WorkFAX", @"home fax" : @"HomeFAX", @"phone" : @"Other", @"tel" : @"Other",
            @"telephone" : @"Other", @"t" : @"Other", @"other" : @"Other", @"toll free" : @"Other",
            @"home phone" : @"Other", @"work phone" : @"Other", @"office phone" : @"Other",
        } retain];
        emails = [@{
            @"home" : @"Home", @"work" : @"Work", @"office" : @"Work", @"other" : @"Other", @"email" : @"Other",
            @"e-mail" : @"Other",
        } retain];
        before = [[NSRegularExpression alloc]
            initWithPattern:@"(?<![\\p{L}\\p{N}-])((?:home|work|office|mobile|cell) (?:phone|fax)|toll free|e-mail|\\p{L}+)(?::[ \\t]*|[ \\t]+)$"
                    options:NSRegularExpressionCaseInsensitive
                      error:NULL];
    });
    NSUInteger start = location > 32 ? location - 32 : 0;
    NSString *text = [string substringWithRange:NSMakeRange(start, location - start)];
    NSTextCheckingResult *r = [before firstMatchInString:text options:0 range:NSMakeRange(0, [text length])];
    if (!r)
        return nil;
    return [(phone ? phones : emails) objectForKey:[[text substringWithRange:[r rangeAtIndex:1]] lowercaseString]];
}

/* NSDataDetector takes a run of digits out of a longer number or code for a phone number;
   this says whether the range stands alone. */
static BOOL
stands_alone(NSString *string, NSRange range)
{
    NSCharacterSet *word = [NSCharacterSet alphanumericCharacterSet];
    NSUInteger end = NSMaxRange(range);
    return !(range.location > 0 && [word characterIsMember:[string characterAtIndex:range.location - 1]]) &&
           !(end < [string length] && [word characterIsMember:[string characterAtIndex:end]]);
}

/* The range with a scheme written right before it ("mailto:", "tel:"), or not found. */
static NSRange
with_scheme(NSString *string, NSRange range, NSString *scheme)
{
    NSUInteger n = [scheme length];
    if (range.location < n ||
        [string compare:scheme options:NSCaseInsensitiveSearch range:NSMakeRange(range.location - n, n)] != NSOrderedSame)
        return NSMakeRange(NSNotFound, 0);
    return NSMakeRange(range.location - n, range.length + n);
}

#pragma mark Numbers

/* Digits in groups of three, or not in groups; then perhaps a point or comma and one or two more. */
#define NUMBER "(?:[0-9]{1,3}(?:(?<group>[ ,.\\x{a0}])[0-9]{3})(?:\\k<group>[0-9]{3})*|[0-9]+)(?:[.,][0-9]{1,2})?(?![0-9]|[.,][0-9])"
#define SPELLED "(?:one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve|thirteen|fourteen|fifteen|sixteen|seventeen|eighteen|nineteen|" \
                "(?:twenty|thirty|forty|fifty|sixty|seventy|eighty|ninety)(?:[- ](?:one|two|three|four|five|six|seven|eight|nine))?)"

static double
number_value(NSString *text)
{
    static NSDictionary *words;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSMutableDictionary *d = [NSMutableDictionary dictionary];
        NSArray *small = [@"one two three four five six seven eight nine ten eleven twelve thirteen fourteen fifteen sixteen seventeen eighteen nineteen"
            componentsSeparatedByString:@" "];
        for (NSUInteger i = 0; i < [small count]; i++)
            d[small[i]] = @(i + 1);
        NSArray *tens = [@"twenty thirty forty fifty sixty seventy eighty ninety" componentsSeparatedByString:@" "];
        for (NSUInteger i = 0; i < [tens count]; i++)
            d[tens[i]] = @(10 * i + 20);
        words = [d copy];
    });
    if ([[NSCharacterSet letterCharacterSet] characterIsMember:[text characterAtIndex:0]]) {
        double v = 0;
        for (NSString *w in [[text lowercaseString] componentsSeparatedByCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"- "]]) {
            if ([w isEqualToString:@"hundred"])
                v *= 100;
            else
                v += [words[w] doubleValue];
        }
        return v;
    }
    NSMutableString *plain = [NSMutableString string];
    NSUInteger n = [text length];
    for (NSUInteger i = 0; i < n; i++) {
        unichar c = [text characterAtIndex:i];
        if (c >= '0' && c <= '9')
            [plain appendFormat:@"%C", c];
        else if ((c == '.' || c == ',') && n - i <= 3)
            [plain appendString:@"."];
    }
    return [plain doubleValue];
}

static NSString *
group(NSString *string, NSTextCheckingResult *r, NSString *name)
{
    NSRange g = [r rangeWithName:name];
    return g.location == NSNotFound || !g.length ? nil : [string substringWithRange:g];
}

static NSRegularExpression *
pattern(NSString *text)
{
    NSError *error = nil;
    NSRegularExpression *r = [[NSRegularExpression alloc] initWithPattern:text options:NSRegularExpressionCaseInsensitive error:&error];
    if (!r)
        [NSException raise:NSInternalInconsistencyException format:@"%@", error];
    return r;
}

#pragma mark Money

/* The currency a sign, a code or a word is for: "$" and "dollars" are the user's own dollars, if theirs are dollars. */
static NSString *
currency_for(NSString *sign)
{
    static NSDictionary *signs;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        signs = [@{
            @"$" : @"", @"dollar" : @"", @"dollars" : @"", @"buck" : @"", @"bucks" : @"",
            @"us$" : @"USD", @"usd$" : @"USD", @"us dollar" : @"USD", @"us dollars" : @"USD",
            @"ca$" : @"CAD", @"cad$" : @"CAD", @"canadian dollar" : @"CAD", @"canadian dollars" : @"CAD",
            @"au$" : @"AUD", @"australian dollar" : @"AUD", @"australian dollars" : @"AUD", @"nz$" : @"NZD", @"hk$" : @"HKD", @"sg$" : @"SGD",
            @"r$" : @"BRL", @"€" : @"EUR", @"euro" : @"EUR", @"euros" : @"EUR",
            @"£" : @"GBP", @"pound" : @"GBP", @"pounds" : @"GBP", @"quid" : @"GBP", @"british pound" : @"GBP", @"british pounds" : @"GBP",
            @"¥" : @"JPY", @"yen" : @"JPY", @"円" : @"JPY", @"￥" : @"CNY", @"元" : @"CNY", @"yuan" : @"CNY", @"rmb" : @"CNY",
            @"₩" : @"KRW", @"₽" : @"RUB", @"ruble" : @"RUB", @"rubles" : @"RUB", @"₹" : @"INR", @"rs" : @"INR", @"rs." : @"INR", @"rupee" : @"INR",
            @"rupees" : @"INR", @"₫" : @"VND", @"dong" : @"VND", @"₱" : @"PHP", @"₴" : @"UAH", @"lei" : @"RON", @"zł" : @"PLN", @"zloty" : @"PLN",
            @"kr" : @"NOK", @"krone" : @"NOK", @"kroner" : @"NOK", @"krona" : @"SEK", @"kronor" : @"SEK", @"peso" : @"MXN", @"pesos" : @"MXN",
            @"forint" : @"HUF", @"koruna" : @"CZK", @"dinars" : @"IQD", @"riyals" : @"SAR", @"ntd" : @"TWD",
        } retain];
    });
    NSString *found = signs[[sign lowercaseString]];
    if (!found)
        return [sign uppercaseString];
    if ([found length])
        return found;
    NSString *own = [[NSLocale currentLocale] objectForKey:NSLocaleCurrencyCode];
    static NSString *const dollars = @"USD CAD AUD NZD HKD SGD TWD BZD BBD BMD BND BSD FJD GYD JMD KYD LRD NAD SBD SRD TTD XCD";
    return [own length] == 3 && [dollars rangeOfString:own].location != NSNotFound ? own : @"USD";
}

#define CODES "AED|AUD|BGN|BRL|BYN|CAD|CHF|CNY|CZK|DKK|EGP|EUR|GBP|HKD|HRK|HUF|INR|ISK|JPY|KRW|LBP|MDL|MXN|NOK|NZD|PLN|QAR|RON|RUB|SAR|SEK|SGD|SYP|TWD|UAH|USD|VND|RMB|NTD"
#define DOLLARS "(?:usd?|cad?|au|nz|hk|sg)\\$|\\$"
#define SIGNS DOLLARS "|[€£¥￥₩₽₹₫₱₴元円]|zł"
#define WORDS "(?:(?:us|canadian|australian) )?dollars?|bucks?|euros?|(?:british )?pounds?|quid|yen|yuan|rubles?|rupees?|dong|zloty|kron(?:er?|a|or)|pesos?|" \
              "forint|koruna|dinars|riyals|lei"
#define TIMES "(?: ?(?<times>(?-i:[kKMB])|(?<= )(?:thousand|million|billion|mil))(?![\\p{L}\\p{N}]))?"

static void
find_money(NSString *string, void (^found)(NSRange, NSString *, double))
{
    static NSRegularExpression *before, *after;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        before = pattern(@"(?<![\\p{L}\\p{N}$]|[0-9]-)(?<sign>" SIGNS "|r\\$|rs\\.?|kr|lei|" WORDS "|" CODES ") ?(?<minus>-?)(?<number>" NUMBER ")" TIMES
                          "(?![\\p{L}])(?<own>(?<=[$0-9kKMBn]) (?:" CODES ")(?![\\p{L}\\p{N}]))?");
        after = pattern(@"(?<![\\p{L}\\p{N}$]|[0-9][.,/:-])(?<minus>-?)(?<number>" NUMBER "|" SPELLED "(?: hundred(?: " SPELLED ")?)?)" TIMES
                         "(?:(?: ?(?<sign>" SIGNS "|rs\\.?|lei)|(?: (?<word>" WORDS "|kr|" CODES ")))(?![\\p{L}\\p{N}]))"
                         "(?: and (?<cents>[0-9]{1,2}) cents)?");
    });
    NSRange all = NSMakeRange(0, [string length]);
    NSMutableIndexSet *taken = [NSMutableIndexSet indexSet];
    for (NSRegularExpression *way in @[ before, after ]) {
        for (NSTextCheckingResult *r in [way matchesInString:string options:0 range:all]) {
            NSRange range = r.range;
            NSString *sign = group(string, r, @"sign") ?: group(string, r, @"word"), *digits = group(string, r, @"number");
            if ([taken intersectsIndexesInRange:range] || [digits hasPrefix:@"0"] || [digits length] > 13)
                continue;
            double v = number_value(digits);
            NSString *times = [group(string, r, @"times") lowercaseString];
            if ([times isEqualToString:@"k"] || [times isEqualToString:@"thousand"]) v *= 1e3;
            else if ([times hasPrefix:@"m"]) v *= 1e6;
            else if ([times hasPrefix:@"b"]) v *= 1e9;
            if (way == after && group(string, r, @"cents"))
                v += [group(string, r, @"cents") doubleValue] / 100;
            if ([group(string, r, @"minus") length])
                v = -v;
            NSString *own = way == before ? [group(string, r, @"own") stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]] : nil;
            if (own && ![sign hasSuffix:@"$"]) { /* (€5 EUR is €5) */
                range.length -= [r rangeWithName:@"own"].length;
                own = nil;
            }
            [taken addIndexesInRange:range];
            found(range, currency_for(own ?: sign), v);
        }
    }
}

#pragma mark Parcels

static NSURL *
tracking_page(NSString *carrier, NSString *number)
{
    /* (the carriers' own pages; Apple's go through a server of Apple's) */
    static NSDictionary *pages;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        pages = [@{
            @"UPS" : @"https://www.ups.com/track?tracknum=", @"USPS" : @"https://tools.usps.com/go/TrackConfirmAction?tLabels=",
            @"FedEx" : @"https://www.fedex.com/fedextrack/?trknbr=", @"DHL" : @"https://www.dhl.com/en/express/tracking.html?AWB=",
            @"TNT" : @"https://www.tnt.com/express/en_us/site/tracking.html?searchType=con&cons=",
            @"Ontrac" : @"https://www.ontrac.com/tracking/?number=", @"CanadaPost" : @"https://www.canadapost-postescanada.ca/track-reperage/en#/search?searchFor=",
        } retain];
    });
    return [NSURL URLWithString:[pages[carrier] stringByAppendingString:number]];
}

static void
find_parcels(NSString *string, void (^found)(NSRange, NSString *, NSString *))
{
    static NSArray *ways; /* a pattern, the carrier, and what the text must say before it or right after it */
    static dispatch_once_t once;
    dispatch_once(&once, ^{
#define ALONE(p) pattern(@"(?<![\\p{L}\\p{N}]|[0-9]-)" p "(?![\\p{L}\\p{N}]|-[0-9])")
        ways = [@[
            @[ ALONE("1Z(?: ?[0-9A-Z]){16}"), @"UPS", @"" ],
            @[ ALONE("T[0-9]{10}"), @"UPS", @"\\bups\\b" ],
            @[ ALONE("(?:420[0-9]{5}(?:[0-9]{4})?)?9[1-5](?: ?[0-9]){20}(?:[0-9]{4})?"), @"USPS", @"" ],
            @[ ALONE("(?-i:[A-Z]{2}[0-9]{9}US)"), @"USPS", @"" ],
            @[ ALONE("[0-9]{4} ?[0-9]{4} ?[0-9]{4}"), @"USPS", @"\\busps\\b" ],
            @[ ALONE("[0-9]{4} ?[0-9]{4} ?[0-9]{4}(?:[0-9]{3}|[0-9]{8})?"), @"FedEx", @"\\bfedex\\b|\\btracking (?:number|#)" ],
            @[ ALONE("[0-9]{10,11}"), @"DHL", @"\\bdhl\\b" ],
            @[ ALONE("[0-9]{9}"), @"TNT", @"\\btnt\\b" ],
            @[ ALONE("C[0-9]{14}"), @"Ontrac", @"\\bontrac\\b" ],
            @[ ALONE("[0-9]{16}"), @"CanadaPost", @"\\bcanada post\\b" ],
        ] retain];
#undef ALONE
    });
    NSMutableIndexSet *taken = [NSMutableIndexSet indexSet];
    for (NSArray *way in ways) {
        for (NSTextCheckingResult *r in [way[0] matchesInString:string options:0 range:NSMakeRange(0, [string length])]) {
            NSRange range = r.range;
            if ([taken intersectsIndexesInRange:range])
                continue;
            if ([way[2] length]) {
                NSUInteger from = range.location > 100 ? range.location - 100 : 0, end = NSMaxRange(range), past = MIN([string length], end + 12);
                NSStringCompareOptions how = NSRegularExpressionSearch | NSCaseInsensitiveSearch;
                if ([string rangeOfString:way[2] options:how range:NSMakeRange(from, range.location - from)].location == NSNotFound &&
                    [string rangeOfString:[NSString stringWithFormat:@"^ (?:%@)", way[2]] options:how range:NSMakeRange(end, past - end)].location == NSNotFound)
                    continue;
            }
            [taken addIndexesInRange:range];
            found(range, way[1], [string substringWithRange:range]);
        }
    }
}

#pragma mark Measurements

static void
find_measurements(NSString *string, void (^found)(NSRange, NSString *, double))
{
    static NSRegularExpression *way;
    static NSDictionary *units;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        /* the unit's symbol (or symbols, when it may be either), and how it's written */
        static const char *const list[][2] = {
            { "km/h", "km/h|kph|kilomet(?:er|re)s? per hour" }, { "mph", "mph|miles? per hour" }, { "m/s", "m/s" }, { "mpg", "mpg" }, { "L/100km", "l/100km" },
            { "m²", "m²|m2|square met(?:er|re)s?" }, { "km²", "km²|km2|square kilomet(?:er|re)s?" }, { "ft²", "sq ft|square f(?:ee|oo)t" }, { "ac", "acres?" },
            { "ha", "hectares?" }, { "m³", "m³|m3|cubic met(?:er|re)s?" }, { "ft³", "cubic f(?:ee|oo)t" },
            { "kWh", "kwh" }, { "kW", "kw" }, { "W", "w|watts?" }, { "kJ", "kj" }, { "J", "j|joules?" }, { "kCal", "kcal" }, { "cal", "cal|calories" },
            { "kPa", "kpa" }, { "psi", "psi" }, { "bar", "bar" },
            { "mm", "mm|millimet(?:er|re)s?" }, { "cm", "cm|centimet(?:er|re)s?" }, { "km", "km|kilomet(?:er|re)s?" }, { "m min", "m" }, { "m", "met(?:er|re)s?" },
            { "in", "inch(?:es)?|(?<! )in" }, { "ft", "ft|foot|feet" }, { "yd", "yd|yards?" }, { "mi", "mi|miles?" },
            { "kg", "kg|kilograms?" }, { "g", "g|grams?" }, { "lb", "lbs?" }, { "t", "tons?|tonnes?|metric tons?" },
            { "mL", "ml|millilit(?:er|re)s?" }, { "cL", "cl" }, { "L", "l|lit(?:er|re)s?" }, { "gal", "gal|gallons?" }, { "qt", "qt|quarts?" }, { "pt", "pints?" },
            { "cup", "cups?" }, { "tbsp", "tbsp|tablespoons?" }, { "tsp", "tsp|teaspoons?" }, { "fl oz", "fl oz|fluid ounces?" }, { "oz fl oz", "oz|ounces?" },
            { "°C", "° ?c|c|degrees (?:c|celsius)" }, { "°F", "° ?f|f|degrees (?:f|fahrenheit)" }, { "°C °F °", "°|degrees" }, { "K", "k|kelvin" },
        };
        NSMutableString *p = [NSMutableString stringWithString:@"(?<![\\p{L}\\p{N}$]|[0-9][.,/:-]|[$€£¥])(?<number>-?" NUMBER "|[0-9]+/[0-9]+|[½¼¾⅓⅔]|" SPELLED ") ?(?:"];
        NSMutableDictionary *names = [NSMutableDictionary dictionary];
        for (size_t i = 0; i < sizeof list / sizeof *list; i++) {
            NSString *name = [NSString stringWithFormat:@"u%zu", i];
            [p appendFormat:@"%s(?<%@>%s)", i ? "|" : "", name, list[i][1]];
            names[name] = @(list[i][0]);
        }
        /* (the whole of the longest one: no letter, figure or power after it) */
        [p appendString:@")(?![\\p{L}\\p{N}²³/]*[\\p{L}\\p{N}²³])"];
        way = pattern(p);
        units = [names copy];
    });
    for (NSTextCheckingResult *r in [way matchesInString:string options:0 range:NSMakeRange(0, [string length])]) {
        NSString *digits = group(string, r, @"number"), *unit = nil;
        for (NSString *name in units)
            if ([r rangeWithName:name].location != NSNotFound)
                unit = units[name];
        /* a number in words is counted with, not measured with, before these: "two cups", "a ton" */
        if ([[NSCharacterSet letterCharacterSet] characterIsMember:[digits characterAtIndex:0]] &&
            ([@[ @"cup", @"qt", @"pt", @"t", @"°C °F °", @"K", @"m min" ] containsObject:unit] || [string characterAtIndex:NSMaxRange(r.range) - 2] == ' '))
            continue;
        BOOL minus = [digits hasPrefix:@"-"];
        if (minus)
            digits = [digits substringFromIndex:1];
        NSUInteger slash = [digits rangeOfString:@"/"].location, part = [@"½¼¾⅓⅔" rangeOfString:digits].location;
        static const double parts[] = { 1 / 2., 1 / 4., 3 / 4., 1 / 3., 2 / 3. };
        double v = part != NSNotFound ? parts[part]
                 : slash != NSNotFound ? [[digits substringToIndex:slash] doubleValue] / [[digits substringFromIndex:slash + 1] doubleValue]
                 : number_value(digits);
        if (v > 0 && isfinite(v) && unit)
            found(r.range, unit, minus ? -v : v);
    }
}

@implementation DDMatch (FinchDetection)

+ (NSArray<DDMatch *> *)_finchMatchesInString:(NSString *)string
{
    return [self _finchMatchesInString:string date:nil timeZone:nil];
}

/* Every match, in order: where two would share text, a link comes before a parcel, that before
   an address, a flight and a date, and the phone numbers last. */
+ (NSArray<DDMatch *> *)_finchMatchesInString:(NSString *)string date:(NSDate *)date timeZone:(NSTimeZone *)zone
{
    NSMutableArray *matches = [NSMutableArray array];
    if (![string length])
        return matches;
    NSDataDetector *detector =
        [NSDataDetector dataDetectorWithTypes:NSTextCheckingTypeLink | NSTextCheckingTypePhoneNumber error:NULL];
    NSRange all = NSMakeRange(0, [string length]);
    NSArray<NSTextCheckingResult *> *plain = [detector matchesInString:string options:0 range:all];
    NSMutableIndexSet *taken = [NSMutableIndexSet indexSet];
    for (NSTextCheckingResult *r in plain)
        if (r.resultType == NSTextCheckingTypeLink)
            [taken addIndexesInRange:r.range];
    find_parcels(string, ^(NSRange range, NSString *carrier, NSString *number) {
        if ([taken intersectsIndexesInRange:range])
            return;
        DDMatchShipmentTrackingNumber *m = [[DDMatchShipmentTrackingNumber alloc] initWithString:string range:range];
        m.carrier = carrier;
        /* (escaped, as Apple's gives it) */
        m.trackingNumber = [number stringByAddingPercentEncodingWithAllowedCharacters:[NSCharacterSet alphanumericCharacterSet]];
        m.trackingURL = tracking_page(carrier, [number stringByReplacingOccurrencesOfString:@" " withString:@""]);
        [matches addObject:m];
        [m release];
        [taken addIndexesInRange:range];
    });
    NSTextCheckingTypes types = NSTextCheckingTypeDate | NSTextCheckingTypeAddress | NSTextCheckingTypeTransitInformation;
    for (NSDictionary *f in [NSDataDetector _finchFind:string range:all types:types taken:taken now:date timeZone:zone]) {
        NSRange range = [f[@"range"] rangeValue];
        NSTextCheckingType type = [f[@"type"] unsignedLongLongValue];
        if (type == NSTextCheckingTypeAddress) {
            DDMatchPostalAddress *m = [[DDMatchPostalAddress alloc] initWithString:string range:range];
            NSDictionary *c = f[@"components"];
            m.street = c[NSTextCheckingStreetKey];
            m.city = c[NSTextCheckingCityKey];
            m.state = c[NSTextCheckingStateKey];
            m.postalCode = c[NSTextCheckingZIPKey];
            m.country = c[NSTextCheckingCountryKey];
            m.regionCode = f[@"regionCode"];
            [matches addObject:m];
            [m release];
        } else if (type == NSTextCheckingTypeTransitInformation) {
            DDMatchFlightNumber *m = [[DDMatchFlightNumber alloc] initWithString:string range:range];
            m.airline = f[@"airline"];
            m.flightNumber = [string substringWithRange:[f[@"flight"] rangeValue]];
            [matches addObject:m];
            [m release];
        } else {
            DDMatchCalendarEvent *m = [[DDMatchCalendarEvent alloc] initWithString:string range:range];
            m.allDay = [f[@"allDay"] boolValue];
            m.startDate = f[@"start"];
            m.endDate = f[@"end"];
            m.startTimeZone = f[@"startZone"];
            m.endTimeZone = f[@"endZone"];
            m.passing = [f[@"seconds"] boolValue] || [f[@"single"] boolValue] ||
                        ([f[@"day"] boolValue] && [(m.endDate ?: m.startDate) timeIntervalSinceNow] < 0);
            [matches addObject:m];
            [m release];
        }
        [taken addIndexesInRange:range];
    }
    find_money(string, ^(NSRange range, NSString *currency, double amount) {
        if ([taken intersectsIndexesInRange:range])
            return;
        DDMatchMoneyAmount *m = [[DDMatchMoneyAmount alloc] initWithString:string range:range];
        m.currency = currency;
        m.amount = amount;
        [matches addObject:m];
        [m release];
        [taken addIndexesInRange:range];
    });
    find_measurements(string, ^(NSRange range, NSString *unit, double value) {
        if ([taken intersectsIndexesInRange:range])
            return;
        _FinchMatchMeasurement *m = [[_FinchMatchMeasurement alloc] initWithString:string range:range];
        m.value = value;
        m.unit = unit;
        [matches addObject:m];
        [m release];
        [taken addIndexesInRange:range];
    });
    for (NSTextCheckingResult *r in plain) {
        NSRange range = r.range;
        if (r.resultType != NSTextCheckingTypeLink && [taken intersectsIndexesInRange:range])
            continue;
        BOOL phone = r.resultType == NSTextCheckingTypePhoneNumber;
        BOOL email = !phone && [[[r.URL scheme] lowercaseString] isEqualToString:@"mailto"] &&
                     ![[[string substringWithRange:range] lowercaseString] hasPrefix:@"mailto:"];
        id match = nil;
        if (phone && !stands_alone(string, range))
            continue;
        if (phone || email) {
            /* An address written with its scheme is a link. */
            NSRange link = with_scheme(string, range, phone ? @"tel:" : @"mailto:");
            if (phone && link.location == NSNotFound)
                link = with_scheme(string, range, @"sms:");
            NSURL *url = link.location == NSNotFound ? nil : [NSURL URLWithString:[string substringWithRange:link]];
            if (url)
                match = [[DDMatchLink alloc] initWithString:string range:link URL:url];
            else
                match = [[(phone ? [DDMatchPhoneNumber class] : [DDMatchEmailAddress class]) alloc]
                    initWithString:string
                             range:range
                             label:label_before(string, range.location, phone)];
        } else if (r.URL) {
            match = [[DDMatchLink alloc] initWithString:string range:range URL:r.URL];
        }
        if (match)
            [matches addObject:match];
        [match release];
    }
    [matches sortUsingComparator:^NSComparisonResult(DDMatch *a, DDMatch *b) {
        NSUInteger x = a.matchedRange.location, y = b.matchedRange.location;
        return x < y ? NSOrderedAscending : x > y ? NSOrderedDescending : NSOrderedSame;
    }];
    return matches;
}

@end

/* For DataDetection.swift, which takes the array over. */
__attribute__((visibility("hidden"))) NSArray *FinchDataDetectionMatches(NSString *string, NSDate *date, NSTimeZone *zone);
NSArray *
FinchDataDetectionMatches(NSString *string, NSDate *date, NSTimeZone *zone)
{
    return [[DDMatch _finchMatchesInString:string date:date timeZone:zone] retain];
}
