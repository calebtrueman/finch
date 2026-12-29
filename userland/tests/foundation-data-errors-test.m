/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* NSData and files that can't be read or written: the error says why. The same on macOS and on Finch. */
#import <Foundation/Foundation.h>
#include <sys/stat.h>

static NSString *folder;
static NSString *in(NSString *name) { return [folder stringByAppendingPathComponent:name]; }
static void why(const char *what, BOOL ok, NSError *e, NSString *path)
{
	NSError *under = e.userInfo[NSUnderlyingErrorKey];
	printf("%s: %d %s %ld path %d under %s %ld\n", what, ok, e ? e.domain.UTF8String : "-", (long)e.code, [e.userInfo[NSFilePathErrorKey] isEqual:path], under ? under.domain.UTF8String : "-", (long)under.code);
}
static void readIt(const char *what, NSString *path) { NSError *e = nil; NSData *d = [NSData dataWithContentsOfFile:path options:0 error:&e]; why(what, d != nil, e, path); }
static void writeIt(const char *what, NSString *path)
{
	for (int atomic = 0; atomic < 2; atomic++) {
		NSError *e = nil; BOOL ok = [[@"x" dataUsingEncoding:NSUTF8StringEncoding] writeToFile:path options:atomic ? NSDataWritingAtomic : 0 error:&e]; why([NSString stringWithFormat:@"%s%s", what, atomic ? ", atomic" : ""].UTF8String, ok, e, path);
	}
}
int main(void)
{
	@autoreleasepool {
		folder = [NSTemporaryDirectory() stringByAppendingPathComponent:[@"finch-data-" stringByAppendingString:NSUUID.UUID.UUIDString]];
		if (mkdir(folder.fileSystemRepresentation, 0700)) return 1;
		mkdir(in(@"dir").fileSystemRepresentation, 0700); mkdir(in(@"locked").fileSystemRepresentation, 0500); NSString *lengthy = [@"" stringByPaddingToLength:300 withString:@"x" startingAtIndex:0];
		writeIt("a file", in(@"a")); chmod(in(@"a").fileSystemRepresentation, 0); readIt("no permission", in(@"a")); chmod(in(@"a").fileSystemRepresentation, 0400);
		readIt("a file", in(@"a")); readIt("nothing there", in(@"none")); readIt("a folder", in(@"dir")); readIt("below a file", in(@"a/b")); readIt("a long name", in(lengthy));
		writeIt("no folder", in(@"none/a")); writeIt("a folder", in(@"dir")); writeIt("a locked folder", in(@"locked/a")); writeIt("below a file", in(@"a/b")); writeIt("a long name", in(lengthy));
		NSError *e = nil; BOOL ok = [NSData.data writeToFile:in(@"a") options:NSDataWritingWithoutOverwriting error:&e]; why("without overwriting", ok, e, in(@"a"));
		struct stat st; chmod(in(@"a").fileSystemRepresentation, 0640); [NSData.data writeToFile:in(@"a") options:NSDataWritingAtomic error:nil]; stat(in(@"a").fileSystemRepresentation, &st); printf("permissions after an atomic write: %o\n", st.st_mode & 0777);
		NSString *link = in(@"link"); symlink("a", link.fileSystemRepresentation); [[@"yz" dataUsingEncoding:NSUTF8StringEncoding] writeToFile:link options:NSDataWritingAtomic error:nil]; lstat(link.fileSystemRepresentation, &st); printf("a link: still one %d, %lu %lu bytes\n", S_ISLNK(st.st_mode), (unsigned long)[NSData dataWithContentsOfFile:link].length, (unsigned long)[NSData dataWithContentsOfFile:in(@"a")].length);
		NSString *almost = in([@"" stringByPaddingToLength:255 withString:@"y" startingAtIndex:0]); writeIt("the longest name", almost); [NSFileManager.defaultManager removeItemAtPath:almost error:nil];
		printf("left behind: %s\n", [[[NSFileManager.defaultManager contentsOfDirectoryAtPath:folder error:nil] sortedArrayUsingSelector:@selector(compare:)] componentsJoinedByString:@" "].UTF8String);
		chmod(in(@"locked").fileSystemRepresentation, 0700); [NSFileManager.defaultManager removeItemAtPath:folder error:nil];
	}
	return 0;
}
