// SPDX-License-Identifier: MIT OR Apache-2.0
// What NetworkExtension's settings classes have in common. Each names its fields in two tables, in
// the order of Apple's: those it encodes, with their keys and kinds, and those it says of itself.
#import <NetworkExtension/NetworkExtension.h>

#pragma clang diagnostic ignored "-Wobjc-designated-initializers"
#pragma clang diagnostic ignored "-Wbitwise-instead-of-logical"  // (all are checked, whatever the first says)

typedef struct {
    const char *name;  // the property
    const char *key;   // its key in an archive
    const char *kind;  // "b", "i" (32 bits), or the classes it may have, the first its own;
                      // NSNull is nothing: it is encoded as nil, and what an archive has is passed over
} NEFinchCoded;

typedef struct {
    const char *name;
    const char *label;
    const char *const *names;  // a number's names, in order; those without one aren't said
    unsigned count;
    enum { NEFinchSaid, NEFinchInternal, NEFinchPrivate } how;  // for a log: said, left out, its length alone
} NEFinchSaidField;

void NEFinchEncode(id settings, NSCoder *coder, const NEFinchCoded *fields, size_t count);
/* NO if a value has another class than it should, and then the coder has failed. */
BOOL NEFinchDecode(id settings, NSCoder *coder, const NEFinchCoded *fields, size_t count);
void NEFinchCopy(id from, id to, const NEFinchCoded *fields, size_t count);
/* The fields as lines, each after a line's end. */
void NEFinchSay(NSMutableString *to, id settings, const NEFinchSaidField *fields, size_t count, int indent, BOOL forLog);

/* What each of the settings classes has beside its public API. */
@protocol NEFinchSettings
- (void)finchSayTo:(NSMutableString *)to indent:(int)indent forLog:(BOOL)forLog;
- (BOOL)checkValidityAndCollectErrors:(NSMutableArray<NSString *> *)errors;
@end

BOOL NEFinchAllStrings(NSArray *values, NSString *otherwise, NSMutableArray *errors);
BOOL NEFinchValid(id settings, NSMutableArray *errors);  // (what isn't set is not wrong)

#define COUNT(table) (sizeof(table) / sizeof(table)[0])

/* The methods that follow from a class's tables; _SUB's superclass has them too. */
#define CODING_ROOT(coded)                                                                     \
    +(BOOL)supportsSecureCoding { return YES; }                                                \
    -(void)encodeWithCoder : (NSCoder *)coder { NEFinchEncode(self, coder, coded, COUNT(coded)); } \
    -(instancetype)initWithCoder : (NSCoder *)coder                                            \
    {                                                                                          \
        self = [super init];                                                                   \
        return self && NEFinchDecode(self, coder, coded, COUNT(coded)) ? self : nil;           \
    }                                                                                          \
    -(id)copyWithZone : (NSZone *)zone                                                         \
    {                                                                                          \
        id copy = [[[self class] allocWithZone:zone] finchInit];                               \
        NEFinchCopy(self, copy, coded, COUNT(coded));                                          \
        return copy;                                                                           \
    }                                                                                          \
    -(instancetype)finchInit { return [super init]; }

#define CODING_SUB(coded)                                                                      \
    +(BOOL)supportsSecureCoding { return YES; }                                                \
    -(void)encodeWithCoder : (NSCoder *)coder                                                  \
    {                                                                                          \
        [super encodeWithCoder:coder];                                                         \
        NEFinchEncode(self, coder, coded, COUNT(coded));                                       \
    }                                                                                          \
    -(instancetype)initWithCoder : (NSCoder *)coder                                            \
    {                                                                                          \
        self = [super initWithCoder:coder];                                                    \
        return self && NEFinchDecode(self, coder, coded, COUNT(coded)) ? self : nil;           \
    }                                                                                          \
    -(id)copyWithZone : (NSZone *)zone                                                         \
    {                                                                                          \
        id copy = [super copyWithZone:zone];                                                   \
        NEFinchCopy(self, copy, coded, COUNT(coded));                                          \
        return copy;                                                                           \
    }

#define SAYING_ROOT(said)                                                                      \
    -(void)finchSayTo : (NSMutableString *)to indent : (int)indent forLog : (BOOL)forLog       \
    {                                                                                          \
        NEFinchSay(to, self, said, COUNT(said), indent, forLog);                               \
    }

#define SAYING_SUB(said)                                                                       \
    -(void)finchSayTo : (NSMutableString *)to indent : (int)indent forLog : (BOOL)forLog       \
    {                                                                                          \
        [super finchSayTo:to indent:indent forLog:forLog];                                     \
        NEFinchSay(to, self, said, COUNT(said), indent, forLog);                               \
    }

@interface NEVPNProtocol () <NEFinchSettings>
@property long long type;  // 1 IPSec, 4 a provider's, 5 IKEv2
@property (copy) NSString *extensibleSSOProvider;
@property BOOL disconnectOnWake;
- (instancetype)initFinchType:(int)type;
@end
