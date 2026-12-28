/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * finch-keylayouts-test: every keyboard layout Finch has, compared with Apple's of the same name through
 * UCKeyTranslate: each key with each set of modifiers, going down, repeating and going up; and after each
 * dead key. A line for each layer, so runs against Apple's Carbon and Finch's can be diffed. It only
 * reads: no input source is enabled or selected. TIS's properties of each are compared too.
 */
#include <Carbon/Carbon.h>
#include <dlfcn.h>
#include <stdio.h>
#include <string.h>

static const char *const kLayouts[] = {"US", "British", "French", "German", "Spanish-ISO", "Italian-Pro", "Swedish-Pro", "Dvorak"};
enum { kKeyboard = 40 };

static uint64_t
mix(uint64_t h, uint64_t v)
{
    for (int i = 0; i < 4; i++, v >>= 8)
        h = (h ^ (v & 0xff)) * 0x100000001b3ull;
    return h;
}

static void
show(CFTypeRef v)
{
    char s[256] = "-";
    if (v && CFGetTypeID(v) == CFStringGetTypeID())
        CFStringGetCString(v, s, sizeof s, kCFStringEncodingUTF8);
    else if (v && CFGetTypeID(v) == CFBooleanGetTypeID())
        strlcpy(s, CFBooleanGetValue(v) ? "yes" : "no", sizeof s);
    printf(" %s", s);
}

int
main(void)
{
    Dl_info info;
    dladdr((void *)TISCreateInputSourceList, &info);
    printf("HIToolbox: %s\n", info.dli_fname);
    for (size_t l = 0; l < sizeof kLayouts / sizeof *kLayouts; l++) {
        char name[128];
        snprintf(name, sizeof name, "com.apple.keylayout.%s", kLayouts[l]);
        CFStringRef identifier = CFStringCreateWithCString(NULL, name, kCFStringEncodingUTF8);
        CFDictionaryRef wanted = CFDictionaryCreate(NULL, (const void **)&kTISPropertyInputSourceID, (const void **)&identifier, 1,
                                                    &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
        CFArrayRef found = TISCreateInputSourceList(wanted, true);
        printf("%s: %ld\n", name, found ? CFArrayGetCount(found) : 0);
        if (!found)
            continue;
        TISInputSourceRef source = (TISInputSourceRef)CFArrayGetValueAtIndex(found, 0);
        const CFStringRef properties[] = {kTISPropertyInputSourceID, kTISPropertyLocalizedName, kTISPropertyInputSourceCategory, kTISPropertyInputSourceType,
                                          kTISPropertyInputSourceIsASCIICapable, kTISPropertyInputSourceIsEnableCapable,
                                          kTISPropertyInputSourceIsSelectCapable, kTISPropertyBundleID, kTISPropertyInputModeID};
        for (size_t p = 0; p < sizeof properties / sizeof *properties; p++)
            show(TISGetInputSourceProperty(source, properties[p]));
        CFArrayRef languages = TISGetInputSourceProperty(source, kTISPropertyInputSourceLanguages);
        show(languages && CFArrayGetCount(languages) ? CFArrayGetValueAtIndex(languages, 0) : NULL);
        printf("\n");
        CFDataRef data = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData);
        const UCKeyboardLayout *layout = (const UCKeyboardLayout *)CFDataGetBytePtr(data);

        UInt32 states[64] = {0};
        int nstates = 1;
        for (int mods = 0; mods < 256; mods++) {
            uint64_t all = 0xcbf29ce484222325ull;
            char typed[600] = "";
            size_t at = 0;
            for (UInt16 key = 0; key < 128; key++)
                for (UInt16 action = kUCKeyActionDown; action <= kUCKeyActionDisplay; action++) {
                    UInt32 dead = 0;
                    UniCharCount n = 0;
                    UniChar out[8];
                    OSStatus e = UCKeyTranslate(layout, key, action, (UInt32)mods, kKeyboard, 0, &dead, 8, &n, out);
                    all = mix(mix(mix(all, (uint64_t)(uint32_t)e), n), dead);
                    for (UniCharCount i = 0; i < n; i++)
                        all = mix(all, out[i]);
                    if (action != kUCKeyActionDown)
                        continue;
                    if (key < 51 && at < sizeof typed - 8)
                        at += (size_t)snprintf(typed + at, sizeof typed - at, dead ? " *%u" : n ? " %x" : " -", dead ? (unsigned)dead : n ? out[0] : 0);
                    int s = 0;
                    while (s < nstates && states[s] != dead)
                        s++;
                    if (s == nstates && nstates < 64)
                        states[nstates++] = dead;
                }
            /* (the layers people type in are written out) */
            printf("%02x %016llx%s\n", mods, all, !(mods & ~0x0f) ? typed : "");
        }
        for (int s = 1; s < nstates; s++) {
            printf("after dead key %u:", (unsigned)states[s]);
            for (int mods = 0; mods < 256; mods++) {
                uint64_t all = 0xcbf29ce484222325ull;
                for (UInt16 key = 0; key < 128; key++) {
                    /* Apple's U.S. layout alone leaves an acute accent and Caps Lock's J uncombined, by itself in all its layouts */
                    if (!l && key == kVK_ANSI_J && (mods & 0x04))
                        continue;
                    for (UInt16 action = kUCKeyActionDown; action <= kUCKeyActionDisplay; action++)
                        for (OptionBits options = 0; options <= kUCKeyTranslateNoDeadKeysMask; options++) {
                            UInt32 dead = states[s];
                            UniCharCount n = 0;
                            UniChar out[8];
                            UCKeyTranslate(layout, key, action, (UInt32)mods, kKeyboard, options, &dead, 8, &n, out);
                            all = mix(mix(all, n), dead);
                            for (UniCharCount i = 0; i < n; i++)
                                all = mix(all, out[i]);
                        }
                }
                printf("%s%08llx", mods % 16 ? " " : "\n  ", all & 0xffffffff);
            }
            printf("\n");
        }
        CFRelease(found);
        CFRelease(wanted);
        CFRelease(identifier);
    }
    return 0;
}
