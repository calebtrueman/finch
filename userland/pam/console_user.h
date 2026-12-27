/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* Who is at the console, in SystemConfiguration's dynamic store: a login's session makes its
 * user that (pam_console at the text console, loginwindow on a display), and NULL nobody. */
#ifndef FINCH_CONSOLE_USER_H
#define FINCH_CONSOLE_USER_H

#include <CoreFoundation/CoreFoundation.h>
#include <SystemConfiguration/SystemConfiguration.h>
#include <bsm/audit.h>
#include <pwd.h>
#include <unistd.h>

/* (SCDynamicStoreCopySpecific.h; SPI, as loginwindow uses it) */
extern const CFStringRef kSCConsoleSessionUserName;
extern const CFStringRef kSCConsoleSessionUID;
extern const CFStringRef kSCConsoleSessionConsoleSet;
extern const CFStringRef kSCConsoleSessionOnConsole;
extern const CFStringRef kSCConsoleSessionLoginDone;
extern const CFStringRef kSCConsoleSessionID;
Boolean SCDynamicStoreSetConsoleInformation(SCDynamicStoreRef store, const char *user, uid_t uid, gid_t gid,
    CFArrayRef sessions);

static inline void console_user_set(const struct passwd *pw)
{
	SCDynamicStoreRef store = SCDynamicStoreCreate(NULL, CFSTR("console user"), NULL, NULL);
	if (store == NULL)
		return;
	if (pw == NULL) {
		SCDynamicStoreSetConsoleInformation(store, NULL, 0, 0, NULL);
		CFRelease(store);
		return;
	}
	CFMutableDictionaryRef session = CFDictionaryCreateMutable(NULL, 0, &kCFTypeDictionaryKeyCallBacks,
	    &kCFTypeDictionaryValueCallBacks);
	CFStringRef name = CFStringCreateWithCString(NULL, pw->pw_name, kCFStringEncodingUTF8);
	int uid = (int)pw->pw_uid, zero = 0;
	CFNumberRef uidNumber = CFNumberCreate(NULL, kCFNumberIntType, &uid);
	CFNumberRef consoleSet = CFNumberCreate(NULL, kCFNumberIntType, &zero);
	auditinfo_addr_t audit;
	int asid = getaudit_addr(&audit, sizeof(audit)) == 0 ? (int)audit.ai_asid : 0;
	CFNumberRef sessionID = CFNumberCreate(NULL, kCFNumberIntType, &asid);
	CFDictionarySetValue(session, kSCConsoleSessionUserName, name);
	CFDictionarySetValue(session, kSCConsoleSessionUID, uidNumber);
	CFDictionarySetValue(session, kSCConsoleSessionConsoleSet, consoleSet);
	CFDictionarySetValue(session, kSCConsoleSessionOnConsole, kCFBooleanTrue);
	CFDictionarySetValue(session, kSCConsoleSessionLoginDone, kCFBooleanTrue);
	CFDictionarySetValue(session, kSCConsoleSessionID, sessionID);
	CFArrayRef sessions = CFArrayCreate(NULL, (const void **)&session, 1, &kCFTypeArrayCallBacks);
	SCDynamicStoreSetConsoleInformation(store, pw->pw_name, pw->pw_uid, pw->pw_gid, sessions);
	CFRelease(sessions);
	CFRelease(session);
	CFRelease(name);
	CFRelease(uidNumber);
	CFRelease(consoleSet);
	CFRelease(sessionID);
	CFRelease(store);
}

#endif
