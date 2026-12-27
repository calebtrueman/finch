/* SPDX-License-Identifier: MIT OR Apache-2.0
 * SecCodeSigner: ad-hoc signatures of copies of this program, alone, as a universal file and in
 * bundles, in a folder of its own that's removed afterwards. Every file it leaves is hashed, so
 * a difference in one byte shows. No identity or keychain is touched.
 *   finch-codesigner-test DIR   leaves the files in DIR to look at */
#include <CommonCrypto/CommonDigest.h>
#include <CoreFoundation/CoreFoundation.h>
#include <Security/Security.h>
#include <copyfile.h>
#include <dlfcn.h>
#include <fcntl.h>
#include <fts.h>
#include <libkern/OSByteOrder.h>
#include <limits.h>
#include <mach-o/dyld.h>
#include <mach-o/fat.h>
#include <mach-o/loader.h>
#include <removefile.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

typedef struct __SecCodeSigner *SecCodeSignerRef;
OSStatus SecCodeSignerCreate(CFDictionaryRef parameters, SecCSFlags flags, SecCodeSignerRef *signer);
OSStatus SecCodeSignerAddSignature(SecCodeSignerRef signer, SecStaticCodeRef code, SecCSFlags flags);
OSStatus SecCodeSignerAddSignatureWithErrors(SecCodeSignerRef signer, SecStaticCodeRef code, SecCSFlags flags, CFErrorRef *errors);
CFTypeID SecCodeSignerGetTypeID(void);
extern const CFStringRef kSecCodeSignerEntitlements, kSecCodeSignerFlags, kSecCodeSignerIdentity, kSecCodeSignerIdentifier, kSecCodeSignerIdentifierPrefix,
    kSecCodeSignerDigestAlgorithm, kSecCodeSignerDryRun, kSecCodeSignerPageSize, kSecCodeSignerPlatformIdentifier, kSecCodeSignerRequirements,
    kSecCodeSignerResourceRules, kSecCodeSignerRuntimeVersion, kSecCodeSignerSigningTime, kSecCodeSignerTeamIdentifier, kSecCodeSignerOmitAdhocFlag,
    kSecCodeSignerForceLibraryEntitlements;

static char self[PATH_MAX];
/* From SecCodeSigner.h. */
enum { kRemove = 1, kPreserve = 2, kNested = 4, kOpaque = 8, kV1 = 16, kNoV1 = 32, kRoot = 64 };

static CFTypeRef num(long long n) { return CFNumberCreate(NULL, kCFNumberLongLongType, &n); }

static CFMutableDictionaryRef dict(void)
{
	return CFDictionaryCreateMutable(NULL, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
}

static CFMutableDictionaryRef adhoc(void)
{
	CFMutableDictionaryRef d = dict();
	CFDictionarySetValue(d, kSecCodeSignerIdentity, kCFNull);
	return d;
}

static CFMutableDictionaryRef with(CFStringRef key, CFTypeRef value)
{
	CFMutableDictionaryRef d = adhoc();
	CFDictionarySetValue(d, key, value);
	return d;
}

static CFDataRef blob(uint32_t magic, const char *content, size_t n)
{
	uint32_t h[2] = {OSSwapHostToBigInt32(magic), OSSwapHostToBigInt32((uint32_t)n + 8)};
	CFMutableDataRef d = CFDataCreateMutable(NULL, 0);
	CFDataAppendBytes(d, (UInt8 *)h, 8);
	CFDataAppendBytes(d, (const UInt8 *)content, (CFIndex)n);
	return d;
}

static CFDataRef entitlements(const char *body)
{
	char *s;
	int n = asprintf(&s, "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" "
	    "\"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">\n<plist version=\"1.0\">%s</plist>\n", body);
	CFDataRef d = blob(0xfade7171, s, (size_t)n);
	free(s);
	return d;
}

static void writeFile(const char *path, const void *p, size_t n, mode_t mode)
{
	int fd = open(path, O_WRONLY | O_CREAT | O_TRUNC, mode);
	if (fd < 0 || write(fd, p, n) != (ssize_t)n)
		perror(path);
	close(fd);
}

static void writeText(const char *path, const char *text) { writeFile(path, text, strlen(text), 0644); }

static void copySelf(const char *path)
{
	copyfile(self, path, NULL, COPYFILE_DATA);
	chmod(path, 0755);
}

/* Two slices: this program, and the same with another processor in its header. */
static void writeUniversal(const char *path)
{
	int fd = open(self, O_RDONLY);
	struct stat st;
	fstat(fd, &st);
	size_t n = (size_t)st.st_size, second = (0x4000 + n + 0x3fff) & ~0x3fffULL;
	char *p = calloc(1, second + n);
	read(fd, p + 0x4000, n);
	close(fd);
	memcpy(p + second, p + 0x4000, n);
	struct mach_header_64 *h = (void *)(p + second);
	struct fat_header *f = (void *)p;
	struct fat_arch *a = (void *)(f + 1);
	*f = (struct fat_header){OSSwapHostToBigInt32(FAT_MAGIC), OSSwapHostToBigInt32(2)};
	a[0] = (struct fat_arch){(cpu_type_t)OSSwapHostToBigInt32((uint32_t)h->cputype), (cpu_subtype_t)OSSwapHostToBigInt32((uint32_t)h->cpusubtype),
	    OSSwapHostToBigInt32(0x4000), OSSwapHostToBigInt32((uint32_t)n), OSSwapHostToBigInt32(14)};
	h->cputype = CPU_TYPE_X86_64;
	h->cpusubtype = CPU_SUBTYPE_X86_64_ALL;
	a[1] = (struct fat_arch){(cpu_type_t)OSSwapHostToBigInt32(CPU_TYPE_X86_64), (cpu_subtype_t)OSSwapHostToBigInt32(CPU_SUBTYPE_X86_64_ALL),
	    OSSwapHostToBigInt32((uint32_t)second), OSSwapHostToBigInt32((uint32_t)n), OSSwapHostToBigInt32(14)};
	writeFile(path, p, second + n, 0755);
	free(p);
}

static int byName(const FTSENT **a, const FTSENT **b) { return strcmp((*a)->fts_name, (*b)->fts_name); }

static void list(const char *path)
{
	char *paths[] = {(char *)path, NULL};
	FTS *fts = fts_open(paths, FTS_PHYSICAL | FTS_NOCHDIR, byName);
	FTSENT *e;
	while ((e = fts_read(fts))) {
		if (e->fts_info != FTS_F)
			continue;
		int fd = open(e->fts_accpath, O_RDONLY);
		size_t n = (size_t)e->fts_statp->st_size;
		char *p = malloc(n + 1);
		n = (size_t)read(fd, p, n);
		close(fd);
		unsigned char hash[32];
		CC_SHA256(p, (CC_LONG)n, hash);
		printf("  %s %o %zu ", strcmp(e->fts_path, path) ? e->fts_path + strlen(path) + 1 : "file", e->fts_statp->st_mode & 07777, n);
		for (int i = 0; i < 8; i++)
			printf("%02x", hash[i]);
		printf("\n");
		if (!strcmp(e->fts_name, "CodeResources")) {
			p[n] = 0;
			printf("%s", p);
		}
		free(p);
	}
	fts_close(fts);
}

static CFURLRef url(const char *path)
{
	return CFURLCreateFromFileSystemRepresentation(NULL, (const UInt8 *)path, (CFIndex)strlen(path), false);
}

static void describe(SecStaticCodeRef code)
{
	CFDictionaryRef d = NULL;
	OSStatus err = SecCodeCopySigningInformation(code, kSecCSSigningInformation | kSecCSRequirementInformation, &d);
	CFStringRef keys[] = {kSecCodeInfoIdentifier, kSecCodeInfoFlags, kSecCodeInfoTeamIdentifier, kSecCodeInfoEntitlementsDict, kSecCodeInfoDigestAlgorithms};
	printf("  information %d:", (int)err);
	for (size_t i = 0; i < sizeof(keys) / sizeof(*keys); i++) {
		CFTypeRef v = d ? CFDictionaryGetValue(d, keys[i]) : NULL;
		if (!v)
			continue;
		CFStringRef s = CFGetTypeID(v) == CFDictionaryGetTypeID() ? CFStringCreateWithFormat(NULL, NULL, CFSTR("%ld"), CFDictionaryGetCount(v)) :
		    CFGetTypeID(v) == CFArrayGetTypeID() ? CFStringCreateWithFormat(NULL, NULL, CFSTR("%ld"), CFArrayGetCount(v)) : CFStringCreateWithFormat(NULL, NULL, CFSTR("%@"), v);
		char text[512];
		CFStringGetCString(s, text, sizeof(text), kCFStringEncodingUTF8);
		printf(" %s", text);
	}
	printf("\n");
}

/* Signs with these parameters, and shows the result and what the files are then. */
static OSStatus try(const char *title, const char *path, CFDictionaryRef parameters, SecCSFlags flags)
{
	SecCodeSignerRef signer = NULL;
	OSStatus err = SecCodeSignerCreate(parameters, flags, &signer);
	printf("== %s: create %d", title, (int)err);
	SecStaticCodeRef code = NULL;
	if (!err) {
		CFURLRef u = url(path);
		CFErrorRef error = NULL;
		printf(", code %d", (int)SecStaticCodeCreateWithPath(u, kSecCSDefaultFlags, &code));
		err = SecCodeSignerAddSignatureWithErrors(signer, code, kSecCSDefaultFlags, &error);
		printf(", sign %d", (int)err);
		if (error) {
			CFDictionaryRef user = CFErrorCopyUserInfo(error);
			CFURLRef culprit = CFDictionaryGetValue(user, kSecCFErrorPath);
			CFStringRef name = culprit ? CFURLCopyLastPathComponent(culprit) : NULL;
			char text[256] = "";
			if (name)
				CFStringGetCString(name, text, sizeof(text), kCFStringEncodingUTF8);
			printf(", error %ld %s %s", (long)CFErrorGetCode(error), CFEqual(CFErrorGetDomain(error), kCFErrorDomainOSStatus) ? "OSStatus" : "?", text);
		}
	}
	printf("\n");
	if (code) {
		if (!err)
			printf("  valid %d\n", (int)SecStaticCodeCheckValidity(code, kSecCSCheckAllArchitectures, NULL));
		describe(code);
	}
	list(path);
	return err;
}

static void file(const char *title, CFDictionaryRef parameters, SecCSFlags flags)
{
	char path[64];
	static int count;
	snprintf(path, sizeof(path), "program%d.x", count++);
	copySelf(path);
	try(title, path, parameters, flags);
}

static void makeApp(const char *root, const char *plist, bool nested)
{
	char path[PATH_MAX];
#define AT(...) (snprintf(path, sizeof(path), __VA_ARGS__), path)
	mkdir(root, 0755);
	mkdir(AT("%s/Contents", root), 0755);
	mkdir(AT("%s/Contents/MacOS", root), 0755);
	mkdir(AT("%s/Contents/Resources", root), 0755);
	mkdir(AT("%s/Contents/Resources/en.lproj", root), 0755);
	mkdir(AT("%s/Contents/Resources/Base.lproj", root), 0755);
	writeText(AT("%s/Contents/Info.plist", root), plist);
	writeText(AT("%s/Contents/PkgInfo", root), "APPL????");
	writeText(AT("%s/Contents/version.plist", root), "<plist/>");
	copySelf(AT("%s/Contents/MacOS/Main+1", root));
	writeText(AT("%s/Contents/Resources/a & b.txt", root), "a");
	writeText(AT("%s/Contents/Resources/.DS_Store", root), "no");
	writeText(AT("%s/Contents/Resources/\xc3\xa9t\xc3\xa9.txt", root), "summer");
	writeText(AT("%s/Contents/Resources/en.lproj/InfoPlist.strings", root), "en");
	writeText(AT("%s/Contents/Resources/en.lproj/locversion.plist", root), "no");
	writeText(AT("%s/Contents/Resources/Base.lproj/Main.txt", root), "base");
	symlink("a & b.txt", AT("%s/Contents/Resources/link", root));
	if (!nested)
		return;
	mkdir(AT("%s/Contents/Frameworks", root), 0755);
	copySelf(AT("%s/Contents/Frameworks/libone.dylib", root));
	copySelf(AT("%s/Contents/MacOS/helper", root));
	mkdir(AT("%s/Contents/Frameworks/Two.framework", root), 0755);
	mkdir(AT("%s/Contents/Frameworks/Two.framework/Versions", root), 0755);
	mkdir(AT("%s/Contents/Frameworks/Two.framework/Versions/A", root), 0755);
	mkdir(AT("%s/Contents/Frameworks/Two.framework/Versions/A/Resources", root), 0755);
	symlink("A", AT("%s/Contents/Frameworks/Two.framework/Versions/Current", root));
	symlink("Versions/Current/Two", AT("%s/Contents/Frameworks/Two.framework/Two", root));
	symlink("Versions/Current/Resources", AT("%s/Contents/Frameworks/Two.framework/Resources", root));
	copySelf(AT("%s/Contents/Frameworks/Two.framework/Versions/A/Two", root));
	writeText(AT("%s/Contents/Frameworks/Two.framework/Versions/A/Resources/Info.plist", root),
	    "<plist version=\"1.0\"><dict><key>CFBundleIdentifier</key><string>org.finch.two</string><key>CFBundleExecutable</key><string>Two</string>"
	    "<key>CFBundlePackageType</key><string>FMWK</string></dict></plist>");
	writeText(AT("%s/Contents/Frameworks/Two.framework/Versions/A/Resources/x.txt", root), "x");
}

#define PLIST(more) "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<plist version=\"1.0\"><dict><key>CFBundleExecutable</key><string>Main+1</string>" \
	"<key>CFBundlePackageType</key><string>APPL</string>" more "</dict></plist>"
#define IDENTIFIER "<key>CFBundleIdentifier</key><string>org.finch.app</string>"

static void files(void)
{
	copySelf("a.out");
	try("plain", "a.out", adhoc(), 0);
	try("again", "a.out", adhoc(), 0);
	try("removed", "a.out", dict(), kRemove);
	try("removed again", "a.out", dict(), kRemove);
	try("after removing", "a.out", adhoc(), 0);
	static const char *names[] = {"tool", "tool.2.3.4", "tool2.5", "tool.1", "tool.sh", "9tool", "libz.1.2.dylib", "org.finch.tool"};
	for (size_t i = 0; i < sizeof(names) / sizeof(*names); i++) {
		copySelf(names[i]);
		try(names[i], names[i], adhoc(), 0);
	}
	file("identifier", with(kSecCodeSignerIdentifier, CFSTR("some \xc3\xa9")), 0);
	file("empty identifier", with(kSecCodeSignerIdentifier, CFSTR("")), 0);
	file("prefix", with(kSecCodeSignerIdentifierPrefix, CFSTR("org.finch.")), 0);
	file("prefix without a dot", with(kSecCodeSignerIdentifierPrefix, CFSTR("finch-")), 0);
	file("flags", with(kSecCodeSignerFlags, num(0x2000 | 0x100)), 0);
	file("runtime", with(kSecCodeSignerFlags, num(0x10000)), 0);
	CFMutableDictionaryRef d = with(kSecCodeSignerFlags, num(0x10000));
	CFDictionarySetValue(d, kSecCodeSignerRuntimeVersion, CFSTR("12.3.1"));
	file("runtime 12.3.1", d, 0);
	file("runtime version alone", with(kSecCodeSignerRuntimeVersion, CFSTR("14")), 0);
	static const CFStringRef versions[] = {CFSTR(""), CFSTR("0.0"), CFSTR("1."), CFSTR("1.2.3.4"), CFSTR("256"), CFSTR("a"), CFSTR("1.a"), CFSTR("-1")};
	for (size_t i = 0; i < sizeof(versions) / sizeof(*versions); i++)
		file("bad version", with(kSecCodeSignerRuntimeVersion, versions[i]), 0);
	file("team", with(kSecCodeSignerTeamIdentifier, CFSTR("ABCDE12345")), 0);
	file("platform", with(kSecCodeSignerPlatformIdentifier, num(3)), 0);
	file("bad platform", with(kSecCodeSignerPlatformIdentifier, num(256)), 0);
	file("no ad-hoc flag", with(kSecCodeSignerOmitAdhocFlag, kCFBooleanTrue), 0);
	file("dry run", with(kSecCodeSignerDryRun, kCFBooleanTrue), 0);
	file("page size 4096", with(kSecCodeSignerPageSize, num(4096)), 0);
	file("page size 0", with(kSecCodeSignerPageSize, num(0)), 0);
	for (int type = 1; type <= 4; type++)
		file("digest", with(kSecCodeSignerDigestAlgorithm, num(type)), 0);
	CFTypeRef two[] = {num(2), num(1)}, three[] = {num(4), num(2), num(1)};
	file("two digests", with(kSecCodeSignerDigestAlgorithm, CFArrayCreate(NULL, two, 2, &kCFTypeArrayCallBacks)), 0);
	file("three digests", with(kSecCodeSignerDigestAlgorithm, CFArrayCreate(NULL, three, 3, &kCFTypeArrayCallBacks)), 0);
	file("signing time", with(kSecCodeSignerSigningTime, CFDateCreate(NULL, 0)), 0);
	copySelf("a.out");
	writeUniversal("both");
	try("universal", "both", adhoc(), 0);
	try("universal again", "both", with(kSecCodeSignerEntitlements, entitlements("<dict/>")), 0);
	try("universal removed", "both", dict(), kRemove);
}

static void entitled(void)
{
	static const char *const bodies[] = {
		"<dict/>",
		"<dict><key>com.apple.security.cs.allow-jit</key><true/><key>a</key><false/></dict>",
		"<dict><key>get-task-allow</key><true/><key>dynamic-codesigning</key><true/><key>com.apple.private.cs.debugger</key><true/></dict>",
		"<dict><key>z</key><integer>1</integer><key>Z</key><integer>-1</integer><key>b</key><integer>127</integer><key>c</key><integer>128</integer>"
		"<key>d</key><integer>-129</integer><key>e</key><integer>0</integer><key>f</key><integer>9223372036854775807</integer></dict>",
		"<dict><key>array</key><array><string>one</string><string>\xc3\xa9</string><true/><array/></array><key>dict</key><dict><key>y</key><string/>"
		"<key>x</key><dict/></dict></dict>",
		"<dict><key>long</key><string>0123456789012345678901234567890123456789012345678901234567890123456789012345678901234567890123456789"
		"0123456789012345678901234567890123456789012345678901234567890123456789012345678901234567890123456789"
		"0123456789012345678901234567890123456789012345678901234567890123456789</string></dict>",
		"<dict><key>data</key><data>AQID</data></dict>",
		"<dict><key>real</key><real>1.5</real></dict>",
		"<dict><key>date</key><date>2020-01-01T00:00:00Z</date></dict>",
		"<array/>",
	};
	for (size_t i = 0; i < sizeof(bodies) / sizeof(*bodies); i++) {
		char title[64];
		snprintf(title, sizeof(title), "entitlements %zu", i);
		file(title, with(kSecCodeSignerEntitlements, entitlements(bodies[i])), 0);
	}
	file("not a plist", with(kSecCodeSignerEntitlements, blob(0xfade7171, "hello", 5)), 0);
	/* Apple's goes by the length in the blob's header, and crashes without one. */
	file("another blob", with(kSecCodeSignerEntitlements, blob(0xfade7172, "hello", 5)), 0);
}

static void refused(void)
{
	SecCodeSignerRef signer = NULL;
	CFTypeRef s = CFSTR("s");
	printf("type %d\n", SecCodeSignerGetTypeID() != 0);
	printf("no parameters %d, empty %d, empty remove %d\n", (int)SecCodeSignerCreate(NULL, 0, &signer), (int)SecCodeSignerCreate(dict(), 0, &signer),
	    (int)SecCodeSignerCreate(dict(), kRemove, &signer));
	printf("no signer %d\n", (int)SecCodeSignerCreate(adhoc(), 0, NULL));
	printf("flags %d %d\n", (int)SecCodeSignerCreate(adhoc(), 1u << 20, &signer), (int)SecCodeSignerCreate(adhoc(), 1u << 31, &signer));
	const CFStringRef keys[] = {kSecCodeSignerIdentity, kSecCodeSignerFlags, kSecCodeSignerIdentifier, kSecCodeSignerIdentifierPrefix, kSecCodeSignerEntitlements,
	    kSecCodeSignerPageSize, kSecCodeSignerPlatformIdentifier, kSecCodeSignerRequirements, kSecCodeSignerResourceRules, kSecCodeSignerRuntimeVersion,
	    kSecCodeSignerSigningTime, kSecCodeSignerTeamIdentifier};
	for (size_t i = 0; i < sizeof(keys) / sizeof(*keys); i++)
		printf("%s: a string %d, a boolean %d\n", CFStringGetCStringPtr(keys[i], kCFStringEncodingUTF8), i == 7 ? 0 : (int)SecCodeSignerCreate(with(keys[i], s), 0, &signer),
		    (int)SecCodeSignerCreate(with(keys[i], kCFBooleanTrue), 0, &signer));
	copySelf("refused");
	SecStaticCodeRef code;
	SecStaticCodeCreateWithPath(url("refused"), 0, &code);
	SecCodeSignerCreate(adhoc(), 0, &signer);
	printf("add: %d %d %d %d\n", (int)SecCodeSignerAddSignature(NULL, code, 0), (int)SecCodeSignerAddSignature(signer, NULL, 0), (int)SecCodeSignerAddSignature(signer, code, 1),
	    (int)SecCodeSignerAddSignature((SecCodeSignerRef)code, code, 0));
	char empty[4] = {0};
	file("requirements", with(kSecCodeSignerRequirements, blob(0xfade0c01, empty, 4)), 0);
	file("bad requirements", with(kSecCodeSignerRequirements, blob(0xfade0c00, empty, 4)), 0);
}

static void bundles(void)
{
	makeApp("One.app", PLIST(IDENTIFIER), false);
	try("app", "One.app", adhoc(), 0);
	writeText("One.app/Contents/_CodeSignature/CodeDirectory", "old");
	try("app again", "One.app", with(kSecCodeSignerEntitlements, entitlements("<dict><key>a.b</key><true/></dict>")), 0);
	try("app removed", "One.app", dict(), kRemove);
	try("version 1", "One.app", adhoc(), kV1);
	try("no version 1", "One.app", adhoc(), kNoV1);
	try("opaque", "One.app", adhoc(), kOpaque);
	try("root", "One.app", adhoc(), kRoot);
	CFTypeRef two[] = {num(2), num(1)};
	try("two digests", "One.app", with(kSecCodeSignerDigestAlgorithm, CFArrayCreate(NULL, two, 2, &kCFTypeArrayCallBacks)), 0);
	CFMutableDictionaryRef rules = dict(), one = dict();
	CFDictionarySetValue(rules, CFSTR("rules"), one);
	CFDictionarySetValue(one, CFSTR("^Resources/a"), kCFBooleanTrue);
	try("own rules", "One.app", with(kSecCodeSignerResourceRules, rules), 0);
	CFDictionarySetValue(one, CFSTR("("), kCFBooleanTrue);
	try("bad rules", "One.app", with(kSecCodeSignerResourceRules, rules), 0);
	try("no rules", "One.app", with(kSecCodeSignerResourceRules, dict()), 0);
	try("by its executable", "One.app/Contents/MacOS/Main+1", adhoc(), 0);
	list("One.app");

	makeApp("Two 1.5.app", PLIST(""), false);
	try("no identifier", "Two 1.5.app", adhoc(), 0);
	makeApp("Name.app", PLIST("<key>CFBundleName</key><string>Named</string>"), false);
	try("a name", "Name.app", with(kSecCodeSignerIdentifierPrefix, CFSTR("org.finch.")), 0);
	makeApp("Flags.app", PLIST(IDENTIFIER "<key>CSFlags</key><string>hard,kill,library-validation,runtime</string>"), false);
	try("flags by name", "Flags.app", adhoc(), 0);
	makeApp("Number.app", PLIST(IDENTIFIER "<key>CSFlags</key><integer>256</integer>"), false);
	try("flags by number", "Number.app", adhoc(), 0);
	makeApp("Wrong.app", PLIST(IDENTIFIER "<key>CSFlags</key><string>hard,nothing</string>"), false);
	try("a flag there isn't", "Wrong.app", adhoc(), 0);
	makeApp("Link.app", PLIST(IDENTIFIER), false);
	symlink("a", "Link.app/Contents/Resources/en.lproj/.DS_Store");
	try("a .DS_Store that's a link", "Link.app", adhoc(), 0);

	makeApp("Nested.app", PLIST(IDENTIFIER), true);
	try("signed code inside", "Nested.app", adhoc(), 0);
	try("and that too", "Nested.app", adhoc(), kNested);
	try("one of them", "Nested.app/Contents/Frameworks/Two.framework", adhoc(), 0);
	try("now the app", "Nested.app", adhoc(), 0);
	try("unsigned code inside", "Nested.app/Contents/Frameworks/libone.dylib", dict(), kRemove);
	try("the app then", "Nested.app", adhoc(), 0);
	try("only what isn't signed", "Nested.app", adhoc(), kNested | kPreserve);
	writeText("Nested.app/Contents/Frameworks/notes.txt", "not code");
	try("a file that isn't code", "Nested.app", adhoc(), 0);
}

int main(int argc, char **argv)
{
	setvbuf(stdout, NULL, _IOLBF, 0);
	Dl_info info;
	dladdr((void *)SecCodeSignerCreate, &info);
	printf("%s\n", info.dli_fname);
	uint32_t size = sizeof(self);
	char raw[PATH_MAX], place[] = "/tmp/finch-codesigner.XXXXXX";
	_NSGetExecutablePath(raw, &size);
	realpath(raw, self);
	if (chdir(argc > 1 ? argv[1] : mkdtemp(place)))
		return 1;
	files();
	entitled();
	refused();
	bundles();
	if (argc == 1)
		removefile(place, NULL, REMOVEFILE_RECURSIVE);
	return 0;
}
