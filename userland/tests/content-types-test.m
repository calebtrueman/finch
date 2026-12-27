/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* The content type of files: by extension, and without one by what the file is (an executable,
   a device, a pipe, a socket); and which type an extension names when several list it. */
#import <Foundation/Foundation.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <sys/socket.h>
#import <sys/stat.h>
#import <sys/un.h>
#import <unistd.h>

static void
type_of(NSString *path)
{
    UTType *type = nil;
    NSString *identifier = nil, *kind = nil;
    NSNumber *package = nil;
    NSURL *url = [NSURL fileURLWithPath:path];
    [url getResourceValue:&type forKey:NSURLContentTypeKey error:NULL];
    [url getResourceValue:&identifier forKey:NSURLTypeIdentifierKey error:NULL];
    [url getResourceValue:&kind forKey:NSURLLocalizedTypeDescriptionKey error:NULL];
    [url getResourceValue:&package forKey:NSURLIsPackageKey error:NULL];
    printf("%s: %s, %s, %s, package %d\n", path.lastPathComponent.UTF8String, type.identifier.UTF8String,
           [identifier isEqualToString:type.identifier] ? "same" : identifier.UTF8String, kind.UTF8String,
           package.boolValue);
}

int
main(void)
{
    @autoreleasepool {
        printf("content-types-test\n");
        for (NSString *path in @[ @"/", @"/bin/sh", @"/bin/ls", @"/dev/null", @"/usr", @"/etc" ])
            type_of(path);
        NSString *dir = [NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"finch-types-%d", getpid()]];
        NSFileManager *fm = [NSFileManager defaultManager];
        [fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:NULL];
        struct {
            const char *name;
            int mode;
        } files[] = {{"plain", 0644}, {"run", 0755}, {"group", 0610}, {"other", 0601}, {"dot.", 0755}, {".hidden", 0644},
                     {".hidden-run", 0755}, {"a.txt", 0755}, {"a.plist", 0644}, {"a.zzz", 0755}, {"a.zzz", 0644}};
        for (size_t i = 0; i < sizeof files / sizeof *files; i++) {
            NSString *path = [dir stringByAppendingPathComponent:@(files[i].name)];
            [[NSData dataWithBytes:"x" length:1] writeToFile:path atomically:NO];
            chmod(path.fileSystemRepresentation, (mode_t)files[i].mode);
            printf("%o ", files[i].mode);
            type_of(path);
        }
        NSString *fifo = [dir stringByAppendingPathComponent:@"fifo"];
        mkfifo(fifo.fileSystemRepresentation, 0755);
        type_of(fifo);
        /* (a socket's path is short, so by its name in the directory) */
        chdir(dir.fileSystemRepresentation);
        struct sockaddr_un address = {.sun_family = AF_UNIX, .sun_path = "socket"};
        int s = socket(AF_UNIX, SOCK_STREAM, 0);
        printf("bind %d\n", bind(s, (struct sockaddr *)&address, sizeof address));
        type_of([dir stringByAppendingPathComponent:@"socket"]);
        for (NSString *name in @[ @"folder", @"a.framework", @"a.bundle", @"a.app", @"folder.txt" ]) {
            [fm createDirectoryAtPath:[dir stringByAppendingPathComponent:name] withIntermediateDirectories:NO attributes:nil error:NULL];
            type_of([dir stringByAppendingPathComponent:name]);
        }
        [fm removeItemAtPath:dir error:NULL];
        for (NSString *extension in @[ @"plist", @"PLIST", @"xml", @"html", @"txt", @"c", @"h", @"jpeg", @"tiff", @"mp4", @"m4a", @"mov",
                                       @"aiff", @"zip", @"gz", @"tar", @"json", @"strings", @"svg", @"icns", @"heic", @"pdf", @"rtf", @"swift" ]) {
            NSMutableArray *all = [NSMutableArray array];
            for (UTType *t in [UTType typesWithTag:extension tagClass:UTTagClassFilenameExtension conformingToType:nil])
                [all addObject:t.identifier];
            printf("%s: %s, first of all %d\n", extension.UTF8String, [UTType typeWithFilenameExtension:extension].identifier.UTF8String,
                   [all.firstObject isEqual:[UTType typeWithFilenameExtension:extension].identifier]);
            if ([extension.lowercaseString isEqual:@"plist"])
                printf("  %s\n", [[all sortedArrayUsingSelector:@selector(compare:)] componentsJoinedByString:@" "].UTF8String);
        }
    }
    return 0;
}
