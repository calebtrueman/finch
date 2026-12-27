/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * SecCodeSigner: ad-hoc code signatures, for Mach-O files and bundles built around one.
 *
 * What's written is what Apple's writes, byte for byte: the same rules about which of a bundle's
 * files are sealed (CodeResources), the same code directories, and the same room left at the end
 * of the file. The keys' names and the rules are those of Apple's published Security source.
 *
 * Signing with an identity isn't here (it needs a CMS signature with Apple's code directory
 * attributes), nor are detached signatures, editing one, keeping parts of the one there is,
 * launch constraints, timestamps, 32-bit code, or code that isn't Mach-O. Asking for one of them
 * is refused with errSecCSUnimplemented; nothing is signed without it.
 */
#include "SecCodeInternal.h"
#include <copyfile.h>
#include <errno.h>
#include <fcntl.h>
#include <dirent.h>
#include <fts.h>
#include <limits.h>
#include <mach-o/fat.h>
#include <mach-o/loader.h>
#include <openssl/evp.h>
#include <regex.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

typedef struct __SecCodeSigner *SecCodeSignerRef;

SEC_API CFTypeID SecCodeSignerGetTypeID(void);
SEC_API OSStatus SecCodeSignerCreate(CFDictionaryRef parameters, SecCSFlags flags, SecCodeSignerRef *signer);
SEC_API OSStatus SecCodeSignerAddSignature(SecCodeSignerRef signer, SecStaticCodeRef code, SecCSFlags flags);
SEC_API OSStatus SecCodeSignerAddSignatureWithErrors(SecCodeSignerRef signer, SecStaticCodeRef code, SecCSFlags flags, CFErrorRef *errors);

#define KEY(name, value) SEC_API const CFStringRef name = CFSTR(value)
KEY(kSecCodeSignerDigestAlgorithm, "digest-algorithm");
KEY(kSecCodeSignerDryRun, "dryrun");
KEY(kSecCodeSignerEntitlements, "entitlements");
KEY(kSecCodeSignerFlags, "flags");
KEY(kSecCodeSignerForceLibraryEntitlements, "force-library-entitlements");
KEY(kSecCodeSignerIdentifier, "identifier");
KEY(kSecCodeSignerIdentifierPrefix, "identifier-prefix");
KEY(kSecCodeSignerIdentity, "signer");
KEY(kSecCodeSignerOmitAdhocFlag, "omit-adhoc-flag");
KEY(kSecCodeSignerPageSize, "pagesize");
KEY(kSecCodeSignerPlatformIdentifier, "platform-identifier");
KEY(kSecCodeSignerRequirements, "requirements");
KEY(kSecCodeSignerResourceRules, "resource-rules");
KEY(kSecCodeSignerRuntimeVersion, "runtime-version");
KEY(kSecCodeSignerSigningTime, "signing-time");
KEY(kSecCodeSignerTeamIdentifier, "teamidentifier");

/* Signing options (SecCodeSigner.h). */
enum {
	kRemoveSignature = 1 << 0,
	kPreserveSignature = 1 << 1,
	kSignNestedCode = 1 << 2,
	kSignOpaque = 1 << 3,
	kSignV1 = 1 << 4,
	kSignNoV1 = 1 << 5,
	kSignBundleRoot = 1 << 6,
	kGenerateEntitlementDER = 1 << 9,   /* it always is */
	kSingleThreaded = 1 << 11,          /* so is this */
};
#define kKnownFlags 0xfffu   /* and stripping extended attributes, 1 << 17 */
#define kStripXattrs (1u << 17)
#define kSupportedFlags (kRemoveSignature | kPreserveSignature | kSignNestedCode | kSignOpaque | kSignV1 | kSignNoV1 | \
	kSignBundleRoot | kGenerateEntitlementDER | kSingleThreaded)

enum { kSlotInfo = 1, kSlotRequirements, kSlotResources, kSlotEntitlements = 5, kSlotEntitlementsDER = 7, kSlots };
enum { kHashSHA1 = 1, kHashSHA256 = 2, kHashCount = 5 };
#define kSlotAlternateCD 0x1000u
#define kSlotCMS 0x10000u
/* Left for a CMS signature even when there's none. */
#define kCMSRoom 18000

typedef struct {
	CFRuntimeBase base;
	SecCSFlags options;
	bool hasIdentity, hasFlags, dryRun, omitAdhoc, forceLibraryEntitlements, hasPageSize;
	uint32_t flags, runtime, digests;   /* digests: a bit for each hash type */
	uint8_t platform;
	size_t pageSize;
	CFStringRef identifier, prefix, team;
	CFDataRef entitlements, requirements;
	CFDictionaryRef resourceRules;
} Signer;

static void signerFree(CFTypeRef o)
{
	Signer *s = (Signer *)o;
	CFTypeRef refs[] = {s->identifier, s->prefix, s->team, s->entitlements, s->requirements, s->resourceRules};
	for (size_t i = 0; i < sizeof(refs) / sizeof(*refs); i++)
		if (refs[i])
			CFRelease(refs[i]);
}
SEC_DEFINE_TYPE(SecCodeSignerGetTypeID, "SecCodeSigner", signerFree, NULL, NULL)

static uint32_t be32(const uint8_t *p)
{
	return ((uint32_t)p[0] << 24) | ((uint32_t)p[1] << 16) | ((uint32_t)p[2] << 8) | p[3];
}

static void put32(uint8_t *p, uint32_t v)
{
	p[0] = v >> 24, p[1] = v >> 16, p[2] = v >> 8, p[3] = v;
}

static void put64(uint8_t *p, uint64_t v)
{
	put32(p, v >> 32);
	put32(p + 4, (uint32_t)v);
}

static bool isType(CFTypeRef o, CFTypeID t)
{
	return o && CFGetTypeID(o) == t;
}

static OSStatus unixError(void)
{
	return errSecErrnoBase + errno;
}

static bool pathOf(CFURLRef url, char path[PATH_MAX])
{
	return url && CFURLGetFileSystemRepresentation(url, true, (UInt8 *)path, PATH_MAX);
}

/* ---- Parameters ---- */

/* A parameter, which must be of its type. */
static OSStatus get(CFDictionaryRef d, CFStringRef key, CFTypeID type, CFTypeRef *value)
{
	*value = CFDictionaryGetValue(d, key);
	return !*value || CFGetTypeID(*value) == type ? 0 : errSecCSBadDictionaryFormat;
}

static OSStatus getNumber(CFDictionaryRef d, CFStringRef key, bool *given, int64_t *value)
{
	CFTypeRef n;
	OSStatus err = get(d, key, CFNumberGetTypeID(), &n);
	*given = !err && n;
	if (*given)
		CFNumberGetValue(n, kCFNumberSInt64Type, value);
	return err;
}

/* "x", "x.y" or "x.y.z", which isn't 0. */
static bool parseVersion(CFStringRef text, uint32_t *version)
{
	char s[32];
	if (!CFStringGetCString(text, s, sizeof(s), kCFStringEncodingUTF8) || !*s)
		return false;
	int shift = 16;
	for (char *p = s;; p++, shift -= 8) {
		char *end;
		long n = strtol(p, &end, 10);
		if (shift < 0 || end == p || n < 0 || n > UINT8_MAX)
			return false;
		*version |= (uint32_t)n << shift;
		p = end;
		if (!*p)
			return *version != 0;
		if (*p != '.')
			return false;
	}
}

static OSStatus addDigest(Signer *s, CFTypeRef number)
{
	int type = 0;
	if (!isType(number, CFNumberGetTypeID()) || !CFNumberGetValue(number, kCFNumberIntType, &type))
		return errSecCSBadDictionaryFormat;
	size_t size;
	if (type < 0 || type >= kHashCount || !_SecCodeHashFor(type, &size))
		return errSecCSUnsupportedDigestAlgorithm;
	s->digests |= 1u << type;
	return 0;
}

static OSStatus parse(Signer *s, CFDictionaryRef d)
{
	static const CFStringRef unsupported[] = {CFSTR("detached"), CFSTR("preserve-metadata"), CFSTR("lwcr-self"), CFSTR("lwcr-parent"),
	    CFSTR("lwcr-responsible"), CFSTR("lwcr-library"), CFSTR("no-macho"), CFSTR("cmssize"), CFSTR("preserve-afsc")};
	CFTypeRef v;
	OSStatus err;
	bool given;
	int64_t n;

	if ((v = CFDictionaryGetValue(d, kSecCodeSignerIdentity))) {
		if (isType(v, SecIdentityGetTypeID()))
			return errSecCSUnimplemented;
		if (v != kCFNull)
			return errSecCSInvalidObjectRef;
		s->hasIdentity = true;
	}
	for (size_t i = 0; i < sizeof(unsupported) / sizeof(*unsupported); i++)
		if ((v = CFDictionaryGetValue(d, unsupported[i])) && v != kCFBooleanFalse)
			return errSecCSUnimplemented;
	if ((err = getNumber(d, kSecCodeSignerFlags, &s->hasFlags, &n)))
		return err;
	if (s->hasFlags)
		s->flags = (uint32_t)n;
	if ((v = CFDictionaryGetValue(d, kSecCodeSignerDigestAlgorithm))) {
		if (isType(v, CFArrayGetTypeID())) {
			for (CFIndex i = 0; !err && i < CFArrayGetCount(v); i++)
				err = addDigest(s, CFArrayGetValueAtIndex(v, i));
		} else
			err = addDigest(s, v);
		if (err)
			return err;
	}
	if ((v = CFDictionaryGetValue(d, kSecCodeSignerSigningTime)) && v != kCFNull && !isType(v, CFDateGetTypeID()))
		return errSecCSInvalidObjectRef;
	if ((err = getNumber(d, kSecCodeSignerPlatformIdentifier, &given, &n)))
		return err;
	if (given && (n < 0 || n > UINT8_MAX))
		return errSecCSInvalidPlatform;
	if (given)
		s->platform = (uint8_t)n;
	if ((v = CFDictionaryGetValue(d, kSecCodeSignerRequirements))) {
		if (isType(v, CFStringGetTypeID()))
			return errSecCSUnimplemented;
		if (!isType(v, CFDataGetTypeID()))
			return errSecCSInvalidObjectRef;
		s->requirements = CFDataCreateCopy(NULL, v);
	}
	if ((err = getNumber(d, kSecCodeSignerPageSize, &s->hasPageSize, &n)))
		return err;
	if (s->hasPageSize) {
		if (n < 0 || (n & (n - 1)))
			return errSecCSInvalidFlags;
		s->pageSize = (size_t)n;
	}
	const struct {
		CFStringRef key;
		CFTypeID type;
		CFTypeRef *value;
	} objects[] = {
		{kSecCodeSignerIdentifier, CFStringGetTypeID(), (CFTypeRef *)&s->identifier},
		{kSecCodeSignerTeamIdentifier, CFStringGetTypeID(), (CFTypeRef *)&s->team},
		{kSecCodeSignerIdentifierPrefix, CFStringGetTypeID(), (CFTypeRef *)&s->prefix},
		{kSecCodeSignerResourceRules, CFDictionaryGetTypeID(), (CFTypeRef *)&s->resourceRules},
		{kSecCodeSignerEntitlements, CFDataGetTypeID(), (CFTypeRef *)&s->entitlements},
	};
	for (size_t i = 0; i < sizeof(objects) / sizeof(*objects); i++) {
		if ((err = get(d, objects[i].key, objects[i].type, &v)))
			return err;
		if (v)
			*objects[i].value = CFRetain(v);
	}
	s->dryRun = CFDictionaryGetValue(d, kSecCodeSignerDryRun) == kCFBooleanTrue;
	s->omitAdhoc = CFDictionaryGetValue(d, kSecCodeSignerOmitAdhocFlag) == kCFBooleanTrue;
	s->forceLibraryEntitlements = CFDictionaryGetValue(d, kSecCodeSignerForceLibraryEntitlements) == kCFBooleanTrue;
	if (CFDictionaryGetValue(d, CFSTR("timestamp-required")) == kCFBooleanTrue)
		return errSecCSUnimplemented;
	if ((err = get(d, kSecCodeSignerRuntimeVersion, CFStringGetTypeID(), &v)))
		return err;
	return v && !parseVersion(v, &s->runtime) ? errSecCSInvalidRuntimeVersion : 0;
}

OSStatus SecCodeSignerCreate(CFDictionaryRef parameters, SecCSFlags flags, SecCodeSignerRef *signer)
{
	if (flags & ~(kKnownFlags | kStripXattrs))
		return errSecCSInvalidFlags;
	if (flags & ~kSupportedFlags)
		return errSecCSUnimplemented;
	if (!isType(parameters, CFDictionaryGetTypeID()))
		return errSecCSBadDictionaryFormat;
	Signer *s = (Signer *)_SecCreateInstance(SecCodeSignerGetTypeID(), sizeof(*s));
	s->options = flags;
	OSStatus err = parse(s, parameters);
	if (!err && !s->hasIdentity && !(flags & kRemoveSignature))
		err = errSecCSInvalidObjectRef;
	if (!err && !signer)
		err = errSecCSObjectRequired;
	if (err)
		CFRelease(s);
	else
		*signer = (SecCodeSignerRef)s;
	return err;
}

/* ---- Mach-O files ---- */

typedef struct {
	uint8_t *p;
	size_t n;
	cpu_type_t cpu;
	uint32_t align;      /* of the slice in a universal file, as a power of two */
	uint32_t subtype;
} Slice;

typedef struct {
	struct segment_command_64 *text, *linkedit;
	struct linkedit_data_command *signature;
	const struct uuid_command *uuid;
	struct symtab_command *symbols;
	uint32_t platform, minimum, sdk;
	uint32_t firstSection;   /* where the load commands must end */
} Commands;

static struct mach_header_64 *header(const Slice *s)
{
	return (struct mach_header_64 *)s->p;
}

static OSStatus readCommands(const Slice *s, Commands *c)
{
	memset(c, 0, sizeof(*c));
	c->firstSection = UINT32_MAX;
	const struct mach_header_64 *h = header(s);
	if (s->n < sizeof(*h) || h->magic != MH_MAGIC_64 || h->sizeofcmds > s->n - sizeof(*h))
		return s->n >= 4 && h->magic == MH_MAGIC ? errSecCSUnimplemented : errSecCSBadMainExecutable;
	size_t at = sizeof(*h), end = at + h->sizeofcmds;
	for (uint32_t i = 0; i < h->ncmds; i++) {
		struct load_command *lc = (void *)(s->p + at);
		if (end - at < sizeof(*lc) || lc->cmdsize < sizeof(*lc) || lc->cmdsize > end - at)
			return errSecCSBadMainExecutable;
		struct segment_command_64 *segment = (void *)lc;
		struct build_version_command *build = (void *)lc;
		struct version_min_command *oldest = (void *)lc;
		uint32_t platform = 0;
		switch (lc->cmd) {
		case LC_SEGMENT_64:
			if (lc->cmdsize < sizeof(*segment) || segment->nsects > (lc->cmdsize - sizeof(*segment)) / sizeof(struct section_64) ||
			    segment->fileoff > s->n || segment->filesize > s->n - segment->fileoff)
				return errSecCSBadMainExecutable;
			if (!strncmp(segment->segname, SEG_TEXT, 16))
				c->text = segment;
			else if (!strncmp(segment->segname, SEG_LINKEDIT, 16))
				c->linkedit = segment;
			for (uint32_t j = 0; j < segment->nsects; j++) {
				const struct section_64 *section = (struct section_64 *)(segment + 1) + j;
				if (section->offset && section->size && (section->flags & SECTION_TYPE) != S_ZEROFILL && section->offset < c->firstSection)
					c->firstSection = section->offset;
			}
			break;
		case LC_CODE_SIGNATURE:
			c->signature = (void *)lc;
			if (lc->cmdsize < sizeof(*c->signature) || c->signature->dataoff > s->n || c->signature->datasize > s->n - c->signature->dataoff)
				return errSecCSBadMainExecutable;
			break;
		case LC_UUID:
			if (lc->cmdsize != sizeof(*c->uuid))
				return errSecCSSignatureInvalid;
			c->uuid = (void *)lc;
			break;
		case LC_SYMTAB:
			if (lc->cmdsize >= sizeof(*c->symbols))
				c->symbols = (void *)lc;
			break;
		case LC_BUILD_VERSION:
			if (lc->cmdsize >= sizeof(*build) && !c->platform)
				c->platform = build->platform, c->minimum = build->minos, c->sdk = build->sdk;
			break;
		case LC_VERSION_MIN_MACOSX: platform = PLATFORM_MACOS; break;
		case LC_VERSION_MIN_IPHONEOS: platform = PLATFORM_IOS; break;
		case LC_VERSION_MIN_TVOS: platform = PLATFORM_TVOS; break;
		case LC_VERSION_MIN_WATCHOS: platform = PLATFORM_WATCHOS; break;
		}
		if (platform && lc->cmdsize >= sizeof(*oldest) && !c->platform)
			c->platform = platform, c->minimum = oldest->version, c->sdk = oldest->sdk;
		at += lc->cmdsize;
	}
	return 0;
}

static size_t roundUp(size_t n, size_t to)
{
	return (n + to - 1) / to * to;
}

/* A copy of a slice with room for a signature at its end, or with none if the size is 0. */
static OSStatus allocate(const Slice *in, size_t room, Slice *out)
{
	Commands c;
	OSStatus err = readCommands(in, &c);
	if (err)
		return err;
	if (!c.linkedit || (!c.signature && !room && in->n < c.linkedit->fileoff + c.linkedit->filesize))
		return errSecCSInternalError;
	size_t end = c.signature ? c.signature->dataoff : c.linkedit->fileoff + c.linkedit->filesize;
	if (end < c.linkedit->fileoff || end < sizeof(struct mach_header_64) + header(in)->sizeofcmds + sizeof(*c.signature))
		return errSecCSBadMainExecutable;
	size_t start = room ? roundUp(end, 16) : end;
	if (start + room > UINT32_MAX)
		return errSecCSTooBig;
	*out = *in;
	out->n = start + room;
	if (!(out->p = calloc(1, out->n)))
		return errSecErrnoBase + ENOMEM;
	/* What was there of an old signature stays, after the new one, as it does with Apple's. */
	memcpy(out->p, in->p, in->n < out->n ? in->n : out->n);
	readCommands(&(Slice){out->p, in->n}, &c);

	struct mach_header_64 *h = header(out);
	uint8_t *commandsEnd = out->p + sizeof(*h) + h->sizeofcmds;
	if (room && !c.signature) {
		if (commandsEnd + sizeof(*c.signature) - out->p > c.firstSection) {
			free(out->p);
			out->p = NULL;
			return errSecCSInternalError;
		}
		c.signature = (void *)commandsEnd;
		*c.signature = (struct linkedit_data_command){.cmd = LC_CODE_SIGNATURE, .cmdsize = sizeof(*c.signature)};
		h->ncmds++;
		h->sizeofcmds += sizeof(*c.signature);
	} else if (!room && c.signature) {
		uint8_t *p = (uint8_t *)c.signature;
		uint32_t size = c.signature->cmdsize;
		memmove(p, p + size, commandsEnd - p - size);
		memset(commandsEnd - size, 0, size);
		h->ncmds--;
		h->sizeofcmds -= size;
		if ((uint8_t *)c.linkedit > p)
			c.linkedit = (void *)((uint8_t *)c.linkedit - size);
	}
	if (room) {
		c.signature->dataoff = (uint32_t)start;
		c.signature->datasize = (uint32_t)room;
	}
	c.linkedit->filesize = out->n - c.linkedit->fileoff;
	if (room)   /* it isn't made smaller again */
		c.linkedit->vmsize = roundUp(c.linkedit->filesize, 0x4000);
	return 0;
}

static void freeSlices(Slice *slices, uint32_t count)
{
	for (uint32_t i = 0; slices && i < count; i++)
		free(slices[i].p);
	free(slices);
}

/* A file's slices, copied; only one if it isn't universal. */
static OSStatus readSlices(const char *path, Slice **slices, uint32_t *count, bool *universal)
{
	int fd = open(path, O_RDONLY | O_CLOEXEC);
	if (fd < 0)
		return unixError();
	struct stat st;
	uint8_t *file = NULL;
	OSStatus err = 0;
	if (fstat(fd, &st) || !(file = malloc((size_t)st.st_size + 1)) || pread(fd, file, (size_t)st.st_size, 0) != st.st_size)
		err = unixError();
	close(fd);
	size_t n = (size_t)st.st_size;
	*slices = NULL;
	*count = 1;
	*universal = !err && n >= 8 && be32(file) == FAT_MAGIC;
	if (!err && (n < 4 || (!*universal && *(uint32_t *)file != MH_MAGIC_64)))
		err = errSecCSUnimplemented;   /* 32 bits, a universal file with 64-bit offsets, or not Mach-O */
	if (!err && *universal && ((*count = be32(file + 4)) == 0 || *count > (n - 8) / sizeof(struct fat_arch)))
		err = errSecCSBadMainExecutable;
	if (!err && !(*slices = calloc(*count, sizeof(Slice))))
		err = errSecErrnoBase + ENOMEM;
	for (uint32_t i = 0; !err && i < *count; i++) {
		Slice *s = &(*slices)[i];
		const uint8_t *arch = file + 8 + i * sizeof(struct fat_arch);
		size_t offset = *universal ? be32(arch + 8) : 0;
		s->n = *universal ? be32(arch + 12) : n;
		if (offset > n || s->n > n - offset || s->n < sizeof(struct mach_header_64)) {
			err = errSecCSBadMainExecutable;
			break;
		}
		if (!(s->p = malloc(s->n))) {
			err = errSecErrnoBase + ENOMEM;
			break;
		}
		memcpy(s->p, file + offset, s->n);
		s->cpu = *universal ? (cpu_type_t)be32(arch) : header(s)->cputype;
		s->subtype = *universal ? be32(arch + 4) : (uint32_t)header(s)->cpusubtype;
		s->align = *universal ? be32(arch + 16) : 0;
		if (s->align > 20)
			err = errSecCSBadMainExecutable;
	}
	free(file);
	if (err) {
		freeSlices(*slices, *count);
		*slices = NULL;
	}
	return err;
}

static bool writeAll(int fd, const void *p, size_t n, off_t at)
{
	while (n) {
		ssize_t done = pwrite(fd, p, n, at);
		if (done < 0 && errno == EINTR)
			continue;
		if (done <= 0)
			return false;
		p = (const uint8_t *)p + done;
		n -= (size_t)done;
		at += done;
	}
	return true;
}

/* Replaces the file rather than changing it: a kernel that has read the old one's signature
 * goes by the file, and wouldn't look at a new one. */
static OSStatus replaceFile(const char *path, const Slice *slices, uint32_t count, bool universal)
{
	char temporary[PATH_MAX];
	if (snprintf(temporary, sizeof(temporary), "%s.cstemp", path) >= (int)sizeof(temporary))
		return errSecErrnoBase + ENAMETOOLONG;
	int fd = open(temporary, O_RDWR | O_CREAT | O_TRUNC | O_CLOEXEC, 0755);
	if (fd < 0)
		return unixError();
	OSStatus err = 0;
	if (universal) {
		size_t headers = 8 + count * sizeof(struct fat_arch), at = headers;
		uint8_t *h = calloc(1, headers);
		put32(h, FAT_MAGIC);
		put32(h + 4, count);
		for (uint32_t i = 0; !err && i < count; i++) {
			uint8_t *arch = h + 8 + i * sizeof(struct fat_arch);
			at = roundUp(at, (size_t)1 << slices[i].align);
			if (at + slices[i].n > UINT32_MAX)
				err = errSecCSTooBig;
			put32(arch, (uint32_t)slices[i].cpu);
			put32(arch + 4, slices[i].subtype);
			put32(arch + 8, (uint32_t)at);
			put32(arch + 12, (uint32_t)slices[i].n);
			put32(arch + 16, slices[i].align);
			if (!err && !writeAll(fd, slices[i].p, slices[i].n, (off_t)at))
				err = unixError();
			at += slices[i].n;
		}
		if (!err && !writeAll(fd, h, headers, 0))
			err = unixError();
		free(h);
	} else if (!writeAll(fd, slices[0].p, slices[0].n, 0))
		err = unixError();
	if (!err) {
		int from = open(path, O_RDONLY | O_CLOEXEC);
		if (from < 0 || fcopyfile(from, fd, NULL, COPYFILE_SECURITY | COPYFILE_METADATA))
			err = unixError();
		if (from >= 0)
			close(from);
	}
	/* The copied times are the old file's. */
	if (!err && (futimens(fd, NULL) || rename(temporary, path)))
		err = unixError();
	close(fd);
	if (err)
		unlink(temporary);
	return err;
}

/* ---- Sealed resources ---- */

typedef struct {
	regex_t expression;
	unsigned weight;
	bool omit, optional, nested, exclude;
} Rule;

typedef struct {
	Rule *rules;
	size_t count;
} Rules;

static void freeRules(Rules *r)
{
	for (size_t i = 0; i < r->count; i++)
		regfree(&r->rules[i].expression);
	free(r->rules);
}

static bool flag(CFDictionaryRef d, CFStringRef key)
{
	return CFDictionaryGetValue(d, key) == kCFBooleanTrue;
}

static bool addPattern(Rules *r, const char *pattern, Rule rule)
{
	if (regcomp(&rule.expression, pattern, REG_EXTENDED | REG_NOSUB))
		return false;
	r->rules = reallocf(r->rules, (r->count + 1) * sizeof(Rule));
	r->rules[r->count++] = rule;
	return true;
}

static OSStatus readRules(CFDictionaryRef d, Rules *r)
{
	CFIndex n = CFDictionaryGetCount(d);
	const void **keys = calloc((size_t)n * 2 + 1, sizeof(void *)), **values = keys + n;
	CFDictionaryGetKeysAndValues(d, keys, values);
	OSStatus err = 0;
	for (CFIndex i = 0; !err && i < n; i++) {
		Rule rule = {.weight = 1};
		char pattern[2048];
		if (!isType(keys[i], CFStringGetTypeID()) || !CFStringGetCString(keys[i], pattern, sizeof(pattern), kCFStringEncodingUTF8))
			err = errSecCSResourceRulesInvalid;
		else if (isType(values[i], CFBooleanGetTypeID()))
			rule.omit = values[i] == kCFBooleanFalse;
		else if (isType(values[i], CFDictionaryGetTypeID())) {
			CFTypeRef weight = CFDictionaryGetValue(values[i], CFSTR("weight"));
			if (isType(weight, CFNumberGetTypeID()))
				CFNumberGetValue(weight, kCFNumberIntType, &rule.weight);
			rule.omit = flag(values[i], CFSTR("omit"));
			rule.optional = flag(values[i], CFSTR("optional"));
			rule.nested = flag(values[i], CFSTR("nested"));
		} else
			err = errSecCSResourceRulesInvalid;
		if (!err && !addPattern(r, pattern, rule))
			err = errSecCSResourceRulesInvalid;
	}
	free(keys);
	return err;
}

/* What's never sealed: the signature itself, a store receipt and the main executable. */
static void excludeSignature(Rules *r, const char *root, const char *executable)
{
	Rule rule = {.exclude = true};
	addPattern(r, "^_CodeSignature$", rule);
	addPattern(r, "^CodeResources$", rule);
	addPattern(r, "^_MASReceipt$", rule);
	size_t n = strlen(root);
	if (strncmp(executable, root, n) || executable[n] != '/')
		return;
	char pattern[PATH_MAX * 2 + 3], *out = pattern;
	*out++ = '^';
	for (const char *p = executable + n + 1; *p; p++) {
		if (strchr("\\[]{}().+*?^$|", *p))
			*out++ = '\\';
		*out++ = *p;
	}
	strcpy(out, "$");
	addPattern(r, pattern, rule);
}

/* The heaviest rule for a path; of two as heavy, the first. */
static const Rule *findRule(const Rules *r, const char *path)
{
	const Rule *best = NULL;
	for (size_t i = 0; i < r->count; i++) {
		const Rule *rule = &r->rules[i];
		if (regexec(&rule->expression, path, 0, NULL, 0))
			continue;
		if (rule->exclude)
			return rule;
		if (!best || rule->weight > best->weight)
			best = rule;
	}
	return best;
}

static CFDictionaryRef option(const char *names, unsigned weight)
{
	CFMutableDictionaryRef d = CFDictionaryCreateMutable(NULL, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
	if (strstr(names, "omit"))
		CFDictionarySetValue(d, CFSTR("omit"), kCFBooleanTrue);
	if (strstr(names, "optional"))
		CFDictionarySetValue(d, CFSTR("optional"), kCFBooleanTrue);
	if (strstr(names, "nested"))
		CFDictionarySetValue(d, CFSTR("nested"), kCFBooleanTrue);
	/* A weight is written as a real number. */
	double w = weight;
	CFNumberRef n = CFNumberCreate(NULL, kCFNumberDoubleType, &w);
	CFDictionarySetValue(d, CFSTR("weight"), n);
	CFRelease(n);
	return d;
}

/* A rule for "^" + the resources' directory + a pattern; weight 0 for a plain one. */
static void setRule(CFMutableDictionaryRef rules, const char *directory, const char *pattern, const char *options, unsigned weight)
{
	CFStringRef key = CFStringCreateWithFormat(NULL, NULL, CFSTR("^%s%s"), directory ? directory : "", pattern);
	CFTypeRef value = weight ? option(options, weight) : CFRetain(kCFBooleanTrue);
	CFDictionarySetValue(rules, key, value);
	CFRelease(key);
	CFRelease(value);
}

/* The rules Apple's codesign has for a bundle whose resources are in this directory of it ("" if
 * they're not in one of their own). */
static CFDictionaryRef copyDefaultRules(const char *resources, SecCSFlags options)
{
	CFMutableDictionaryRef d = CFDictionaryCreateMutable(NULL, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
	CFMutableDictionaryRef one = CFDictionaryCreateMutable(NULL, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
	CFDictionarySetValue(d, CFSTR("rules"), one);
	CFRelease(one);
	if ((options & kSignOpaque) && !(options & kSignV1)) {
		setRule(one, NULL, ".*", NULL, 0);
		setRule(one, NULL, "Info\\.plist$", "omit", 10);
		return d;
	}
	setRule(one, NULL, "version.plist$", NULL, 0);
	setRule(one, resources, *resources || (options & kSignV1) ? "" : ".*", NULL, 0);
	setRule(one, resources, ".*\\.lproj/", "optional", 1000);
	setRule(one, resources, ".*\\.lproj/locversion.plist$", "omit", 1100);
	if (options & kSignV1)
		return d;
	setRule(one, resources, "Base\\.lproj/", "", 1010);

	CFMutableDictionaryRef two = CFDictionaryCreateMutable(NULL, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
	CFDictionarySetValue(d, CFSTR("rules2"), two);
	CFRelease(two);
	setRule(two, NULL, ".*", NULL, 0);
	CFDictionaryRef dSYM = option("", 11);
	CFDictionarySetValue(two, CFSTR(".*\\.dSYM($|/)"), dSYM);
	CFRelease(dSYM);
	setRule(two, NULL, "(.*/)?\\.DS_Store$", "omit", 2000);
	setRule(two, NULL, "Info\\.plist$", "omit", 20);
	setRule(two, NULL, "version\\.plist$", "", 20);
	setRule(two, NULL, "embedded\\.provisionprofile$", "", 20);
	setRule(two, NULL, "PkgInfo$", "omit", 20);
	if (*resources) {
		setRule(two, NULL, "[^/]+$", "nested", 10);
		setRule(two, NULL, "(Frameworks|SharedFrameworks|PlugIns|Plug-ins|XPCServices|Helpers|MacOS|Library/(Automator|Spotlight|LoginItems))/", "nested", 10);
		setRule(two, resources, "", "", 20);
	}
	setRule(two, resources, ".*\\.lproj/", "optional", 1000);
	setRule(two, resources, "Base\\.lproj/", "", 1010);
	setRule(two, resources, ".*\\.lproj/locversion.plist$", "omit", 1100);
	return d;
}

static OSStatus sign(Signer *s, SecStaticCodeRef code, SecCSFlags flags, CFURLRef *culprit);

static CFDataRef copyHash(uint8_t type, const void *p, size_t n)
{
	size_t size;
	const EVP_MD *md = _SecCodeHashFor(type, &size);
	unsigned char out[EVP_MAX_MD_SIZE];
	return EVP_Digest(p, n, out, NULL, md, NULL) ? CFDataCreate(NULL, out, (CFIndex)size) : NULL;
}

static OSStatus hashFile(const char *path, uint32_t digests, CFMutableDictionaryRef seal)
{
	int fd = open(path, O_RDONLY | O_CLOEXEC);
	if (fd < 0)
		return unixError();
	OSStatus err = 0;
	EVP_MD_CTX *contexts[kHashCount] = {NULL};
	for (uint8_t type = 1; type < kHashCount; type++)
		if (digests & (1u << type)) {
			size_t size;
			contexts[type] = EVP_MD_CTX_new();
			EVP_DigestInit_ex(contexts[type], _SecCodeHashFor(type, &size), NULL);
		}
	uint8_t *buffer = malloc(1 << 16);
	ssize_t n;
	while ((n = read(fd, buffer, 1 << 16)) > 0)
		for (uint8_t type = 1; type < kHashCount; type++)
			if (contexts[type])
				EVP_DigestUpdate(contexts[type], buffer, (size_t)n);
	if (n < 0)
		err = unixError();
	free(buffer);
	close(fd);
	for (uint8_t type = 1; type < kHashCount; type++) {
		if (!contexts[type])
			continue;
		unsigned char out[EVP_MAX_MD_SIZE];
		size_t size;
		_SecCodeHashFor(type, &size);
		EVP_DigestFinal_ex(contexts[type], out, NULL);
		EVP_MD_CTX_free(contexts[type]);
		CFStringRef name = type == kHashSHA1 ? CFRetain(CFSTR("hash")) : CFStringCreateWithFormat(NULL, NULL, CFSTR("hash%d"), type);
		CFDataRef hash = CFDataCreate(NULL, out, (CFIndex)size);
		CFDictionarySetValue(seal, name, hash);
		CFRelease(name);
		CFRelease(hash);
	}
	return err;
}

/* Code inside the bundle is sealed by its designated requirement, so it must be signed first. */
static OSStatus sealNested(Signer *s, const char *path, CFMutableDictionaryRef seal, CFURLRef *culprit)
{
	CFURLRef url = CFURLCreateFromFileSystemRepresentation(NULL, (const UInt8 *)path, (CFIndex)strlen(path), false);
	SecStaticCodeRef code = NULL;
	SecRequirementRef requirement = NULL;
	CFStringRef text = NULL;
	CFDictionaryRef information = NULL;
	OSStatus err = SecStaticCodeCreateWithPath(url, kSecCSDefaultFlags, &code);
	if (!err && (s->options & kSignNestedCode))
		err = sign(s, code, s->options, culprit);
	if (!err)
		err = SecCodeCopyDesignatedRequirement(code, kSecCSDefaultFlags, &requirement);
	if (!err)
		err = SecRequirementCopyString(requirement, kSecCSDefaultFlags, &text);
	if (!err)
		err = SecCodeCopySigningInformation(code, kSecCSDefaultFlags, &information);
	if (!err) {
		CFDictionarySetValue(seal, CFSTR("requirement"), text);
		CFDictionarySetValue(seal, CFSTR("cdhash"), CFDictionaryGetValue(information, kSecCodeInfoUnique));
	} else if (!*culprit)
		*culprit = CFRetain(url);
	CFTypeRef refs[] = {url, code, requirement, text, information};
	for (size_t i = 0; i < sizeof(refs) / sizeof(*refs); i++)
		if (refs[i])
			CFRelease(refs[i]);
	return err;
}

/* Seals the files under a directory the rules want. Version 1 has plain files only, by their SHA-1. */
static OSStatus sealFiles(Signer *s, const char *root, const char *base, const Rules *rules, bool one, uint32_t digests, CFMutableDictionaryRef files,
    CFURLRef *culprit)
{
	char *paths[] = {(char *)root, NULL};
	FTS *fts = fts_open(paths, FTS_PHYSICAL | FTS_COMFOLLOW | FTS_NOCHDIR, NULL);
	if (!fts)
		return unixError();
	OSStatus err = 0;
	size_t skip = strlen(root);
	FTSENT *e;
	while (!err && (e = fts_read(fts))) {
		char relative[PATH_MAX + 3];
		const char *path = e->fts_path + skip;
		if (*path == '/')
			path++;
		if (strcmp(root, base)) {   /* names are relative to Contents, even of what's beside it */
			if (!strncmp(path, "Contents/", 9))
				path += 9;
			else {
				snprintf(relative, sizeof(relative), "../%s", path);
				path = relative;
			}
		}
		bool link = e->fts_info == FTS_SL, directory = e->fts_info == FTS_D;
		if (link && !strcasecmp(e->fts_name, ".DS_Store"))
			err = errSecCSDSStoreSymlink;
		if (err || !(link || directory || e->fts_info == FTS_F) || (directory && e->fts_level == 0))
			continue;
		const Rule *rule = findRule(rules, path);
		if (directory) {
			if (!rule || !(rule->nested || rule->exclude))
				continue;
			if (rule->nested && !strchr(e->fts_name, '.'))
				continue;
			fts_set(fts, e, FTS_SKIP);
			if (rule->exclude)
				continue;
		} else if (!rule || rule->omit || rule->exclude)
			continue;
		if (one && (directory || link))
			continue;
		CFMutableDictionaryRef seal = CFDictionaryCreateMutable(NULL, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
		if (link) {
			char target[PATH_MAX];
			ssize_t n = readlink(e->fts_accpath, target, sizeof(target));
			CFStringRef text = n < 0 ? NULL : CFStringCreateWithBytes(NULL, (UInt8 *)target, n, kCFStringEncodingUTF8, false);
			if (text) {
				CFDictionarySetValue(seal, CFSTR("symlink"), text);
				CFRelease(text);
			} else
				err = n < 0 ? unixError() : errSecCSBadResource;
		} else if (rule->nested && !one)
			err = sealNested(s, e->fts_path, seal, culprit);
		else
			err = hashFile(e->fts_accpath, one ? 1u << kHashSHA1 : digests, seal);
		if (!err) {
			if (rule->optional)
				CFDictionarySetValue(seal, CFSTR("optional"), kCFBooleanTrue);
			else if (one && rule->nested)
				CFDictionarySetValue(seal, CFSTR("optional"), kCFBooleanFalse);
			CFTypeRef hash = CFDictionaryGetValue(seal, CFSTR("hash"));
			CFStringRef name = CFStringCreateWithFileSystemRepresentation(NULL, path);
			CFDictionarySetValue(files, name, hash && CFDictionaryGetCount(seal) == 1 ? hash : seal);
			CFRelease(name);
		}
		CFRelease(seal);
	}
	fts_close(fts);
	return err;
}

typedef struct {
	char root[PATH_MAX], support[PATH_MAX];     /* the bundle, and its Contents or what's instead of it */
	char resources[PATH_MAX];                   /* the resources' directory in that, with a slash, or "" */
	char executable[PATH_MAX], info[PATH_MAX];  /* no Info.plist: "" */
} Layout;

static OSStatus sealOne(Signer *s, const Layout *l, CFDictionaryRef rules, bool one, uint32_t digests, CFMutableDictionaryRef into, CFURLRef *culprit)
{
	Rules r = {NULL, 0};
	CFMutableDictionaryRef files = CFDictionaryCreateMutable(NULL, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
	OSStatus err = readRules(rules, &r);
	if (!err) {
		excludeSignature(&r, l->support, l->executable);
		err = sealFiles(s, s->options & kSignBundleRoot ? l->root : l->support, l->support, &r, one, digests, files, culprit);
	}
	CFDictionarySetValue(into, one ? CFSTR("rules") : CFSTR("rules2"), rules);
	CFDictionarySetValue(into, one ? CFSTR("files") : CFSTR("files2"), files);
	CFRelease(files);
	freeRules(&r);
	return err;
}

static OSStatus copyResources(Signer *s, const Layout *l, CFDictionaryRef info, uint32_t digests, CFDataRef *out, CFURLRef *culprit)
{
	CFDictionaryRef rules = s->resourceRules ? CFRetain(s->resourceRules) : NULL;
	CFTypeRef own = info && !rules ? CFDictionaryGetValue(info, CFSTR("CFBundleResourceSpecification")) : NULL;
	if (own) {
		char path[PATH_MAX], name[PATH_MAX];
		CFDataRef data = NULL;
		if (isType(own, CFStringGetTypeID()) && CFStringGetFileSystemRepresentation(own, name, sizeof(name)) &&
		    snprintf(path, sizeof(path), "%s/%s", l->support, name) < (int)sizeof(path))
			data = _SecCodeCopyFile(path);
		CFPropertyListRef plist = data ? CFPropertyListCreateWithData(NULL, data, 0, NULL, NULL) : NULL;
		if (data)
			CFRelease(data);
		if (!isType(plist, CFDictionaryGetTypeID())) {
			if (plist)
				CFRelease(plist);
			return errSecCSResourceRulesInvalid;
		}
		rules = plist;
	}
	if (!rules)
		rules = copyDefaultRules(l->resources, s->options);
	CFDictionaryRef one = CFDictionaryGetValue(rules, CFSTR("rules")), two = CFDictionaryGetValue(rules, CFSTR("rules2"));
	if (!isType(one, CFDictionaryGetTypeID()) || (two && !isType(two, CFDictionaryGetTypeID()))) {
		CFRelease(rules);
		return errSecCSResourceRulesInvalid;
	}
	CFMutableDictionaryRef result = CFDictionaryCreateMutable(NULL, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
	OSStatus err = 0;
	if (!(s->options & kSignV1)) {
		CFMutableDictionaryRef made = NULL;
		if (!two) {   /* the old rules, and code where it usually is */
			two = made = CFDictionaryCreateMutableCopy(NULL, 0, one);
			CFMutableDictionaryRef nested = CFDictionaryCreateMutable(NULL, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
			CFNumberRef zero = CFNumberCreate(NULL, kCFNumberDoubleType, &(double){0});
			CFDictionarySetValue(nested, CFSTR("nested"), kCFBooleanTrue);
			CFDictionarySetValue(nested, CFSTR("weight"), zero);
			CFDictionarySetValue(made, CFSTR("^(Frameworks|SharedFrameworks|PlugIns|Plug-ins|XPCServices|Helpers|MacOS|Library/(Automator|Spotlight|LoginItems))/"), nested);
			CFRelease(nested);
			CFRelease(zero);
		}
		err = sealOne(s, l, two, false, digests, result, culprit);
		if (made)
			CFRelease(made);
	}
	if (!err && !(s->options & kSignNoV1))
		err = sealOne(s, l, one, true, digests, result, culprit);
	else
		CFDictionarySetValue(result, CFSTR("rules"), one);
	if (!err && !(*out = CFPropertyListCreateData(NULL, result, kCFPropertyListXMLFormat_v1_0, 0, NULL)))
		err = errSecCSInternalError;
	CFRelease(result);
	CFRelease(rules);
	return err;
}

/* ---- Entitlements ---- */

static void derHeader(CFMutableDataRef out, uint8_t tag, size_t n)
{
	uint8_t b[10] = {tag};
	int count = 1;
	if (n < 0x80)
		b[count++] = (uint8_t)n;
	else {
		int bytes = n > 0xffffff ? 4 : n > 0xffff ? 3 : n > 0xff ? 2 : 1;
		b[count++] = 0x80 | (uint8_t)bytes;
		while (bytes--)
			b[count++] = (uint8_t)(n >> (8 * bytes));
	}
	CFDataAppendBytes(out, b, count);
}

static void derWrap(CFMutableDataRef out, uint8_t tag, CFDataRef content)
{
	derHeader(out, tag, (size_t)CFDataGetLength(content));
	CFDataAppendBytes(out, CFDataGetBytePtr(content), CFDataGetLength(content));
}

static bool derString(CFMutableDataRef out, CFStringRef s)
{
	CFDataRef utf8 = CFStringCreateExternalRepresentation(NULL, s, kCFStringEncodingUTF8, 0);
	if (!utf8)
		return false;
	derWrap(out, 0x0c, utf8);
	CFRelease(utf8);
	return true;
}

static CFComparisonResult compareKeys(const void *a, const void *b, void *context)
{
	return CFStringCompare(a, b, 0);
}

static bool derValue(CFMutableDataRef out, CFTypeRef v)
{
	if (isType(v, CFBooleanGetTypeID())) {
		uint8_t b[] = {0x01, 0x01, v == kCFBooleanTrue ? 0xff : 0};
		CFDataAppendBytes(out, b, sizeof(b));
		return true;
	}
	if (isType(v, CFStringGetTypeID()))
		return derString(out, v);
	if (isType(v, CFNumberGetTypeID())) {
		int64_t n = 0;
		CFNumberGetValue(v, kCFNumberSInt64Type, &n);   /* a real number loses its fraction */
		uint8_t b[8];
		int first = 0;
		put64(b, (uint64_t)n);
		while (first < 7 && ((b[first] == 0 && b[first + 1] < 0x80) || (b[first] == 0xff && b[first + 1] >= 0x80)))
			first++;
		derHeader(out, 0x02, (size_t)(8 - first));
		CFDataAppendBytes(out, b + first, 8 - first);
		return true;
	}
	bool ok = true;
	CFMutableDataRef content = CFDataCreateMutable(NULL, 0);
	if (isType(v, CFArrayGetTypeID())) {
		for (CFIndex i = 0; ok && i < CFArrayGetCount(v); i++)
			ok = derValue(content, CFArrayGetValueAtIndex(v, i));
		derWrap(out, 0x30, content);
	} else if (isType(v, CFDictionaryGetTypeID())) {
		CFIndex n = CFDictionaryGetCount(v);
		const void **keys = calloc((size_t)n + 1, sizeof(void *));
		CFDictionaryGetKeysAndValues(v, keys, NULL);
		CFMutableArrayRef sorted = CFArrayCreateMutable(NULL, 0, NULL);
		for (CFIndex i = 0; i < n; i++)
			CFArrayAppendValue(sorted, keys[i]);
		CFArraySortValues(sorted, CFRangeMake(0, n), compareKeys, NULL);
		for (CFIndex i = 0; ok && i < n; i++) {
			CFStringRef key = CFArrayGetValueAtIndex(sorted, i);
			CFMutableDataRef pair = CFDataCreateMutable(NULL, 0);
			ok = derString(pair, key) && derValue(pair, CFDictionaryGetValue(v, key));
			derWrap(content, 0x30, pair);
			CFRelease(pair);
		}
		CFRelease(sorted);
		free(keys);
		derWrap(out, 0xb0, content);
	} else
		ok = false;
	CFRelease(content);
	return ok;
}

static CFDataRef copyBlob(uint32_t magic, CFDataRef content)
{
	CFIndex n = content ? CFDataGetLength(content) : 0;
	uint8_t h[8];
	put32(h, magic);
	put32(h + 4, (uint32_t)n + 8);
	CFMutableDataRef d = CFDataCreateMutable(NULL, 0);
	CFDataAppendBytes(d, h, 8);
	if (n)
		CFDataAppendBytes(d, CFDataGetBytePtr(content), n);
	return d;
}

/* The entitlements' other form, and what they let the main executable do. */
static OSStatus cookEntitlements(CFDataRef blob, CFDataRef *der, uint64_t *flags)
{
	static const struct {
		CFStringRef key;
		uint64_t flag;
	} known[] = {
		{CFSTR("get-task-allow"), 0x10}, {CFSTR("run-unsigned-code"), 0x10}, {CFSTR("com.apple.private.cs.debugger"), 0x20},
		{CFSTR("dynamic-codesigning"), 0x40}, {CFSTR("com.apple.private.skip-library-validation"), 0x80},
		{CFSTR("com.apple.private.amfi.can-load-cdhash"), 0x100}, {CFSTR("com.apple.private.amfi.can-execute-cdhash"), 0x200},
	};
	const uint8_t *p = CFDataGetBytePtr(blob);
	CFIndex n = CFDataGetLength(blob);
	if (n < 8 || be32(p) != 0xfade7171 || be32(p + 4) != (uint32_t)n)
		return errSecCSInvalidEntitlements;
	CFDataRef xml = CFDataCreate(NULL, p + 8, n - 8);
	CFPropertyListRef d = CFPropertyListCreateWithData(NULL, xml, 0, NULL, NULL);
	CFRelease(xml);
	CFMutableDataRef content = CFDataCreateMutable(NULL, 0), whole = CFDataCreateMutable(NULL, 0);
	CFDataAppendBytes(content, (const UInt8[]){0x02, 0x01, 0x01}, 3);
	OSStatus err = !isType(d, CFDictionaryGetTypeID()) ? -4960 /* coreFoundationUnknownErr */ : derValue(content, d) ? 0 : errSecCSInvalidEntitlements;
	if (!err) {
		derWrap(whole, 0x70, content);
		*der = copyBlob(0xfade7172, whole);
		for (size_t i = 0; i < sizeof(known) / sizeof(*known); i++)
			if (CFDictionaryGetValue(d, known[i].key) == kCFBooleanTrue)
				*flags |= known[i].flag;
	}
	CFRelease(content);
	CFRelease(whole);
	if (d)
		CFRelease(d);
	return err;
}

/* ---- Code directories ---- */

typedef struct {
	char *identifier, *team;
	uint32_t flags, digests;
	CFDataRef slots[kSlots];   /* what the special slots hash */
} Common;

typedef struct {
	uint32_t runtime;
	size_t pageSize;
	uint64_t execBase, execLimit, execFlags;
	uint32_t specials;
} PerSlice;

enum { kVersionScatter = 0x20100, kVersionTeam = 0x20200, kVersionExec = 0x20400, kVersionRuntime = 0x20500 };

static size_t directorySize(const Common *c, const PerSlice *p, uint8_t type, size_t limit, uint32_t version, uint32_t *pages)
{
	size_t digest, fixed = version >= kVersionRuntime ? 96 : version >= kVersionExec ? 88 : version >= kVersionTeam ? 52 : 48;
	_SecCodeHashFor(type, &digest);
	*pages = !limit ? 0 : p->pageSize ? (uint32_t)((limit - 1) / p->pageSize + 1) : 1;
	return fixed + strlen(c->identifier) + 1 + (*c->team ? strlen(c->team) + 1 : 0) + (*pages + p->specials) * digest;
}

static CFDataRef copyDirectory(const Signer *s, const Common *c, const PerSlice *p, uint8_t type, const uint8_t *code, size_t limit)
{
	uint32_t version = p->runtime ? kVersionRuntime : p->execLimit ? kVersionExec : *c->team ? kVersionTeam : kVersionScatter, pages;
	size_t total = directorySize(c, p, type, limit, version, &pages), digest;
	const EVP_MD *md = _SecCodeHashFor(type, &digest);
	CFMutableDataRef data = CFDataCreateMutable(NULL, (CFIndex)total);
	CFDataSetLength(data, (CFIndex)total);
	uint8_t *d = CFDataGetMutableBytePtr(data);
	size_t at = version >= kVersionRuntime ? 96 : version >= kVersionExec ? 88 : version >= kVersionTeam ? 52 : 48;
	put32(d, 0xfade0c02);
	put32(d + 4, (uint32_t)total);
	put32(d + 8, version);
	put32(d + 12, c->flags);
	put32(d + 20, (uint32_t)at);
	put32(d + 24, p->specials);
	put32(d + 28, pages);
	put32(d + 32, (uint32_t)limit);
	d[36] = (uint8_t)digest;
	d[37] = type;
	d[38] = s->platform;
	d[39] = p->pageSize ? (uint8_t)__builtin_ctzl(p->pageSize) : 0;
	strcpy((char *)d + at, c->identifier);
	at += strlen(c->identifier) + 1;
	if (*c->team) {
		put32(d + 48, (uint32_t)at);
		strcpy((char *)d + at, c->team);
		at += strlen(c->team) + 1;
	}
	if (version >= kVersionExec) {
		put64(d + 64, p->execBase);
		put64(d + 72, p->execLimit);
		put64(d + 80, p->execFlags);
	}
	if (version >= kVersionRuntime)
		put32(d + 88, p->runtime);
	uint8_t *hashes = d + at + p->specials * digest, hash[EVP_MAX_MD_SIZE];
	put32(d + 16, (uint32_t)(hashes - d));
	for (uint32_t slot = 1; slot <= p->specials; slot++)
		if (c->slots[slot]) {
			EVP_Digest(CFDataGetBytePtr(c->slots[slot]), (size_t)CFDataGetLength(c->slots[slot]), hash, NULL, md, NULL);
			memcpy(hashes - slot * digest, hash, digest);
		}
	for (uint32_t i = 0; i < pages; i++) {
		size_t start = i * p->pageSize, n = p->pageSize && limit - start > p->pageSize ? p->pageSize : limit - start;
		EVP_Digest(code + start, n, hash, NULL, md, NULL);
		memcpy(hashes + i * digest, hash, digest);
	}
	return data;
}

typedef struct {
	uint32_t slot[12];
	CFDataRef blob[12];
	uint32_t count;
} Blobs;

static CFDataRef copySuperblob(const Blobs *b)
{
	size_t total = 12 + b->count * 8;
	CFMutableDataRef d = CFDataCreateMutable(NULL, 0);
	CFDataSetLength(d, (CFIndex)total);
	for (uint32_t i = 0; i < b->count; i++) {
		uint8_t *index = CFDataGetMutableBytePtr(d) + 12 + i * 8;
		put32(index, b->slot[i]);
		put32(index + 4, (uint32_t)total);
		CFDataAppendBytes(d, CFDataGetBytePtr(b->blob[i]), CFDataGetLength(b->blob[i]));
		total += (size_t)CFDataGetLength(b->blob[i]);
	}
	uint8_t *p = CFDataGetMutableBytePtr(d);
	put32(p, 0xfade0cc0);
	put32(p + 4, (uint32_t)total);
	put32(p + 8, b->count);
	return d;
}

/* Replaces a slice by its signed copy. */
static OSStatus signSlice(const Signer *s, Common *c, Slice *slice)
{
	Commands commands;
	OSStatus err = readCommands(slice, &commands);
	if (err)
		return err;
	bool executable = header(slice)->filetype == MH_EXECUTE;
	PerSlice p = {.execFlags = executable ? 1 : 0};
	if (c->flags & kSecCodeSignatureRuntime)
		p.runtime = s->runtime ? s->runtime : commands.sdk;
	p.pageSize = s->hasPageSize ? s->pageSize : slice->cpu == CPU_TYPE_ARM64 && commands.platform != PLATFORM_TVOS ? 0x4000 : 0x1000;
	if (commands.platform && commands.text) {
		p.execBase = commands.text->fileoff;
		p.execLimit = commands.text->filesize;
	}
	CFDataRef der = NULL;
	c->slots[kSlotEntitlements] = NULL;
	if (s->entitlements && (executable || s->forceLibraryEntitlements)) {
		if ((err = cookEntitlements(s->entitlements, &der, &p.execFlags)))
			return err;
		c->slots[kSlotEntitlements] = s->entitlements;
	}
	c->slots[kSlotEntitlementsDER] = der;
	for (uint32_t slot = 1; slot < kSlots; slot++)
		if (c->slots[slot])
			p.specials = slot;

	/* How much room, going by the largest form of the directories. */
	size_t limit = commands.signature ? commands.signature->dataoff : slice->n, room = 12 + 8 + kCMSRoom;
	uint32_t pages;
	for (uint8_t type = 1; type < kHashCount; type++)
		if (c->digests & (1u << type))
			room += 8 + directorySize(c, &p, type, limit, kVersionRuntime, &pages);
	static const uint8_t embedded[] = {kSlotRequirements, kSlotEntitlements, kSlotEntitlementsDER};
	for (size_t i = 0; i < sizeof(embedded); i++)
		if (c->slots[embedded[i]])
			room += 8 + (size_t)CFDataGetLength(c->slots[embedded[i]]);
	Slice made = {0};
	err = allocate(slice, roundUp(room, 16), &made);
	if (!err && !(err = readCommands(&made, &commands)) && !commands.signature)
		err = errSecCSBadMainExecutable;   /* the commands' number and size don't agree */
	if (!err) {
		Blobs b = {.count = 1};   /* the first is the primary directory's */
		for (size_t i = 0; i < sizeof(embedded); i++)
			if (c->slots[embedded[i]]) {
				b.slot[b.count] = embedded[i];
				b.blob[b.count++] = CFRetain(c->slots[embedded[i]]);
			}
		/* SHA-1 is the primary if there is one: it's what old systems look for. Hash types are in
		 * order, so it comes first anyway. */
		uint32_t alternate = kSlotAlternateCD;
		for (uint8_t type = 1; type < kHashCount; type++) {
			if (!(c->digests & (1u << type)))
				continue;
			CFDataRef directory = copyDirectory(s, c, &p, type, made.p, commands.signature->dataoff);
			if (!b.blob[0])
				b.blob[0] = directory;
			else {
				b.slot[b.count] = alternate++;
				b.blob[b.count++] = directory;
			}
		}
		b.slot[b.count] = kSlotCMS;
		b.blob[b.count++] = copyBlob(0xfade0b01, NULL);
		CFDataRef super = copySuperblob(&b);
		if ((size_t)CFDataGetLength(super) > commands.signature->datasize)
			err = errSecCSCMSTooLarge;
		else
			memcpy(made.p + commands.signature->dataoff, CFDataGetBytePtr(super), (size_t)CFDataGetLength(super));
		CFRelease(super);
		for (uint32_t i = 0; i < b.count; i++)
			CFRelease(b.blob[i]);
	}
	if (der)
		CFRelease(der);
	if (err) {
		free(made.p);
		return err;
	}
	free(slice->p);
	*slice = made;
	return 0;
}

/* ---- What's signed ---- */

/* Of a framework with versions, only the current one is signed. */
static OSStatus findLayout(SecStaticCodeRef code, Layout *l, bool *bundle)
{
	CFURLRef bundleURL, executable;
	_SecStaticCodeGetURLs(code, &bundleURL, &executable);
	char path[PATH_MAX];
	memset(l, 0, sizeof(*l));
	*bundle = bundleURL != NULL;
	if (!pathOf(executable, path) || !realpath(path, l->executable))
		return errSecCSStaticCodeNotFound;
	if (!bundleURL)
		return 0;
	CFBundleRef b = CFBundleCreate(NULL, bundleURL);
	if (!b)
		return errSecCSBadBundleFormat;
	OSStatus err = 0;
	CFURLRef support = CFBundleCopySupportFilesDirectoryURL(b), resources = CFBundleCopyResourcesDirectoryURL(b);
	char directory[PATH_MAX];
	if (!pathOf(bundleURL, path) || !realpath(path, l->root) || !pathOf(support, path) || !realpath(path, l->support))
		err = errSecCSBadBundleFormat;
	else if (!strcmp(l->root, l->support) && snprintf(path, sizeof(path), "%s/Versions/Current", l->root) < (int)sizeof(path) && realpath(path, directory)) {
		strcpy(l->root, directory);
		strcpy(l->support, directory);
	}
	size_t n = strlen(l->support);
	if (!err && pathOf(resources, path)) {
		/* It needn't exist. */
		if (!realpath(path, directory))
			snprintf(directory, sizeof(directory), "%s/Resources", l->support);
		if (strncmp(directory, l->support, n) || (directory[n] && directory[n] != '/'))
			err = errSecCSBadBundleFormat;
		else if (directory[n])
			snprintf(l->resources, sizeof(l->resources), "%s/", directory + n + 1);
	}
	static const char *const places[] = {"%s/Info.plist", "%s/Resources/Info.plist"};
	for (size_t i = 0; !err && i < 2; i++)
		if (snprintf(l->info, sizeof(l->info), places[i], l->support) >= (int)sizeof(l->info) || access(l->info, F_OK))
			*l->info = 0;
		else
			break;
	if (support)
		CFRelease(support);
	if (resources)
		CFRelease(resources);
	CFRelease(b);
	return err;
}

/* An Info.plist in the executable itself. */
static CFDataRef copyEmbeddedInfo(const Slice *slice)
{
	Commands c;
	if (readCommands(slice, &c) || !c.text)
		return NULL;
	const struct section_64 *section = (void *)(c.text + 1);
	for (uint32_t i = 0; i < c.text->nsects; i++, section++)
		if (!strncmp(section->sectname, "__info_plist", 16) && section->offset <= slice->n && section->size <= slice->n - section->offset)
			return CFDataCreate(NULL, slice->p + section->offset, (CFIndex)section->size);
	return NULL;
}

/* A name without its directory, its extension, and version numbers after the first. */
static void canonicalName(const char *path, char name[PATH_MAX])
{
	const char *slash = strrchr(path, '/');
	strlcpy(name, slash ? slash + 1 : path, PATH_MAX);
	char *dot = strrchr(name, '.');
	if (dot && !strchr("0123456789", dot[1]))
		*dot = 0;
	static const char digits[] = "0123456789.";
	if (!*name || strchr(digits, *name))
		return;
	char *p = name + strlen(name) - 1;
	while (strchr(digits, *p))
		p--;
	p++;
	if (*p == '.')
		p++;
	p[strspn(p, "0123456789")] = 0;
}

static char *copyCString(CFStringRef s)
{
	CFIndex size = CFStringGetMaximumSizeForEncoding(CFStringGetLength(s), kCFStringEncodingUTF8) + 1;
	char *out = calloc(1, (size_t)size);
	CFStringGetCString(s, out, size, kCFStringEncodingUTF8);
	return out;
}

static OSStatus chooseIdentifier(const Signer *s, const Layout *l, bool bundle, CFDictionaryRef info, const Slice *slice, char **out)
{
	if (s->identifier && CFStringGetLength(s->identifier)) {
		*out = copyCString(s->identifier);
		return 0;
	}
	CFTypeRef named = info ? CFDictionaryGetValue(info, kCFBundleIdentifierKey) : NULL;
	if (!named && bundle && info)
		named = CFDictionaryGetValue(info, kCFBundleNameKey);
	if (named && !isType(named, CFStringGetTypeID()))
		return errSecCSBadDictionaryFormat;
	char *identifier;
	if (named)
		identifier = copyCString(named);
	else {
		identifier = calloc(1, PATH_MAX);
		canonicalName(bundle ? l->root : l->executable, identifier);
	}
	if (!strchr(identifier, '.') && s->prefix) {
		char *prefix = copyCString(s->prefix), *joined = NULL;
		asprintf(&joined, "%s%s", prefix, identifier);
		free(prefix);
		free(identifier);
		identifier = joined;
	}
	if (!strchr(identifier, '.') && !named) {
		/* Otherwise every "a.out" would be the same program: add what tells this one apart. */
		Commands c;
		OSStatus err = readCommands(slice, &c);
		if (err) {
			free(identifier);
			return err;
		}
		uint8_t unique[20] = "UUID";
		if (c.uuid)
			memcpy(unique + 4, c.uuid->uuid, 16);
		else {
			CFMutableDataRef d = CFDataCreateMutable(NULL, 0);
			CFDataAppendBytes(d, slice->p, sizeof(struct mach_header));
			CFDataAppendBytes(d, slice->p + sizeof(struct mach_header_64), header(slice)->sizeofcmds);
			CFDataRef hash = copyHash(kHashSHA1, CFDataGetBytePtr(d), (size_t)CFDataGetLength(d));
			memcpy(unique, CFDataGetBytePtr(hash), 20);
			CFRelease(hash);
			CFRelease(d);
		}
		char hex[41], *joined = NULL;
		for (int i = 0; i < 20; i++)
			snprintf(hex + 2 * i, 3, "%02x", unique[i]);
		asprintf(&joined, "%s-%s", identifier, hex);
		free(identifier);
		identifier = joined;
	}
	*out = identifier;
	return 0;
}

/* The flags an Info.plist asks for: a number, or names. */
static OSStatus infoFlags(CFTypeRef value, uint32_t *flags)
{
	static const struct {
		CFStringRef name;
		uint32_t flag;
	} names[] = {
		{CFSTR("host"), 0x1}, {CFSTR("hard"), 0x100}, {CFSTR("kill"), 0x200}, {CFSTR("expires"), 0x400},
		{CFSTR("restrict"), 0x800}, {CFSTR("enforcement"), 0x1000}, {CFSTR("library-validation"), 0x2000}, {CFSTR("runtime"), 0x10000},
		{CFSTR("linker-signed"), 0x20000},
	};
	if (isType(value, CFNumberGetTypeID()))
		return CFNumberGetValue(value, kCFNumberSInt32Type, flags) ? 0 : errSecCSBadDictionaryFormat;
	if (!isType(value, CFStringGetTypeID()))
		return errSecCSBadDictionaryFormat;
	CFArrayRef words = CFStringCreateArrayBySeparatingStrings(NULL, value, CFSTR(","));
	OSStatus err = 0;
	for (CFIndex i = 0; !err && i < CFArrayGetCount(words); i++) {
		size_t j = 0, count = sizeof(names) / sizeof(*names);
		while (j < count && !CFEqual(names[j].name, CFArrayGetValueAtIndex(words, i)))
			j++;
		if (j == count)
			err = errSecCSInvalidFlags;
		else
			*flags |= names[j].flag;
	}
	CFRelease(words);
	return err;
}

/* SHA-1 as well, for code that systems from before SHA-256 signatures can run. */
static uint32_t defaultDigests(const Slice *slices, uint32_t count)
{
	for (uint32_t i = 0; i < count; i++) {
		Commands c;
		uint32_t limit = 0;
		if (readCommands(&slices[i], &c))
			continue;
		switch (c.platform) {
		case PLATFORM_MACOS: limit = 0x0a0b04; break;
		case PLATFORM_IOS: case PLATFORM_TVOS: limit = 0x0b0000; break;
		case PLATFORM_WATCHOS: limit = 0x0c0000; break;
		}
		if (c.minimum < limit)
			return 1u << kHashSHA1 | 1u << kHashSHA256;
	}
	return 1u << kHashSHA256;
}

/* Writes CodeResources (NULL: there's none), and removes what an earlier signature left beside it. */
static OSStatus writeMeta(const Layout *l, CFDataRef resources)
{
	char directory[PATH_MAX], path[PATH_MAX];
	snprintf(directory, sizeof(directory), "%s/_CodeSignature", l->support);
	if (resources) {
		if (mkdir(directory, 0755) == 0)
			copyfile(l->root, directory, NULL, COPYFILE_SECURITY);
		else if (errno != EEXIST)
			return unixError();
		snprintf(path, sizeof(path), "%s/CodeResources", directory);
		int fd = open(path, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0644);
		if (fd < 0)
			return unixError();
		bool ok = writeAll(fd, CFDataGetBytePtr(resources), (size_t)CFDataGetLength(resources), 0);
		OSStatus err = ok ? 0 : unixError();
		close(fd);
		return err;
	}
	return 0;
}

static OSStatus purgeMeta(const Layout *l, bool keepResources)
{
	char path[PATH_MAX];
	snprintf(path, sizeof(path), "%s/_CodeSignature", l->support);
	DIR *d = opendir(path);
	if (!d)
		return 0;
	OSStatus err = 0;
	struct dirent *e;
	while (!err && (e = readdir(d))) {
		if (!strcmp(e->d_name, ".") || !strcmp(e->d_name, ".."))
			continue;
		struct stat st;
		if (fstatat(dirfd(d), e->d_name, &st, AT_SYMLINK_NOFOLLOW) || !S_ISREG(st.st_mode))
			err = errSecCSUnsealedAppRoot;
		else if ((!keepResources || strcmp(e->d_name, "CodeResources")) && unlinkat(dirfd(d), e->d_name, 0))
			err = unixError();
	}
	closedir(d);
	return err;
}

static OSStatus sign(Signer *s, SecStaticCodeRef code, SecCSFlags flags, CFURLRef *culprit)
{
	Layout *l = malloc(sizeof(*l));
	Slice *slices = NULL;
	uint32_t count = 0;
	bool bundle = false, universal = false, removing = s->options & kRemoveSignature;
	Common c = {0};
	CFDataRef infoData = NULL, resources = NULL, none = NULL;
	CFPropertyListRef info = NULL;
	OSStatus err = 0;

	if (flags & kPreserveSignature) {
		uint32_t old = 0;
		CFDictionaryRef d = NULL;
		SecCodeCopySigningInformation(code, kSecCSDefaultFlags, &d);
		CFTypeRef number = d ? CFDictionaryGetValue(d, kSecCodeInfoFlags) : NULL;
		if (number)
			CFNumberGetValue(number, kCFNumberSInt32Type, &old);
		bool keep = number && !(old & kSecCodeSignatureLinkerSigned);
		if (d)
			CFRelease(d);
		if (keep)
			goto out;
	}
	if ((err = findLayout(code, l, &bundle)) || (err = readSlices(l->executable, &slices, &count, &universal)))
		goto out;
	if (removing) {
		for (uint32_t i = 0; !err && i < count; i++) {
			Slice made;
			if (!(err = allocate(&slices[i], 0, &made))) {
				free(slices[i].p);
				slices[i] = made;
			}
		}
		if (!err && !(err = replaceFile(l->executable, slices, count, universal)) && bundle)
			err = purgeMeta(l, false);
		goto out;
	}

	infoData = !bundle ? copyEmbeddedInfo(&slices[0]) : *l->info ? _SecCodeCopyFile(l->info) : NULL;
	info = infoData ? CFPropertyListCreateWithData(NULL, infoData, 0, NULL, NULL) : NULL;
	if (infoData && !isType(info, CFDictionaryGetTypeID())) {
		err = errSecCSBadDictionaryFormat;
		goto out;
	}
	c.slots[kSlotInfo] = infoData;
	if ((err = chooseIdentifier(s, l, bundle, info, &slices[0], &c.identifier)))
		goto out;
	c.team = s->team ? copyCString(s->team) : calloc(1, 1);
	c.flags = s->flags;
	CFTypeRef wanted = info && !s->hasFlags ? CFDictionaryGetValue(info, CFSTR("CSFlags")) : NULL;
	if (wanted && (err = infoFlags(wanted, &c.flags)))
		goto out;
	if (!s->omitAdhoc)
		c.flags |= kSecCodeSignatureAdhoc;
	c.digests = s->digests ? s->digests : defaultDigests(slices, count);

	/* With no requirements, a set of none. */
	uint8_t empty[12];
	put32(empty, 0xfade0c01);
	put32(empty + 4, sizeof(empty));
	put32(empty + 8, 0);
	none = CFDataCreate(NULL, empty, sizeof(empty));
	c.slots[kSlotRequirements] = s->requirements ? s->requirements : none;
	if (s->requirements && (CFDataGetLength(s->requirements) < 12 || be32(CFDataGetBytePtr(s->requirements)) != 0xfade0c01 ||
	    be32(CFDataGetBytePtr(s->requirements) + 4) != (uint32_t)CFDataGetLength(s->requirements))) {
		err = errSecCSReqInvalid;
		goto out;
	}
	if (bundle && (err = copyResources(s, l, info, c.digests, &resources, culprit)))
		goto out;
	c.slots[kSlotResources] = resources;
	for (uint32_t i = 0; !err && i < count; i++)
		err = signSlice(s, &c, &slices[i]);
	if (err || s->dryRun)
		goto out;
	if (bundle && (err = writeMeta(l, resources)))
		goto out;
	if (!(err = replaceFile(l->executable, slices, count, universal)) && bundle)
		err = purgeMeta(l, true);
out:
	if (!err && !s->dryRun)
		err = _SecStaticCodeReload(code);
	freeSlices(slices, count);
	free(c.identifier);
	free(c.team);
	free(l);
	CFTypeRef refs[] = {infoData, info, resources, none};
	for (size_t i = 0; i < sizeof(refs) / sizeof(*refs); i++)
		if (refs[i])
			CFRelease(refs[i]);
	return err;
}

OSStatus SecCodeSignerAddSignature(SecCodeSignerRef signer, SecStaticCodeRef code, SecCSFlags flags)
{
	return SecCodeSignerAddSignatureWithErrors(signer, code, flags, NULL);
}

OSStatus SecCodeSignerAddSignatureWithErrors(SecCodeSignerRef signer, SecStaticCodeRef code, SecCSFlags flags, CFErrorRef *errors)
{
	CFURLRef culprit = NULL;
	OSStatus err;
	if (flags & ~kSecCSReportProgress)
		err = errSecCSInvalidFlags;
	else if (!isType(signer, SecCodeSignerGetTypeID()) || !isType(code, SecStaticCodeGetTypeID()))
		err = errSecCSInvalidObjectRef;
	else
		err = sign((Signer *)signer, code, flags, &culprit);
	if (errors && err) {
		CFMutableDictionaryRef user = CFDictionaryCreateMutable(NULL, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
		if (culprit)
			CFDictionarySetValue(user, kSecCFErrorPath, culprit);
		*errors = CFErrorCreate(NULL, kCFErrorDomainOSStatus, err, user);
		CFRelease(user);
	}
	if (culprit)
		CFRelease(culprit);
	return err;
}
