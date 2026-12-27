/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * DataDetection's Objective-C classes: one kind of match each, and Finch's way of making
 * them. NSDataDetector finds links, email addresses and phone numbers, so those are the
 * matches there are; postal addresses, dates, amounts of money, flights and parcels have
 * their classes but are never made. NSPasteboard's detection and the Swift API
 * (DataDetection.swift) both go through +_finchMatchesInString:.
 */
#import <DataDetection/DataDetection.h>

@interface DDMatch ()
@property (nonatomic, readonly) NSRange matchedRange;
- (instancetype)initWithString:(NSString *)string range:(NSRange)range;
@end

@interface DDMatch (FinchDetection)
+ (NSArray<DDMatch *> *)_finchMatchesInString:(NSString *)string;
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

@implementation DDMatchPostalAddress
@synthesize street = _street, city = _city, state = _state, postalCode = _postalCode, country = _country;
- (void)dealloc
{
    [_street release];
    [_city release];
    [_state release];
    [_postalCode release];
    [_country release];
    [super dealloc];
}
@end

@implementation DDMatchCalendarEvent
@synthesize allDay = _allDay, startDate = _startDate, startTimeZone = _startTimeZone, endDate = _endDate,
            endTimeZone = _endTimeZone;
- (void)dealloc
{
    [_startDate release];
    [_startTimeZone release];
    [_endDate release];
    [_endTimeZone release];
    [super dealloc];
}
@end

@implementation DDMatchShipmentTrackingNumber
@synthesize carrier = _carrier, trackingNumber = _trackingNumber;
- (void)dealloc
{
    [_carrier release];
    [_trackingNumber release];
    [super dealloc];
}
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

@implementation DDMatchMoneyAmount
@synthesize currency = _currency, amount = _amount;
- (void)dealloc
{
    [_currency release];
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

@implementation DDMatch (FinchDetection)

/* Every link, email address and phone number, in order. */
+ (NSArray<DDMatch *> *)_finchMatchesInString:(NSString *)string
{
    NSMutableArray *matches = [NSMutableArray array];
    if (![string length])
        return matches;
    NSDataDetector *detector =
        [NSDataDetector dataDetectorWithTypes:NSTextCheckingTypeLink | NSTextCheckingTypePhoneNumber error:NULL];
    for (NSTextCheckingResult *r in [detector matchesInString:string options:0 range:NSMakeRange(0, [string length])]) {
        NSRange range = r.range;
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
    return matches;
}

@end
