/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* The system's proxy settings for one test: what the test says, in its own process, so that nobody's
   settings are read or changed. A library, as dyld takes no notice of what a program interposes. */
#include <SystemConfiguration/SystemConfiguration.h>

static CFDictionaryRef given;

void test_system_proxies(CFDictionaryRef settings)
{
	CFDictionaryRef old = given;
	given = settings ? CFRetain(settings) : NULL;
	if (old)
		CFRelease(old);
}

static CFDictionaryRef
copyProxies(SCDynamicStoreRef store)
{
	(void)store;
	return given ? CFRetain(given) : NULL;
}

__attribute__((used, section("__DATA,__interpose"))) static struct { const void *ours, *theirs; } interposed = {
	(const void *)copyProxies, (const void *)SCDynamicStoreCopyProxies
};
