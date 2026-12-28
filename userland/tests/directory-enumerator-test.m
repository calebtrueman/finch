/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* finch-directory-enumerator-test: -enumeratorAtURL: with each combination of its options. */
#import <Foundation/Foundation.h>
#include <dlfcn.h>
#include <objc/runtime.h>

int main(void)
{
    @autoreleasepool {
        printf("%s\n", class_getImageName([NSFileManager class]));
        NSFileManager *manager = NSFileManager.defaultManager;
        NSString *name = [NSString stringWithFormat:@"finch-enumerator-%d", getpid()], *folder = [NSTemporaryDirectory() stringByAppendingPathComponent:name];
        for (NSString *path in @[@"Thing.app/Contents", @"plain/under", @".hidden/x.bundle/y"])
            [manager createDirectoryAtPath:[folder stringByAppendingPathComponent:path] withIntermediateDirectories:YES attributes:nil error:NULL];
        [manager createFileAtPath:[folder stringByAppendingPathComponent:@"plain/file"] contents:[NSData data] attributes:nil];
        for (NSUInteger options = 0; options < 32; options++) {
            NSMutableArray *found = [NSMutableArray array];
            NSDirectoryEnumerator *each = [manager enumeratorAtURL:[NSURL fileURLWithPath:folder] includingPropertiesForKeys:nil options:options errorHandler:nil];
            for (NSURL *url in each) {
                NSString *path = options & NSDirectoryEnumerationProducesRelativePathURLs ? url.relativePath : [url.path componentsSeparatedByString:name].lastObject;
                [found addObject:[NSString stringWithFormat:@"%@%s@%lu%s", path, url.hasDirectoryPath ? "/" : "", (unsigned long)each.level, each.isEnumeratingDirectoryPostOrder ? " after" : ""]];
            }
            [found sortUsingSelector:@selector(compare:)]; /* (each folder's own order is the file system's) */
            printf("%lu: %s\n", (unsigned long)options, [found componentsJoinedByString:@", "].UTF8String);
        }
        /* passing over a folder's contents still tells when it's done with */
        NSMutableArray *found = [NSMutableArray array];
        NSDirectoryEnumerator *each = [manager enumeratorAtURL:[NSURL fileURLWithPath:folder] includingPropertiesForKeys:nil options:NSDirectoryEnumerationIncludesDirectoriesPostOrder errorHandler:nil];
        for (NSURL *url in each) {
            [found addObject:[url.lastPathComponent stringByAppendingString:each.isEnumeratingDirectoryPostOrder ? @" after" : @""]];
            if (!each.isEnumeratingDirectoryPostOrder)
                [each skipDescendants];
        }
        [found sortUsingSelector:@selector(compare:)];
        printf("passed over: %s\n", [found componentsJoinedByString:@", "].UTF8String);
        [manager removeItemAtPath:folder error:NULL];
    }
    return 0;
}
