/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * The software Metal device's dynamic libraries: what functions of other libraries call by name. There's no
 * machine code to keep, so one is the AIR it was made from, and a file of it is a .metallib as Metal's
 * compiler writes them. What a pipeline's function calls is put into its program when that's made.
 */
#import "MTLSoft.h"
#include <mach-o/dyld.h>

#define FAIL(code, ...)                                                                                              \
    do {                                                                                                             \
        if (error)                                                                                                   \
            *error = FinchMTLError(MTLDynamicLibraryDomain, (NSInteger)(code), [NSString stringWithFormat:__VA_ARGS__]); \
        return nil;                                                                                                  \
    } while (0)

@implementation FinchMTLDynamicLibrary
@synthesize label = _label, library = _library;

- (instancetype)initWithLibrary:(FinchMTLLibrary *)library error:(NSError **)error
{
    if (library.type != MTLLibraryTypeDynamic) {
        /* (the archives' domain is what Metal says here) */
        if (error)
            *error = FinchMTLError(MTLBinaryArchiveDomain, (NSInteger)MTLDynamicLibraryErrorUnsupported, @"Expected a library with type MTLLibraryTypeDynamic, found invalid type: null");
        return nil;
    }
    if ((self = [super init]))
        _library = library;
    return self;
}
- (id<MTLDevice>)device { return FinchMTLDevice.shared; }
- (NSString *)installName { return _library.installName ?: @""; }
- (NSString *)description
{
    return [NSString stringWithFormat:@"<%@: %p>\n    label = %@ \n    installName = %@ \n    loadPath = %@", self.class, self, self.label ?: @"<none>", self.installName,
                                      _library.url.path ?: @"<none>"];
}
- (BOOL)serializeToURL:(NSURL *)url error:(NSError **)error
{
    if (url && [_library.data writeToURL:url options:NSDataWritingAtomic error:NULL])
        return YES;
    if (error)
        *error = FinchMTLError(MTLDynamicLibraryDomain, (NSInteger)MTLDynamicLibraryErrorInvalidFile, @"Invalid URL");
    return NO;
}
@end

@implementation FinchMTLDevice (DynamicLibraries)
- (id<MTLDynamicLibrary>)newDynamicLibrary:(id<MTLLibrary>)library error:(NSError **)error
{
    return [[FinchMTLDynamicLibrary alloc] initWithLibrary:(FinchMTLLibrary *)library error:error];
}
- (id<MTLDynamicLibrary>)newDynamicLibraryWithURL:(NSURL *)url error:(NSError **)error
{
    NSData *data = [NSData dataWithContentsOfURL:url options:0 error:error];
    if (!data)
        return nil;
    FinchMTLLibrary *library = [[FinchMTLLibrary alloc] initWithData:data url:url error:NULL];
    if (library.type != MTLLibraryTypeDynamic)
        FAIL(MTLDynamicLibraryErrorInvalidFile, @"MTLDynamicLibrary could not be loaded as its AIR slice is missing");
    return [[FinchMTLDynamicLibrary alloc] initWithLibrary:library error:error];
}
@end

/* The library an install name in another one is for. */
static FinchMTLLibrary *
find(NSString *name, NSURL *from, NSError **error)
{
    static NSString *const kExecutable = @"@executable_path/", *const kLoader = @"@loader_path/";
    NSString *path = name;
    if ([name hasPrefix:kLoader]) {
        if (!from)
            FAIL(MTLDynamicLibraryErrorUnresolvedInstallName,
                 @"Unable to resolve install name ”%@” (embedded in ”<no URL>”, loading from executable directory ”<no URL>”): @loader_path cannot be used in a library that has not been loaded from file URL",
                 name);
        path = [from.path.stringByDeletingLastPathComponent stringByAppendingPathComponent:[name substringFromIndex:kLoader.length]];
    } else if ([name hasPrefix:kExecutable]) {
        path = [NSBundle.mainBundle.executablePath.stringByDeletingLastPathComponent stringByAppendingPathComponent:[name substringFromIndex:kExecutable.length]];
    }
    NSError *why = nil;
    NSURL *url = [NSURL fileURLWithPath:path];
    FinchMTLDynamicLibrary *l = (FinchMTLDynamicLibrary *)[FinchMTLDevice.shared newDynamicLibraryWithURL:url error:&why];
    if (!l)
        FAIL(MTLDynamicLibraryErrorDependencyLoadFailure, @"Unable to load ”%@”, which was resolved from install name ”%@” (embedded in ”%@”, loading from executable directory ”(null)”): %@", path,
             name, from.path, why.localizedDescription);
    return l.library;
}

NSArray<FinchMTLModule *> *
FinchMTLLinkedModules(FinchMTLLibrary *library, NSArray<id<MTLDynamicLibrary>> *preloaded, NSError **error)
{
    NSMutableArray<FinchMTLLibrary *> *all = [NSMutableArray array];
    NSMutableSet<NSString *> *paths = [NSMutableSet set];
    for (FinchMTLDynamicLibrary *l in preloaded)
        [all addObject:l.library];
    NSUInteger next = 0;
    for (FinchMTLLibrary *one = library; one; one = next < all.count ? all[next++] : nil)
        for (NSString *name in one.needed) {
            FinchMTLLibrary *found = find(name, one.url, error);
            if (!found)
                return @[];
            if ([paths containsObject:found.url.path])
                continue;
            [paths addObject:found.url.path];
            [all addObject:found];
        }
    NSMutableArray<FinchMTLModule *> *modules = [NSMutableArray array];
    for (FinchMTLLibrary *one in all)
        [modules addObjectsFromArray:one.modules];
    return modules;
}
