/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* What the controller tests share: printing index paths, trees and KVO posts. */
#import <AppKit/AppKit.h>
#include <dlfcn.h>

#define out(...) printf("%s\n", [NSString stringWithFormat:__VA_ARGS__].UTF8String)
#define attempt(label, ...)                                                       \
    do {                                                                          \
        @try {                                                                    \
            __VA_ARGS__;                                                          \
        } @catch (NSException * e) {                                              \
            out(@"  %@ raised %@: %@", label, e.name, scrubbed(e.reason));        \
        }                                                                         \
    } while (0)

/* Addresses, and the private name of mutable arrays, masked. */
__attribute__((unused)) static NSString *
scrubbed(NSString *s)
{
    if (!s)
        return @"nil";
    NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:@"0x[0-9a-f]+" options:0 error:NULL];
    s = [re stringByReplacingMatchesInString:s options:0 range:NSMakeRange(0, s.length) withTemplate:@"PTR"];
    s = [s stringByReplacingOccurrencesOfString:@"__NSCFArray" withString:@"__NSArrayM"];
    return [s stringByReplacingOccurrencesOfString:@"\r" withString:@"/"];
}

__attribute__((unused)) static NSString *
path_string(NSIndexPath *p)
{
    if (!p)
        return @"nil";
    NSMutableArray *parts = [NSMutableArray array];
    for (NSUInteger i = 0; i < p.length; i++)
        [parts addObject:@([p indexAtPosition:i]).stringValue];
    return [parts componentsJoinedByString:@"."];
}

__attribute__((unused)) static NSString *
paths_string(NSArray *paths)
{
    NSMutableArray *a = [NSMutableArray array];
    for (NSIndexPath *p in paths)
        [a addObject:path_string(p)];
    return [NSString stringWithFormat:@"[%@]", [a componentsJoinedByString:@" "]];
}

__attribute__((unused)) static NSIndexPath *
path(NSString *s)
{
    NSIndexPath *p = nil;
    for (NSString *c in [s componentsSeparatedByString:@"."])
        p = p ? [p indexPathByAddingIndex:c.integerValue] : [NSIndexPath indexPathWithIndex:c.integerValue];
    return p;
}

__attribute__((unused)) static NSArray *
paths(NSString *s)
{
    NSMutableArray *a = [NSMutableArray array];
    for (NSString *c in [s componentsSeparatedByString:@" "])
        if (c.length)
            [a addObject:path(c)];
    return a;
}

__attribute__((unused)) static NSString *
name_of(id object)
{
    return object ? ([object valueForKey:@"name"] ?: @"?") : @"nil";
}

__attribute__((unused)) static NSString *
names(NSArray *objects)
{
    NSMutableArray *a = [NSMutableArray array];
    for (id o in objects)
        [a addObject:name_of(o)];
    return [NSString stringWithFormat:@"[%@]", [a componentsJoinedByString:@" "]];
}

/* A node's subtree, as name(children...); "*" for the root. */
__attribute__((unused)) static NSString *
tree_string(NSTreeNode *node)
{
    NSMutableString *s = [NSMutableString stringWithString:node.indexPath.length ? name_of(node.representedObject) : @"*"];
    if (node.childNodes.count) {
        NSMutableArray *a = [NSMutableArray array];
        for (NSTreeNode *c in node.childNodes)
            [a addObject:tree_string(c)];
        [s appendFormat:@"(%@)", [a componentsJoinedByString:@" "]];
    }
    return s;
}

__attribute__((unused)) static void
turn_run_loop(void)
{
    [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
}

/* The keys posted since last asked, in order. */
@interface KeyLog : NSObject
@property (strong) NSMutableArray *posted;
- (void)watch:(id)object keys:(NSArray *)keys;
- (void)ignore:(NSString *)key;
- (NSString *)take;
@end

@implementation KeyLog {
    NSString *_ignored;
}
- (instancetype)init
{
    if ((self = [super init]))
        _posted = [NSMutableArray array];
    return self;
}
- (void)watch:(id)object keys:(NSArray *)keys
{
    for (NSString *k in keys)
        [object addObserver:self forKeyPath:k options:0 context:NULL];
}
- (void)observeValueForKeyPath:(NSString *)keyPath ofObject:(id)object change:(NSDictionary *)change context:(void *)context
{
    NSInteger kind = [change[NSKeyValueChangeKindKey] integerValue];
    [_posted addObject:kind == NSKeyValueChangeSetting ? keyPath : [NSString stringWithFormat:@"%@/%ld", keyPath, (long)kind]];
}
- (void)ignore:(NSString *)key { _ignored = key; }
- (NSString *)take
{
    if (_ignored)
        [_posted removeObject:_ignored];
    NSString *s = [_posted componentsJoinedByString:@","];
    [_posted removeAllObjects];
    return s;
}
@end

static void
print_image(void)
{
    Dl_info info;
    dladdr((__bridge void *)[NSView class], &info);
    printf("AppKit: %s\n", info.dli_fname);
    setvbuf(stdout, NULL, _IOLBF, 0);
}
