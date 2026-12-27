/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* Whether a host is a name people register domains under (com, co.uk), by the public suffix list
   (publicsuffix.sh makes its table). As Apple's, a name the list doesn't have isn't one. */
#import <Foundation/Foundation.h>
#include "public-suffixes.inc"

/* The kinds of rule for a name ("=", "*", "!", or several), or NULL. */
static const char *
rules_for(const char *name)
{
    size_t low = 0, high = sizeof suffix_offsets / sizeof *suffix_offsets;
    while (low < high) {
        size_t mid = (low + high) / 2;
        const char *entry = suffix_text + suffix_offsets[mid];
        int order = strcmp(name, strchr(entry, ' ') + 1);
        if (!order)
            return entry;
        if (order < 0)
            high = mid;
        else
            low = mid + 1;
    }
    return NULL;
}

static bool
has(const char *rules, char kind)
{
    for (; rules && *rules != ' '; rules++)
        if (*rules == kind)
            return true;
    return false;
}

__attribute__((visibility("default"))) BOOL
_FinchHostIsPublicSuffix(NSString *host)
{
    if ([host hasPrefix:@"."])
        host = [host substringFromIndex:1];
    if ([host hasSuffix:@"."])
        host = [host substringToIndex:host.length - 1];
    const char *name = host.lowercaseString.UTF8String;
    if (!name || !*name)
        return NO;
    const char *rules = rules_for(name), *dot = strchr(name, '.');
    if (has(rules, '!'))
        return NO;
    return rules != NULL || (dot && has(rules_for(dot + 1), '*'));
}

/* The domain a host's owner registered: its public suffix and one more label (nil when there is none). */
NSString *
_FinchRegistrableDomain(NSString *host)
{
    host = host.lowercaseString;
    if (!host.length || _FinchHostIsPublicSuffix(host))
        return nil;
    for (NSString *rest = host;;) {
        NSRange dot = [rest rangeOfString:@"."];
        if (dot.location == NSNotFound)
            return host;
        NSString *up = [rest substringFromIndex:NSMaxRange(dot)];
        if (_FinchHostIsPublicSuffix(up))
            return rest;
        rest = up;
    }
}
