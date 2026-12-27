// SPDX-License-Identifier: MIT OR Apache-2.0
// Sealing Oblivious HTTP's requests and opening its answers (RFC 9458, 4.3 and 4.4): HPKE with
// X25519, HKDF-SHA256 and AES-GCM, by corecrypto. ObliviousHTTP.swift has the rest.
#import <Foundation/Foundation.h>
#include <CommonCrypto/CommonCryptor.h>
#include <stdlib.h>
#include <string.h>

struct ccrng_state;
struct ccdigest_info;
struct hpke_params;
extern struct ccrng_state *ccrng(int *error);
extern const struct ccdigest_info *ccsha256_di(void);
extern int cchkdf_extract(const struct ccdigest_info *, size_t saltLength, const void *salt, size_t length, const void *input, void *out);
extern int cchkdf_expand(const struct ccdigest_info *, size_t keyLength, const void *key, size_t infoLength, const void *info, size_t length, void *out);
extern const struct hpke_params *cchpke_params_x25519_AESGCM128_HKDF_SHA256(void);
extern const struct hpke_params *cchpke_params_x25519_AESGCM256_HKDF_SHA256(void);
extern int cchpke_initiator_setup(void *context, const struct hpke_params *, struct ccrng_state *, size_t keyLength, const void *key, size_t infoLength,
                                  const void *info, size_t encapsulatedLength, void *encapsulated);
extern int cchpke_initiator_encrypt(void *context, size_t extraLength, const void *extra, size_t length, const void *in, void *out, size_t tagLength, void *tag);
extern int cchpke_initiator_export(const void *context, size_t labelLength, const void *label, size_t length, void *out);
extern CCCryptorStatus CCCryptorGCMOneshotDecrypt(CCAlgorithm, const void *key, size_t keyLength, const void *iv, size_t ivLength, const void *extra,
                                                  size_t extraLength, const void *in, size_t length, void *out, const void *tag, size_t tagLength);

enum { HeaderLength = 7, EncapsulatedLength = 32, TagLength = 16, NonceLength = 12 };

/* The request as it's posted, and in `secret` (32 bytes) what opens the answer. header: the key's number,
 * KEM, KDF and AEAD, as RFC 9458 has them. nil if it can't be sealed. */
NSData *finch_oblivious_seal(const uint8_t *header, const uint8_t *key, NSData *request, uint8_t *secret)
{
    bool isLong = header[6] == 2;
    uint8_t info[22 + HeaderLength];
    memcpy(info, "message/bhttp request", 22); /* (with the zero after it) */
    memcpy(info + 22, header, HeaderLength);
    int error = 0;
    struct ccrng_state *random = ccrng(&error);
    if (error || !random) return nil;
    NSMutableData *sealed = [NSMutableData dataWithLength:HeaderLength + EncapsulatedLength + request.length + TagLength];
    uint8_t *out = sealed.mutableBytes;
    memcpy(out, header, HeaderLength);
    _Alignas(16) uint8_t context[1024];
    error = cchpke_initiator_setup(context, isLong ? cchpke_params_x25519_AESGCM256_HKDF_SHA256() : cchpke_params_x25519_AESGCM128_HKDF_SHA256(), random, 32, key,
                                   sizeof(info), info, EncapsulatedLength, out + HeaderLength);
    uint8_t *content = out + HeaderLength + EncapsulatedLength;
    if (!error) error = cchpke_initiator_encrypt(context, 0, NULL, request.length, request.bytes, content, TagLength, content + request.length);
    if (!error) error = cchpke_initiator_export(context, 22, "message/bhttp response", isLong ? 32 : 16, secret);
    memset_s(context, sizeof(context), 0, sizeof(context));
    return error ? nil : sealed;
}

/* The answer to a request that was sealed with `header`, whose encapsulated key and secret these are;
 * nil if it isn't one. */
NSData *finch_oblivious_open(const uint8_t *header, const uint8_t *encapsulated, const uint8_t *secret, NSData *answer)
{
    size_t keyLength = header[6] == 2 ? 32 : 16; /* (and the nonce's: the longer of the AEAD's two) */
    if (answer.length < keyLength + TagLength) return nil;
    const uint8_t *in = answer.bytes;
    uint8_t salt[EncapsulatedLength + 32], pseudorandom[32], key[32], nonce[NonceLength];
    memcpy(salt, encapsulated, EncapsulatedLength);
    memcpy(salt + EncapsulatedLength, in, keyLength);
    size_t length = answer.length - keyLength - TagLength;
    NSMutableData *opened = [NSMutableData dataWithLength:length];
    uint8_t nothing;
    bool ok = !cchkdf_extract(ccsha256_di(), EncapsulatedLength + keyLength, salt, keyLength, secret, pseudorandom) &&
              !cchkdf_expand(ccsha256_di(), sizeof(pseudorandom), pseudorandom, 3, "key", keyLength, key) &&
              !cchkdf_expand(ccsha256_di(), sizeof(pseudorandom), pseudorandom, 5, "nonce", sizeof(nonce), nonce) &&
              CCCryptorGCMOneshotDecrypt(kCCAlgorithmAES, key, keyLength, nonce, sizeof(nonce), NULL, 0, in + keyLength, length,
                                         length ? opened.mutableBytes : &nothing, in + keyLength + length, TagLength) == kCCSuccess;
    memset_s(pseudorandom, sizeof(pseudorandom), 0, sizeof(pseudorandom));
    memset_s(key, sizeof(key), 0, sizeof(key));
    return ok ? opened : nil;
}
