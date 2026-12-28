/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* Classic utility calls whose behavior still has a clear macOS equivalent. */
#include "CarbonCore_Finch.h"
#include <CoreFoundation/CFLocale.h>
#include <CoreFoundation/CFTimeZone.h>
#include <CarbonCore/MachineExceptions.h>
#include <limits.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

Boolean
IsMetric(void)
{
    /* The modern Carbon API has no classic numeric-format resource to read. */
    return false;
}

void
ReadLocation(MachineLocation *location)
{
    if (!location)
        return;
    memset(location, 0, sizeof *location);
    CFTimeZoneRef zone = CFTimeZoneCopyDefault();
    if (!zone)
        return;
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    SInt32 offset = (SInt32)CFTimeZoneGetSecondsFromGMT(zone, now);
    Boolean daylight = CFTimeZoneIsDaylightSavingTime(zone, now);
    CFRelease(zone);
    /* (a long: the sign goes on above the daylight byte) */
    location->u.gmtDelta = offset;
    location->u.dls.Delta = (SInt8)(daylight ? 0x80 : 0);
}

UInt32
TaskLevel(void)
{
    /* macOS has no interrupt task levels; the Carbon API specifies zero. */
    return 0;
}

long
Munger(Handle handle, long offset, const void *findBytes, long findLength,
       const void *replaceBytes, long replaceLength)
{
    if (!handle || !*handle || offset < 0 || findLength < 0 || replaceLength < 0 ||
        (findLength && !findBytes) || (replaceLength && !replaceBytes))
        return -1;
    Size oldSize = GetHandleSize(handle);
    if (oldSize < 0 || offset > oldSize || (Size)findLength > oldSize - offset)
        return -1;

    UInt8 *bytes = (UInt8 *)*handle;
    Size found = -1;
    if (!findLength) {
        found = (Size)offset;
    } else {
        for (Size index = (Size)offset; index <= oldSize - findLength; index++) {
            if (memcmp(bytes + index, findBytes, (size_t)findLength) == 0) {
                found = index;
                break;
            }
        }
    }
    if (found < 0 || (Size)replaceLength > LONG_MAX - oldSize + findLength)
        return -1;

    Size newSize = oldSize - (Size)findLength + (Size)replaceLength;
    UInt8 *result = newSize ? malloc((size_t)newSize) : NULL;
    if (newSize && !result)
        return -1;
    if (found)
        memcpy(result, bytes, (size_t)found);
    if (replaceLength)
        memcpy(result + found, replaceBytes, (size_t)replaceLength);
    Size suffixStart = found + findLength;
    Size suffixLength = oldSize - suffixStart;
    if (suffixLength)
        memcpy(result + found + replaceLength, bytes + suffixStart, (size_t)suffixLength);

    SetHandleSize(handle, newSize);
    if (MemError() != noErr) {
        free(result);
        return -1;
    }
    bytes = (UInt8 *)*handle;
    if (newSize)
        memcpy(bytes, result, (size_t)newSize);
    free(result);
    return (long)found + 1;
}

static pthread_mutex_t queue_lock = PTHREAD_MUTEX_INITIALIZER;

void
Enqueue(QElemPtr element, QHdrPtr header)
{
    pthread_mutex_lock(&queue_lock);
    element->qLink = NULL;
    if (header->qTail)
        header->qTail->qLink = element;
    else
        header->qHead = element;
    header->qTail = element;
    pthread_mutex_unlock(&queue_lock);
}

OSErr
Dequeue(QElemPtr element, QHdrPtr header)
{
    pthread_mutex_lock(&queue_lock);
    volatile QElemPtr *link = &header->qHead;
    QElemPtr before = NULL;
    while (*link && *link != element) {
        before = *link;
        link = (volatile QElemPtr *)&before->qLink;
    }
    OSErr error = *link ? noErr : qErr;
    if (!error) {
        *link = element->qLink;
        if (header->qTail == element)
            header->qTail = before;
    }
    pthread_mutex_unlock(&queue_lock);
    return error;
}

void numtostring(long number, char *string) { sprintf(string, "%ld", number); }

/* Low memory: nothing reads it but these. They start as on macOS. */
static SInt16 application_font = 3, boot_drive = -100, system_font_size = 13, system_map = -1;
static UInt8 temporary_load = 0xff;
static UInt8 international[256];
static Ptr international_at = (Ptr)international;
SInt16 LMGetApFontID(void) { return application_font; }
void LMSetApFontID(SInt16 value) { application_font = value; }
SInt16 LMGetBootDrive(void) { return boot_drive; }
void LMSetBootDrive(SInt16 value) { boot_drive = value; }
static SInt16 system_font = 0;
SInt16 LMGetSysFontFam(void) { return system_font; }
void LMSetSysFontFam(SInt16 value) { system_font = value; }
SInt16 LMGetSysFontSize(void) { return system_font_size; }
void LMSetSysFontSize(SInt16 value) { system_font_size = value; }
SInt16 LMGetSysMap(void) { return system_map; }
void LMSetSysMap(SInt16 value) { system_map = value; }
UInt8 LMGetTmpResLoad(void) { return temporary_load; }
void LMSetTmpResLoad(UInt8 value) { temporary_load = value; }
Ptr LMGetIntlSpec(void) { return international_at; }
void LMSetIntlSpec(Ptr value) { international_at = value; }

/* The Script Manager's variables, by selectors that are even. They are kept, and change nothing here. */
enum { smVersion = 0, smMunged = 2, smEnabled = 4, smIntlForce = 10, smGenFlags = 30, smDoubleByte = 36, smKeyDisableState = 42 }; /* (the header hides them from 64-bit code) */
static long script_variables[smRegionCode / 2 + 1] = {
    [smVersion / 2] = 0x1000,
    [smEnabled / 2] = 7,
    [smIntlForce / 2] = 0xff,
    [smDoubleByte / 2] = 0xff,
};

long
GetScriptManagerVariable(short selector)
{
    if (selector == smKeyDisableState)
        return 0xff;
    if (selector < 0 || selector > smRegionCode || selector % 2)
        return 0;
    if (selector == smRegionCode && !script_variables[selector / 2]) {
        CFLocaleRef locale = CFLocaleCopyCurrent();
        char name[64] = "";
        LangCode language;
        RegionCode region = verUS;
        if (CFStringGetCString(CFLocaleGetIdentifier(locale), name, sizeof name, kCFStringEncodingUTF8))
            LocaleStringToLangAndRegionCodes(name, &language, &region);
        CFRelease(locale);
        return region;
    }
    return script_variables[selector / 2];
}

OSErr
SetScriptManagerVariable(short selector, long value)
{
    if (selector < 0 || selector > smRegionCode || selector % 2)
        return smBadVerb;
    if (selector != smGenFlags)
        script_variables[selector / 2] = value;
    if (selector != smMunged)
        script_variables[smMunged / 2]++;
    return noErr;
}

/* Exceptions are the kernel's and signals' business: macOS installs nothing either. */
ExceptionHandlerTPP
InstallExceptionHandler(ExceptionHandlerTPP handler)
{
    (void)handler;
    return NULL;
}
