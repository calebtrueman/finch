/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * NTLM's three messages, from Microsoft's published protocol (MS-NLMP): the client says hello,
 * the server sends a challenge, and the client proves it knows the password. The flags, the empty
 * domain and the fixed workstation name are what macOS sends (urlsession-ntlm-test), so a server
 * doesn't learn this Mac's name. Always NTLMv2, where macOS falls back to the weaker first
 * version for a server that says nothing of itself. No signing or sealing: HTTP uses neither.
 */
#import "NSURLSessionNTLM_Finch.h"
#include <openssl/evp.h>
#include <openssl/hmac.h>
#include <openssl/md4.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

enum {
    NTLM_UNICODE = 0x1,
    NTLM_OEM = 0x2,
    NTLM_REQUEST_TARGET = 0x4,
    NTLM_NTLM = 0x200,
    NTLM_ALWAYS_SIGN = 0x8000,
    NTLM_EXTENDED_SECURITY = 0x80000,
    NTLM_TARGET_INFO = 0x800000,
};

static void put16(uint8_t *p, uint32_t v) { p[0] = (uint8_t)v, p[1] = (uint8_t)(v >> 8); }
static void put32(uint8_t *p, uint32_t v) { put16(p, v), put16(p + 2, v >> 16); }
static uint32_t get16(const uint8_t *p) { return p[0] | (uint32_t)p[1] << 8; }
static uint32_t get32(const uint8_t *p) { return get16(p) | get16(p + 2) << 16; }

NSString *
ntlm_hello(void)
{
    uint8_t m[32] = "NTLMSSP";
    m[8] = 1;
    put32(m + 12, NTLM_UNICODE | NTLM_OEM | NTLM_REQUEST_TARGET | NTLM_NTLM | NTLM_ALWAYS_SIGN | NTLM_EXTENDED_SECURITY);
    put32(m + 20, sizeof m); /* (no domain, no workstation) */
    put32(m + 28, sizeof m);
    return [@"NTLM " stringByAppendingString:[[NSData dataWithBytes:m length:sizeof m] base64EncodedStringWithOptions:0]];
}

static void
hmac_md5(const void *key, NSData *a, NSData *b, uint8_t out[16])
{
    NSMutableData *all = [[a mutableCopy] autorelease];
    [all appendData:b];
    unsigned int n = 16;
    HMAC(EVP_md5(), key, 16, [all bytes], [all length], out, &n);
}

/* The server's description of itself: whole pairs up to the end mark, or nil. time: its clock, if there. */
static NSData *
target_info(NSData *info, uint8_t time[8], BOOL *timed)
{
    const uint8_t *p = [info bytes];
    NSUInteger n = [info length], at = 0;
    while (at + 4 <= n) {
        uint32_t id = get16(p + at), length = get16(p + at + 2);
        if (length > n - at - 4)
            return nil;
        at += 4 + length;
        if (!id)
            return [info subdataWithRange:NSMakeRange(0, at)];
        if (id == 7 && length == 8) {
            memcpy(time, p + at - 8, 8);
            *timed = YES;
        }
    }
    return nil;
}

NSString *
ntlm_answer(NSString *challenge, NSString *user, NSString *password)
{
    NSData *m = [[[NSData alloc] initWithBase64EncodedString:challenge ?: @"" options:0] autorelease];
    const uint8_t *p = [m bytes];
    if ([m length] < 32 || memcmp(p, "NTLMSSP", 8) || get32(p + 8) != 2 || !user || !password)
        return nil;
    uint32_t flags = get32(p + 20);
    NSData *nonce = [m subdataWithRange:NSMakeRange(24, 8)];

    uint8_t time[8];
    BOOL timed = NO;
    NSData *info = nil;
    if ((flags & NTLM_TARGET_INFO) && [m length] >= 48) {
        uint32_t length = get16(p + 40), from = get32(p + 44);
        if (from > [m length] || length > [m length] - from)
            return nil;
        info = target_info([m subdataWithRange:NSMakeRange(from, length)], time, &timed);
        if (!info && length)
            return nil;
    }
    if (!info)
        info = [NSMutableData dataWithLength:4];
    /* (the server's own time where it gives it, so that this Mac's clock may be wrong) */
    if (!timed) {
        struct timespec now;
        clock_gettime(CLOCK_REALTIME, &now);
        uint64_t t = ((uint64_t)now.tv_sec + 11644473600ULL) * 10000000ULL + (uint64_t)now.tv_nsec / 100;
        for (int i = 0; i < 8; i++)
            time[i] = (uint8_t)(t >> (8 * i));
    }

    NSString *domain = @"";
    NSRange slash = [user rangeOfString:@"\\"];
    if (slash.location != NSNotFound) {
        domain = [user substringToIndex:slash.location];
        user = [user substringFromIndex:NSMaxRange(slash)];
    }
    NSData *secret = [password dataUsingEncoding:NSUTF16LittleEndianStringEncoding];
    uint8_t hash[16], key[16], proof[16], ours[8];
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    MD4([secret bytes], [secret length], hash); /* (NTLM's own; nothing else here uses it) */
#pragma clang diagnostic pop
    hmac_md5(hash, [[user uppercaseString] dataUsingEncoding:NSUTF16LittleEndianStringEncoding],
             [domain dataUsingEncoding:NSUTF16LittleEndianStringEncoding], key);
    arc4random_buf(ours, sizeof ours);

    uint8_t start[28] = {1, 1};
    memcpy(start + 8, time, 8);
    memcpy(start + 16, ours, 8);
    NSMutableData *blob = [NSMutableData dataWithBytes:start length:sizeof start];
    [blob appendData:info];
    [blob increaseLengthBy:4];
    hmac_md5(key, nonce, blob, proof);
    NSMutableData *nt = [NSMutableData dataWithBytes:proof length:16];
    [nt appendData:blob];
    /* (the older answer: empty when the server gave its time, as the protocol asks) */
    NSMutableData *lm = [NSMutableData dataWithLength:24];
    if (!timed) {
        hmac_md5(key, nonce, [NSData dataWithBytes:ours length:8], [lm mutableBytes]);
        memcpy((uint8_t *)[lm mutableBytes] + 16, ours, 8);
    }
    memset_s(hash, sizeof hash, 0, sizeof hash);
    memset_s(key, sizeof key, 0, sizeof key);

    BOOL unicode = (flags & NTLM_UNICODE) || !(flags & NTLM_OEM);
    NSStringEncoding encoding = unicode ? NSUTF16LittleEndianStringEncoding : NSWindowsCP1252StringEncoding;
    NSData *fields[6] = {lm, nt, [domain dataUsingEncoding:encoding allowLossyConversion:YES],
                         [user dataUsingEncoding:encoding allowLossyConversion:YES], [@"WORKSTATION" dataUsingEncoding:encoding],
                         [NSData data]};
    uint8_t head[64] = "NTLMSSP";
    head[8] = 3;
    uint32_t at = sizeof head;
    NSMutableData *out = [NSMutableData data];
    for (int i = 0; i < 6; i++) {
        NSUInteger n = [fields[i] length];
        if (n > UINT16_MAX)
            return nil;
        put16(head + 12 + 8 * i, (uint32_t)n);
        put16(head + 14 + 8 * i, (uint32_t)n);
        put32(head + 16 + 8 * i, at);
        at += (uint32_t)n;
        [out appendData:fields[i]];
    }
    put32(head + 60, (unicode ? NTLM_UNICODE : NTLM_OEM) | NTLM_REQUEST_TARGET | NTLM_NTLM | NTLM_ALWAYS_SIGN | NTLM_EXTENDED_SECURITY);
    [out replaceBytesInRange:NSMakeRange(0, 0) withBytes:head length:sizeof head];
    return [@"NTLM " stringByAppendingString:[out base64EncodedStringWithOptions:0]];
}
