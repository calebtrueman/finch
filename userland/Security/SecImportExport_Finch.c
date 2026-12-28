/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * SecItemImport and SecItemExport, and the older SecKeychainItemImport and SecKeychainItemExport:
 * certificates and keys from and to PEM, X.509, PKCS #7, PKCS #8, PKCS #12, OpenSSL's own forms,
 * SSH's and Netscape certificate sequences. Which forms are recognized, in which order, and the
 * errors follow macOS (docs/design/SECURITY.md has what differs).
 */
#include "SecInternal.h"
#include <ctype.h>
#include <limits.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <openssl/asn1t.h>
#include <openssl/dsa.h>
#include <openssl/ec.h>
#include <openssl/err.h>
#include <openssl/evp.h>
#include <openssl/pem.h>
#include <openssl/pkcs12.h>
#include <openssl/pkcs7.h>
#include <openssl/provider.h>
#include <openssl/rand.h>
#include <openssl/rsa.h>
#include <openssl/x509.h>

typedef struct {
	bool given;                /* there were parameters at all */
	SecKeyImportExportFlags flags;
	CFTypeRef passphrase;
	SecKeyImportTraits traits;
	bool permanent;
} Parameters;

typedef struct {
	CFDataRef data;
	SecExternalFormat format;
	SecExternalItemType type;
	int algorithm;             /* EVP_PKEY_..., or 0 */
	bool named;                /* a PEM header said all of that */
	const EVP_CIPHER *cipher;  /* OpenSSL's encrypted form (DEK-Info), with its iv */
	unsigned char iv[EVP_MAX_IV_LENGTH];

} Part;

static bool is(CFTypeRef o, CFTypeID type)
{
	return o && CFGetTypeID(o) == type;
}

/* RC2, which most PKCS #12 files' certificates are encrypted with, is in OpenSSL's legacy
 * provider. It's loaded into a library context only PKCS #12 uses. */
OSSL_LIB_CTX *_SecPKCS12Context(void)
{
	static OSSL_LIB_CTX *context;
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		OSSL_LIB_CTX *made = OSSL_LIB_CTX_new();
		if (made && OSSL_PROVIDER_load(made, "default") && OSSL_PROVIDER_load(made, "legacy"))
			context = made;
	});
	return context;
}

PKCS12 *_SecPKCS12Decode(CFDataRef data)
{
	const unsigned char *p = CFDataGetBytePtr(data);
	PKCS12 *made = PKCS12_init_ex(NID_pkcs7_data, _SecPKCS12Context(), NULL);
	PKCS12 *result = d2i_PKCS12(&made, &p, CFDataGetLength(data));
	if (!result)
		ERR_clear_error();
	return result;
}

/* MARK: Parameters */

static bool listed(CFArrayRef list, CFStringRef name, uint32_t number)
{
	for (CFIndex i = 0; i < CFArrayGetCount(list); i++) {
		CFTypeRef v = CFArrayGetValueAtIndex(list, i);
		int32_t n = 0;
		if (is(v, CFNumberGetTypeID()) ? CFNumberGetValue(v, kCFNumberSInt32Type, &n) && (uint32_t)n == number
		                               : name && CFEqual(v, name))
			return true;
	}
	return false;
}

static void setTraits(Parameters *p, bool extractable, bool sensitive, uint32_t usage)
{
	p->traits.imported = true;
	p->traits.extractable = extractable;
	p->traits.sensitive = sensitive || !extractable;
	p->traits.usage = usage & CSSM_KEYUSE_ANY ? 0 : usage;
}

static Parameters parameters(const SecItemImportExportKeyParameters *k)
{
	Parameters p = {.given = k != NULL};
	setTraits(&p, true, true, 0);
	if (!k)
		return p;
	p.flags = k->flags;
	p.passphrase = k->passphrase;
	uint32_t usage = 0;
	if (is(k->keyUsage, CFArrayGetTypeID())) {
		const struct {CFStringRef name; uint32_t bit;} uses[] = {
			{kSecAttrCanEncrypt, CSSM_KEYUSE_ENCRYPT}, {kSecAttrCanDecrypt, CSSM_KEYUSE_DECRYPT},
			{kSecAttrCanDerive, CSSM_KEYUSE_DERIVE}, {kSecAttrCanSign, CSSM_KEYUSE_SIGN},
			{kSecAttrCanVerify, CSSM_KEYUSE_VERIFY}, {kSecAttrCanWrap, CSSM_KEYUSE_WRAP},
			{kSecAttrCanUnwrap, CSSM_KEYUSE_UNWRAP}, {NULL, CSSM_KEYUSE_ANY}};
		for (size_t i = 0; i < sizeof uses / sizeof *uses; i++)
			if (listed(k->keyUsage, uses[i].name, uses[i].bit))
				usage |= uses[i].bit;
	}
	bool extractable = true, sensitive = true;
	if (is(k->keyAttributes, CFArrayGetTypeID())) {
		extractable = listed(k->keyAttributes, kSecAttrIsExtractable, CSSM_KEYATTR_EXTRACTABLE);
		sensitive = listed(k->keyAttributes, kSecAttrIsSensitive, CSSM_KEYATTR_SENSITIVE);
		p.permanent = listed(k->keyAttributes, kSecAttrIsPermanent, CSSM_KEYATTR_PERMANENT);
	}
	setTraits(&p, extractable, sensitive, usage);
	return p;
}

static Parameters olderParameters(const SecKeyImportExportParameters *k)
{
	Parameters p = {.given = k != NULL};
	setTraits(&p, true, true, 0);
	if (!k)
		return p;
	p.flags = k->flags;
	p.passphrase = k->passphrase;
	uint32_t a = k->keyAttributes;
	setTraits(&p, !a || a & CSSM_KEYATTR_EXTRACTABLE, !a || a & CSSM_KEYATTR_SENSITIVE, k->keyUsage);
	p.permanent = a & CSSM_KEYATTR_PERMANENT;
	return p;
}

/* The passphrase's bytes, with a zero after them; the caller wipes them. */
static OSStatus copyPassphrase(const Parameters *p, char **bytes, int *length)
{
	*bytes = NULL;
	if (!p->given)
		return errSecParam;
	if (!p->passphrase)
		/* (Finch has no panel to ask with.) */
		return p->flags & kSecKeySecurePassphrase ? errSecInteractionNotAllowed : errSecPassphraseRequired;
	CFDataRef data = is(p->passphrase, CFDataGetTypeID()) ? CFRetain(p->passphrase)
	    : is(p->passphrase, CFStringGetTypeID())
	    ? CFStringCreateExternalRepresentation(NULL, p->passphrase, kCFStringEncodingUTF8, 0) : NULL;
	if (!data)
		return errSecParam;
	CFIndex n = CFDataGetLength(data);
	if (n < PEM_BUFSIZE && (*bytes = calloc(1, n + 1)))
		memcpy(*bytes, CFDataGetBytePtr(data), n);
	CFRelease(data);
	*length = (int)n;
	return *bytes ? errSecSuccess : errSecParam;
}

static void wipe(char *bytes, int length)
{
	if (bytes)
		OPENSSL_cleanse(bytes, length);
	free(bytes);
}

/* MARK: PEM */

static const struct {
	const char *header;
	SecExternalFormat format;
	SecExternalItemType type;
	int algorithm;
} headers[] = {   /* the first that's in the BEGIN line */
	{"CERTIFICATE", kSecFormatX509Cert, kSecItemTypeCertificate, 0},
	{"PUBLIC KEY", kSecFormatOpenSSL, kSecItemTypePublicKey, 0},
	{"RSA PRIVATE KEY", kSecFormatOpenSSL, kSecItemTypePrivateKey, EVP_PKEY_RSA},
	{"DSA PRIVATE KEY", kSecFormatOpenSSL, kSecItemTypePrivateKey, EVP_PKEY_DSA},
	{"EC PRIVATE KEY", kSecFormatOpenSSL, kSecItemTypePrivateKey, EVP_PKEY_EC},
	{"PKCS7", kSecFormatPKCS7, kSecItemTypeAggregate, 0},
	{"ENCRYPTED PRIVATE KEY", kSecFormatWrappedPKCS8, kSecItemTypePrivateKey, 0},
	{"PRIVATE KEY", kSecFormatUnknown, kSecItemTypePrivateKey, 0},
	{"PKCS12", kSecFormatPKCS12, kSecItemTypeAggregate, 0},
	{"SYMMETRIC KEY", kSecFormatRawKey, kSecItemTypeSessionKey, 0},
};

static const char *find(const char *text, const char *end, const char *what)
{
	return text < end ? memmem(text, end - text, what, strlen(what)) : NULL;
}

static const char *lineEnd(const char *text, const char *end)
{
	while (text < end && *text != '\n' && *text != '\r')
		text++;
	return text;
}

/* "DEK-Info: DES-EDE3-CBC,A22977A0A6A6F696" */
static void readCipher(Part *part, const char *line, const char *end)
{
	char text[128] = "", name[64] = "";
	size_t n = (size_t)(end - line) < sizeof text - 1 ? (size_t)(end - line) : sizeof text - 1;
	memcpy(text, line, n);
	const char *value = strchr(text, ':'), *comma = strchr(text, ',');
	if (!value || !comma || comma < value)
		return;
	value++;
	while (*value == ' ')
		value++;
	if (comma <= value || (size_t)(comma - value) >= sizeof name)
		return;
	memcpy(name, value, comma - value);
	const EVP_CIPHER *cipher = EVP_get_cipherbyname(name);
	size_t size = cipher ? (size_t)EVP_CIPHER_get_iv_length(cipher) : 0;
	if (size < 8 || strlen(comma + 1) != size * 2)
		return;
	for (size_t i = 0; i < size; i++) {
		char pair[3] = {comma[1 + i * 2], comma[2 + i * 2], 0};
		if (!isxdigit((unsigned char)pair[0]) || !isxdigit((unsigned char)pair[1]))
			return;
		part->iv[i] = (unsigned char)strtoul(pair, NULL, 16);
	}
	part->cipher = cipher;
}

/* One block, from its BEGIN line (or, without one, Base-64 text) to before its END line. */
static bool readBlock(Part *part, const char *text, const char *end)
{
	memset(part, 0, sizeof *part);
	if (end - text > 10 && !memcmp(text, "-----BEGIN", 10)) {
		const char *stop = lineEnd(text, end);
		for (size_t i = 0; i < sizeof headers / sizeof *headers; i++)
			if (find(text, stop, headers[i].header)) {
				part->format = headers[i].format;
				part->type = headers[i].type;
				part->algorithm = headers[i].algorithm;
				part->named = headers[i].algorithm;
				break;
			}
		text = stop;
	}
	for (;;) {   /* the lines with a colon before the data */
		while (text < end && isspace((unsigned char)*text))
			text++;
		const char *stop = lineEnd(text, end);
		if (text == end)
			return false;
		if (!memchr(text, ':', stop - text))
			break;
		if (find(text, stop, "ENCRYPTED") && part->format == kSecFormatOpenSSL && part->type == kSecItemTypePrivateKey)
			part->format = kSecFormatWrappedOpenSSL;
		if (!strncmp(text, "DEK-Info", 8))
			readCipher(part, text, stop);
		text = stop;
	}
	size_t length = end - text;
	unsigned char *bytes = malloc(length + 3);
	EVP_ENCODE_CTX *c = EVP_ENCODE_CTX_new();
	int n = 0, last = 0;
	bool ok = false;
	if (bytes && c && length <= INT_MAX) {
		EVP_DecodeInit(c);
		ok = EVP_DecodeUpdate(c, bytes, &n, (const unsigned char *)text, (int)length) >= 0 &&
		    EVP_DecodeFinal(c, bytes + n, &last) > 0 && n + last > 0;
	}
	EVP_ENCODE_CTX_free(c);
	if (ok)
		part->data = CFDataCreate(NULL, bytes, n + last);
	free(bytes);
	return part->data != NULL;
}

/* The blocks of PEM or Base-64 text. 0: the data isn't that. */
static CFIndex readText(CFDataRef data, Part **parts)
{
	*parts = NULL;
	const char *text = (const char *)CFDataGetBytePtr(data), *end = text + CFDataGetLength(data);
	bool blank = true;
	for (const char *p = text; p < end; p++) {
		if (isspace((unsigned char)*p))
			continue;
		if ((unsigned char)*p >= 0x7f || iscntrl((unsigned char)*p))
			return 0;
		blank = false;
	}
	if (blank)
		return 0;
	CFIndex count = 0;
	const char *begin = find(text, end, "-----BEGIN");
	if (!begin) {
		*parts = calloc(1, sizeof(Part));
		return *parts && readBlock(*parts, text, end) ? 1 : 0;
	}
	while (begin) {
		const char *stop = find(begin + 10, end, "-----END");
		Part *more = realloc(*parts, (count + 1) * sizeof(Part));
		if (!more)
			break;
		*parts = more;
		if (!readBlock(&more[count], begin, stop ?: end))
			break;
		count++;
		begin = stop ? find(stop, end, "-----BEGIN") : NULL;
	}
	return count;
}

static void appendText(CFMutableDataRef out, const char *header, CFDataRef der)
{
	char line[128];
	snprintf(line, sizeof line, "-----BEGIN %s-----\n", header);
	CFDataAppendBytes(out, (const UInt8 *)line, strlen(line));
	const UInt8 *p = CFDataGetBytePtr(der);
	for (CFIndex left = CFDataGetLength(der); left > 0; left -= 48, p += 48) {
		unsigned char row[66];
		int n = EVP_EncodeBlock(row, p, left < 48 ? (int)left : 48);
		row[n++] = '\n';
		CFDataAppendBytes(out, row, n);
	}
	snprintf(line, sizeof line, "-----END %s-----\n", header);
	CFDataAppendBytes(out, (const UInt8 *)line, strlen(line));
}

/* MARK: SSH's forms */

static const char sshPrivate[] = "SSH PRIVATE KEY FILE FORMAT 1.1\n";   /* and its zero */

static EVP_PKEY *makeRSA(BIGNUM *n, BIGNUM *e, BIGNUM *d, BIGNUM *p, BIGNUM *q)
{
	RSA *rsa = RSA_new();
	EVP_PKEY *key = NULL;
	if (!rsa || !RSA_set0_key(rsa, n, e, d)) {
		BN_free(n), BN_free(e), BN_clear_free(d), BN_clear_free(p), BN_clear_free(q);
		RSA_free(rsa);
		return NULL;
	}
	if (p && q) {
		BN_CTX *c = BN_CTX_new();
		BIGNUM *dp = BN_new(), *dq = BN_new(), *inverse = BN_new(), *less = BN_new();
		bool ok = c && dp && dq && inverse && less &&
		    BN_sub(less, p, BN_value_one()) && BN_mod(dp, d, less, c) &&
		    BN_sub(less, q, BN_value_one()) && BN_mod(dq, d, less, c) &&
		    BN_mod_inverse(inverse, q, p, c) &&
		    RSA_set0_factors(rsa, p, q);
		if (ok && RSA_set0_crt_params(rsa, dp, dq, inverse))
			dp = dq = inverse = NULL;
		else if (!ok)
			BN_clear_free(p), BN_clear_free(q);
		BN_clear_free(dp), BN_clear_free(dq), BN_clear_free(inverse), BN_clear_free(less);
		BN_CTX_free(c);
		if (!ok || RSA_check_key(rsa) != 1) {
			RSA_free(rsa);
			return NULL;
		}
	}
	key = EVP_PKEY_new();
	if (!key || !EVP_PKEY_assign_RSA(key, rsa)) {
		RSA_free(rsa);
		EVP_PKEY_free(key);
		return NULL;
	}
	return key;
}

/* "ssh-rsa AAAA... comment" and "ssh-dss ..." */
static EVP_PKEY *readSSH2(CFDataRef data)
{
	const char *text = (const char *)CFDataGetBytePtr(data), *end = text + CFDataGetLength(data);
	bool rsa = end - text > 8 && !memcmp(text, "ssh-rsa ", 8), dsa = end - text > 8 && !memcmp(text, "ssh-dss ", 8);
	if (!rsa && !dsa)
		return NULL;
	const char *stop = text + 8;
	while (stop < end && !isspace((unsigned char)*stop))
		stop++;
	size_t length = stop - (text + 8);
	unsigned char *bytes = length % 4 || length > INT_MAX ? NULL : malloc(length + 1);
	int n = bytes ? EVP_DecodeBlock(bytes, (const unsigned char *)text + 8, (int)length) : -1;
	BIGNUM *values[4] = {NULL};
	int count = 0, wanted = rsa ? 2 : 4;
	const unsigned char *p = bytes;
	for (int field = 0, left = n; left >= 4 && field <= wanted; field++) {
		uint32_t size = (uint32_t)p[0] << 24 | p[1] << 16 | p[2] << 8 | p[3];
		p += 4, left -= 4;
		if (size > (uint32_t)left)
			break;
		if (!field ? size != 7 || memcmp(p, text, 7) : !(values[count] = BN_bin2bn(p, (int)size, NULL)))
			break;
		count += field > 0;
		p += size, left -= size;
	}
	free(bytes);
	if (count == wanted && rsa)
		return makeRSA(values[1], values[0], NULL, NULL, NULL);
	EVP_PKEY *key = NULL;
	if (count == wanted) {
		DSA *made = DSA_new();
		key = EVP_PKEY_new();
		if (made && key && DSA_set0_pqg(made, values[0], values[1], values[2]) && DSA_set0_key(made, values[3], NULL) &&
		    EVP_PKEY_assign_DSA(key, made))
			return key;
		DSA_free(made);
		EVP_PKEY_free(key);
		return NULL;
	}
	for (int i = 0; i < 4; i++)
		BN_free(values[i]);
	return NULL;
}

/* "2048 65537 2441... comment" */
static EVP_PKEY *readSSH1(CFDataRef data)
{
	char *text = strndup((const char *)CFDataGetBytePtr(data), CFDataGetLength(data)), *rest = text;
	char *bits = strsep(&rest, " "), *e = strsep(&rest, " "), *n = strsep(&rest, " \n");
	EVP_PKEY *key = NULL;
	if (bits && e && n && *n && strspn(bits, "0123456789") == strlen(bits) && *e &&
	    strspn(e, "0123456789") == strlen(e) && strspn(n, "0123456789") == strlen(n) && strlen(n) < 10000) {
		BIGNUM *exponent = NULL, *modulus = NULL;
		BN_dec2bn(&exponent, e);
		BN_dec2bn(&modulus, n);
		if (BN_num_bits(modulus) == atoi(bits))
			key = makeRSA(modulus, exponent, NULL, NULL, NULL);
		else
			BN_free(exponent), BN_free(modulus);
	}
	free(text);
	return key;
}

/* SSH 1's cipher 3: three CBC passes, under the halves of the passphrase's MD5. */
static bool ssh1Crypt(unsigned char *bytes, size_t length, const char *pass, int passLength, bool encrypt)
{
	unsigned char md[16];
	unsigned int n = 0;
	bool ok = EVP_Digest(pass, passLength, md, &n, EVP_md5(), NULL) > 0;
	for (int step = 0; step < 3 && ok; step++) {
		/* One DES pass is a triple one with the same key three times. */
		const unsigned char *half = step == 1 ? md + 8 : md;
		unsigned char key[24], iv[8] = {0};
		for (int i = 0; i < 3; i++)
			memcpy(key + i * 8, half, 8);
		EVP_CIPHER_CTX *c = EVP_CIPHER_CTX_new();
		int out = 0;
		ok = c && EVP_CipherInit_ex(c, EVP_des_ede3_cbc(), NULL, key, iv, encrypt != (step == 1)) > 0 &&
		    EVP_CIPHER_CTX_set_padding(c, 0) > 0 && EVP_CipherUpdate(c, bytes, &out, bytes, (int)length) > 0;
		EVP_CIPHER_CTX_free(c);
		OPENSSL_cleanse(key, sizeof key);
	}
	OPENSSL_cleanse(md, sizeof md);
	return ok;
}

static BIGNUM *readSSH1Number(const unsigned char **p, const unsigned char *end)
{
	if (end - *p < 2)
		return NULL;
	size_t size = ((size_t)((*p)[0] << 8 | (*p)[1]) + 7) / 8;
	*p += 2;
	if ((size_t)(end - *p) < size)
		return NULL;
	BIGNUM *n = BN_bin2bn(*p, (int)size, NULL);
	*p += size;
	return n;
}

static EVP_PKEY *readSSH1Private(CFDataRef data, const char *pass, int passLength, OSStatus *status)
{
	*status = errSecUnknownFormat;
	CFIndex length = CFDataGetLength(data);
	const unsigned char *p = CFDataGetBytePtr(data), *end = p + length;
	if ((size_t)length < sizeof sshPrivate + 13 || memcmp(p, sshPrivate, sizeof sshPrivate))
		return NULL;
	p += sizeof sshPrivate;
	int cipher = *p;
	p += 1 + 4 + 4;
	BIGNUM *n = readSSH1Number(&p, end), *e = readSSH1Number(&p, end), *d = NULL, *u = NULL, *q = NULL, *prime = NULL;
	EVP_PKEY *key = NULL;
	uint32_t comment = n && e && end - p >= 4 ? (uint32_t)p[0] << 24 | p[1] << 16 | p[2] << 8 | p[3] : UINT32_MAX;
	unsigned char *secret = NULL;
	size_t size = 0;
	if (comment != UINT32_MAX && (size_t)(end - p) - 4 > comment && (cipher == 0 || cipher == 3)) {
		p += 4 + comment;
		size = end - p;
		if ((secret = malloc(size)))
			memcpy(secret, p, size);
	}
	if (secret && cipher && !pass)
		*status = errSecPassphraseRequired;
	else if (secret && size >= 8 && (!cipher || (size % 8 == 0 && ssh1Crypt(secret, size, pass, passLength, false)))) {
		const unsigned char *s = secret, *stop = secret + size;
		if (s[0] == s[2] && s[1] == s[3]) {
			s += 4;
			d = readSSH1Number(&s, stop), u = readSSH1Number(&s, stop);
			q = readSSH1Number(&s, stop), prime = readSSH1Number(&s, stop);
			if (d && u && q && prime) {
				key = makeRSA(n, e, d, prime, q);
				n = e = d = q = prime = NULL;
			}
		} else if (cipher)
			*status = errSecInvalidKeyRef;
	}
	if (key)
		*status = errSecSuccess;
	if (secret)
		OPENSSL_cleanse(secret, size);
	free(secret);
	BN_free(n), BN_free(e), BN_clear_free(d), BN_clear_free(u), BN_clear_free(q), BN_clear_free(prime);
	return key;
}

static void append32(CFMutableDataRef out, uint32_t n)
{
	n = CFSwapInt32HostToBig(n);
	CFDataAppendBytes(out, (const UInt8 *)&n, 4);
}

static void appendSSH1Number(CFMutableDataRef out, const BIGNUM *n)
{
	unsigned char bytes[2048];
	int bits = BN_num_bits(n);
	if (bits > (int)sizeof bytes * 8)
		return;
	UInt8 head[2] = {bits >> 8, bits};
	CFDataAppendBytes(out, head, 2);
	CFDataAppendBytes(out, bytes, BN_bn2bin(n, bytes));
	OPENSSL_cleanse(bytes, sizeof bytes);
}

static void appendSSH1Private(CFMutableDataRef out, const RSA *rsa, const char *pass, int passLength)
{
	CFDataAppendBytes(out, (const UInt8 *)sshPrivate, sizeof sshPrivate);
	UInt8 cipher[5] = {pass ? 3 : 0};
	CFDataAppendBytes(out, cipher, 5);
	append32(out, RSA_bits(rsa));
	appendSSH1Number(out, RSA_get0_n(rsa));
	appendSSH1Number(out, RSA_get0_e(rsa));
	append32(out, 0);   /* the comment */
	CFIndex start = CFDataGetLength(out);
	UInt8 check[4];
	RAND_bytes(check, 2);
	memcpy(check + 2, check, 2);
	CFDataAppendBytes(out, check, 4);
	appendSSH1Number(out, RSA_get0_d(rsa));
	appendSSH1Number(out, RSA_get0_iqmp(rsa));
	appendSSH1Number(out, RSA_get0_q(rsa));
	appendSSH1Number(out, RSA_get0_p(rsa));
	CFIndex size = CFDataGetLength(out) - start;
	CFDataIncreaseLength(out, (8 - size % 8) % 8);
	if (pass)
		ssh1Crypt(CFDataGetMutableBytePtr(out) + start, CFDataGetLength(out) - start, pass, passLength, true);
}

static void appendSSH2(CFMutableDataRef out, EVP_PKEY *key)
{
	const BIGNUM *values[4] = {NULL};
	int count = 2;
	const char *name = "ssh-rsa";
	if (EVP_PKEY_get_base_id(key) == EVP_PKEY_RSA)
		RSA_get0_key(EVP_PKEY_get0_RSA(key), &values[1], &values[0], NULL);
	else {
		name = "ssh-dss";
		count = 4;
		DSA_get0_pqg(EVP_PKEY_get0_DSA(key), &values[0], &values[1], &values[2]);
		DSA_get0_key(EVP_PKEY_get0_DSA(key), &values[3], NULL);
	}
	CFMutableDataRef blob = CFDataCreateMutable(NULL, 0);
	append32(blob, 7);
	CFDataAppendBytes(blob, (const UInt8 *)name, 7);
	for (int i = 0; i < count; i++) {
		int size = BN_num_bits(values[i]) / 8 + 1;   /* with room for a sign */
		unsigned char *bytes = malloc(size);
		BN_bn2binpad(values[i], bytes, size);
		append32(blob, size);
		CFDataAppendBytes(blob, bytes, size);
		free(bytes);
	}
	size_t room = (CFDataGetLength(blob) + 2) / 3 * 4;
	char *text = malloc(room + 10);
	int n = snprintf(text, 9, "%s ", name);
	n += EVP_EncodeBlock((unsigned char *)text + n, CFDataGetBytePtr(blob), (int)CFDataGetLength(blob));
	text[n++] = '\n';
	CFDataAppendBytes(out, (const UInt8 *)text, n);
	free(text);
	CFRelease(blob);
}

/* MARK: Reading keys */

/* A key in the clear, of this type and format, or NULL. */
static EVP_PKEY *readKey(CFDataRef data, SecExternalItemType type, SecExternalFormat format, int algorithm)
{
	const unsigned char *p = CFDataGetBytePtr(data), *end = p + CFDataGetLength(data);
	long n = CFDataGetLength(data);
	EVP_PKEY *key = NULL;
	OSStatus status;
	bool secret = type == kSecItemTypePrivateKey;
	switch (format) {
	case kSecFormatOpenSSL:
		if (!secret) {
			key = d2i_PUBKEY(NULL, &p, n);
			break;
		}
		for (int i = 0; i < 3 && !key; i++) {
			static const int kinds[] = {EVP_PKEY_RSA, EVP_PKEY_DSA, EVP_PKEY_EC};
			if (algorithm && algorithm != kinds[i])
				continue;
			p = CFDataGetBytePtr(data);
			if (kinds[i] == EVP_PKEY_RSA) {
				RSA *rsa = d2i_RSAPrivateKey(NULL, &p, n);
				if (rsa && (key = EVP_PKEY_new()) && !EVP_PKEY_assign_RSA(key, rsa))
					RSA_free(rsa);
			} else if (kinds[i] == EVP_PKEY_DSA) {
				DSA *dsa = d2i_DSAPrivateKey(NULL, &p, n);
				if (dsa && (key = EVP_PKEY_new()) && !EVP_PKEY_assign_DSA(key, dsa))
					DSA_free(dsa);
			} else {
				EC_KEY *ec = d2i_ECPrivateKey(NULL, &p, n);
				if (ec && (key = EVP_PKEY_new()) && !EVP_PKEY_assign_EC_KEY(key, ec))
					EC_KEY_free(ec);
			}
		}
		break;
	case kSecFormatBSAFE:
		if (secret) {
			PKCS8_PRIV_KEY_INFO *info = d2i_PKCS8_PRIV_KEY_INFO(NULL, &p, n);
			key = info ? EVP_PKCS82PKEY(info) : NULL;
			PKCS8_PRIV_KEY_INFO_free(info);
		} else
			key = d2i_PublicKey(EVP_PKEY_RSA, NULL, &p, n);
		break;
	case kSecFormatSSH:
		return secret ? readSSH1Private(data, NULL, 0, &status) : readSSH1(data);
	case kSecFormatSSHv2:
		return secret ? NULL : readSSH2(data);
	default:
		break;
	}
	ERR_clear_error();
	int kind = key ? EVP_PKEY_get_base_id(key) : 0;
	if (key && (p != end || (kind != EVP_PKEY_RSA && kind != EVP_PKEY_DSA && kind != EVP_PKEY_EC))) {
		EVP_PKEY_free(key);
		key = NULL;
	}
	return key;
}

/* MARK: Recognizing */

static SecExternalItemType typeOfFormat(SecExternalFormat format)
{
	switch (format) {
	case kSecFormatWrappedPKCS8: case kSecFormatWrappedOpenSSL: case kSecFormatWrappedSSH: case kSecFormatWrappedLSH:
		return kSecItemTypePrivateKey;
	case kSecFormatX509Cert:
		return kSecItemTypeCertificate;
	case kSecFormatPKCS7: case kSecFormatPKCS12: case kSecFormatNetscapeCertSequence:
		return kSecItemTypeAggregate;
	case kSecFormatRawKey:
		return kSecItemTypeSessionKey;
	default:
		return kSecItemTypeUnknown;
	}
}

static bool hasSuffix(CFStringRef name, CFStringRef suffix)
{
	return name && CFStringHasSuffix(name, suffix);
}

static SecCertificateRef certificateOf(X509 *x)
{
	unsigned char *der = NULL;
	int n = i2d_X509(x, &der);
	CFDataRef data = n > 0 ? CFDataCreate(NULL, der, n) : NULL;
	SecCertificateRef c = data ? SecCertificateCreateWithData(NULL, data) : NULL;
	if (data)
		CFRelease(data);
	OPENSSL_free(der);
	return c;
}

static NETSCAPE_CERT_SEQUENCE *readSequence(CFDataRef data)
{
	const unsigned char *p = CFDataGetBytePtr(data);
	NETSCAPE_CERT_SEQUENCE *s = d2i_NETSCAPE_CERT_SEQUENCE(NULL, &p, CFDataGetLength(data));
	if (s && OBJ_obj2nid(s->type) != NID_netscape_cert_sequence) {
		NETSCAPE_CERT_SEQUENCE_free(s);
		s = NULL;
	}
	ERR_clear_error();
	return s;
}

/* Settles what a part is: from what the PEM header or the caller said, the file's name, and
 * then by trying. */
static bool recognize(Part *part, CFStringRef name, SecExternalFormat format, SecExternalItemType type)
{
	if (!part->format)
		part->format = format;
	if (!part->type)
		part->type = type;
	SecExternalItemType only = typeOfFormat(part->format);
	if (only || part->named) {
		part->type = only ?: part->type;
		return true;
	}
	if (!part->format && name) {
		CFStringRef lower = CFStringCreateMutableCopy(NULL, 0, name);
		CFStringLowercase((CFMutableStringRef)lower, NULL);
		CFRange dot = CFStringFind(lower, CFSTR("."), kCFCompareBackwards);
		CFStringRef extension = dot.location == kCFNotFound ? CFRetain(lower)
		    : CFStringCreateWithSubstring(NULL, lower, CFRangeMake(dot.location + 1, CFStringGetLength(lower) - dot.location - 1));
		if (CFEqual(extension, CFSTR("cer")) || CFEqual(extension, CFSTR("crt")))
			part->format = kSecFormatX509Cert;
		else if (CFEqual(extension, CFSTR("p12")) || CFEqual(extension, CFSTR("pfx")))
			part->format = kSecFormatPKCS12;
		else if (CFStringHasPrefix(extension, CFSTR("p7")))
			part->format = kSecFormatPKCS7;
		else if (CFStringHasPrefix(extension, CFSTR("p8")))
			part->format = kSecFormatWrappedPKCS8;
		CFRelease(extension);
		CFRelease(lower);
		if (part->format) {
			part->type = typeOfFormat(part->format);
			return true;
		}
	}
	if (!part->format && (!part->type || part->type == kSecItemTypeCertificate)) {
		SecCertificateRef c = SecCertificateCreateWithData(NULL, part->data);
		if (c) {
			CFRelease(c);
			part->format = kSecFormatX509Cert;
			part->type = kSecItemTypeCertificate;
			return true;
		}
		ERR_clear_error();
	}
	if (!part->format && !part->type) {
		NETSCAPE_CERT_SEQUENCE *s = readSequence(part->data);
		if (s) {
			NETSCAPE_CERT_SEQUENCE_free(s);
			part->format = kSecFormatNetscapeCertSequence;
			part->type = kSecItemTypeAggregate;
			return true;
		}
	}
	static const SecExternalFormat formats[] = {kSecFormatOpenSSL, kSecFormatSSH, kSecFormatBSAFE, kSecFormatSSHv2};
	static const SecExternalItemType types[] = {kSecItemTypePrivateKey, kSecItemTypePublicKey};
	for (int i = 0; i < 8; i++) {
		SecExternalFormat f = formats[i / 2];
		SecExternalItemType t = types[i % 2];
		if ((part->format && part->format != f) || (part->type && part->type != t))
			continue;
		EVP_PKEY *key = readKey(part->data, t, f, part->algorithm);
		if (key) {
			EVP_PKEY_free(key);
			part->format = f;
			part->type = t;
			return true;
		}
	}
	return false;
}

/* MARK: Importing */

typedef struct {
	const Parameters *parameters;
	SecKeychainRef keychain;
	CFMutableArrayRef items;
	int keysLeft;   /* private keys that may still come; -1: any number */
} Import;

static OSStatus store(Import *in, CFTypeRef item, CFStringRef label)
{
	if (!in->keychain)
		return errSecSuccess;
	/* Finch's keychains hold RSA and elliptic-curve keys. */
	if (is(item, SecKeyGetTypeID()) && (_SecKeyIsSymmetric((SecKeyRef)item) || EVP_PKEY_get_base_id(_SecKeyGetEVP((SecKeyRef)item)) == EVP_PKEY_DSA))
		return errSecUnimplemented;
	CFMutableDictionaryRef d = CFDictionaryCreateMutable(NULL, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
	CFDictionarySetValue(d, kSecValueRef, item);
	CFDictionarySetValue(d, kSecUseKeychain, in->keychain);
	if (label)
		CFDictionarySetValue(d, kSecAttrLabel, label);
	OSStatus status = SecItemAdd(d, NULL);
	CFRelease(d);
	/* A certificate that's there already will do; a key that is, won't. */
	return status == errSecDuplicateItem && is(item, SecCertificateGetTypeID()) ? errSecSuccess : status;
}

static OSStatus takeCertificate(Import *in, X509 *x)
{
	SecCertificateRef c = certificateOf(x);
	if (!c)
		return errSecUnsupportedFormat;
	OSStatus status = store(in, c, NULL);
	if (!status)
		CFArrayAppendValue(in->items, c);
	CFRelease(c);
	return status;
}

/* Takes the EVP_PKEY over. */
static OSStatus makeKey(Import *in, EVP_PKEY *evp, bool secret, CFStringRef label, SecKeyRef *out)
{
	*out = NULL;
	if (secret && in->keysLeft == 0) {
		EVP_PKEY_free(evp);
		return errSecMultiplePrivKeys;
	}
	if (in->parameters->permanent && !in->keychain) {
		EVP_PKEY_free(evp);
		return errSecMissingAttributeDLDBHandle;
	}
	SecKeyRef key = _SecKeyCreateFromEVP(evp, secret);
	if (!key)
		return errSecAllocate;
	SecKeyImportTraits traits = in->parameters->traits;
	if (!secret) {
		traits.sensitive = false;
		traits.extractable = true;
	}
	traits.permanent = in->keychain != NULL;
	_SecKeySetImportTraits(key, traits);
	OSStatus status = store(in, key, label ?: secret ? CFSTR("Imported Private Key") : CFSTR("Imported Public Key"));
	if (status) {
		CFRelease(key);
		return status;
	}
	if (secret && in->keysLeft > 0)
		in->keysLeft--;
	*out = key;
	return errSecSuccess;
}

static OSStatus takeKey(Import *in, EVP_PKEY *evp, bool secret)
{
	SecKeyRef key = NULL;
	OSStatus status = makeKey(in, evp, secret, NULL, &key);
	if (key) {
		CFArrayAppendValue(in->items, key);
		CFRelease(key);
	}
	return status;
}

static OSStatus takeSession(Import *in, CFDataRef data)
{
	EVP_PKEY *evp = EVP_PKEY_new_raw_private_key(EVP_PKEY_HMAC, NULL, CFDataGetBytePtr(data), CFDataGetLength(data));
	SecKeyRef key = evp ? _SecKeyCreateSymmetricFromEVP(evp) : NULL;
	if (!key)
		return errSecUnknownFormat;
	SecKeyImportTraits traits = in->parameters->traits;
	traits.sensitive = !traits.extractable;
	_SecKeySetImportTraits(key, traits);
	OSStatus status = store(in, key, CFSTR("Imported Key"));
	if (!status)
		CFArrayAppendValue(in->items, key);
	CFRelease(key);
	return status;
}

static OSStatus importPKCS7(Import *in, CFDataRef data)
{
	const unsigned char *p = CFDataGetBytePtr(data);
	PKCS7 *p7 = d2i_PKCS7(NULL, &p, CFDataGetLength(data));
	OSStatus status = errSecUnsupportedFormat;
	if (p7 && PKCS7_type_is_signed(p7) && p7->d.sign) {
		STACK_OF(X509) *certs = p7->d.sign->cert;
		status = errSecSuccess;
		for (int i = 0; i < sk_X509_num(certs) && !status; i++)
			status = takeCertificate(in, sk_X509_value(certs, i));
	} else if (!p7) {   /* a certificate by itself */
		p = CFDataGetBytePtr(data);
		X509 *x = d2i_X509(NULL, &p, CFDataGetLength(data));
		if (x)
			status = takeCertificate(in, x);
		X509_free(x);
	}
	PKCS7_free(p7);
	return status;
}

static OSStatus importSequence(Import *in, CFDataRef data)
{
	NETSCAPE_CERT_SEQUENCE *s = readSequence(data);
	OSStatus status = s ? errSecSuccess : errSecUnsupportedFormat;
	for (int i = 0; s && i < sk_X509_num(s->certs) && !status; i++)
		status = takeCertificate(in, sk_X509_value(s->certs, i));
	NETSCAPE_CERT_SEQUENCE_free(s);
	return status;
}

typedef struct {
	STACK_OF(X509) *certificates;
	EVP_PKEY *keys[16];
	CFStringRef labels[16];
	int count;
} Contents;

static bool readBags(STACK_OF(PKCS12_SAFEBAG) *bags, const char *pass, Contents *c)
{
	for (int i = 0; i < sk_PKCS12_SAFEBAG_num(bags); i++) {
		PKCS12_SAFEBAG *bag = sk_PKCS12_SAFEBAG_value(bags, i);
		const PKCS8_PRIV_KEY_INFO *info = NULL;
		PKCS8_PRIV_KEY_INFO *shrouded = NULL;
		switch (PKCS12_SAFEBAG_get_nid(bag)) {
		case NID_certBag: {
			X509 *x = PKCS12_SAFEBAG_get_bag_nid(bag) == NID_x509Certificate ? PKCS12_SAFEBAG_get1_cert(bag) : NULL;
			if (x)
				sk_X509_push(c->certificates, x);
			break;
		}
		case NID_keyBag:
			info = PKCS12_SAFEBAG_get0_p8inf(bag);
			break;
		case NID_pkcs8ShroudedKeyBag:
			info = shrouded = PKCS12_decrypt_skey_ex(bag, pass, (int)strlen(pass), _SecPKCS12Context(), NULL);
			if (!info)
				return false;
			break;
		case NID_safeContentsBag:
			if (!readBags((STACK_OF(PKCS12_SAFEBAG) *)PKCS12_SAFEBAG_get0_safes(bag), pass, c))
				return false;
			break;
		}
		EVP_PKEY *key = info && c->count < 16 ? EVP_PKCS82PKEY(info) : NULL;
		if (key) {
			char *name = PKCS12_get_friendlyname(bag);
			c->labels[c->count] = name ? CFStringCreateWithCString(NULL, name, kCFStringEncodingUTF8) : NULL;
			c->keys[c->count++] = key;
			OPENSSL_free(name);
		}
		PKCS8_PRIV_KEY_INFO_free(shrouded);
	}
	return true;
}

static OSStatus importPKCS12(Import *in, CFDataRef data)
{
	char *pass = NULL;
	int length = 0;
	OSStatus status = copyPassphrase(in->parameters, &pass, &length);
	if (status)
		return status == errSecParam && !in->parameters->given ? errSecPassphraseRequired : status;
	PKCS12 *p12 = _SecPKCS12Decode(data);
	Contents c = {.certificates = sk_X509_new_null()};
	SecKeyRef made[16] = {NULL};
	if (!p12)
		status = errSecUnknownFormat;
	else if (PKCS12_mac_present(p12) && !PKCS12_verify_mac(p12, pass, length))
		status = errSecPkcs12VerifyFailure;
	else {
		STACK_OF(PKCS7) *safes = PKCS12_unpack_authsafes(p12);
		if (!safes)
			status = errSecUnknownFormat;
		for (int i = 0; i < sk_PKCS7_num(safes) && !status; i++) {
			PKCS7 *p7 = sk_PKCS7_value(safes, i);
			int kind = OBJ_obj2nid(p7->type);
			STACK_OF(PKCS12_SAFEBAG) *bags = kind == NID_pkcs7_data ? PKCS12_unpack_p7data(p7)
			    : kind == NID_pkcs7_encrypted ? PKCS12_unpack_p7encdata(p7, pass, length) : NULL;
			if (!bags || !readBags(bags, pass, &c))
				status = errSecPkcs12VerifyFailure;
			sk_PKCS12_SAFEBAG_pop_free(bags, PKCS12_SAFEBAG_free);
		}
		sk_PKCS7_pop_free(safes, PKCS7_free);
	}
	for (int i = 0; i < c.count; i++) {
		if (!status) {
			EVP_PKEY_up_ref(c.keys[i]);
			status = makeKey(in, c.keys[i], true, c.labels[i], &made[i]);
		}
	}
	/* What's returned: identities, for the keys that went to a keychain, and certificates. */
	for (int i = 0; i < sk_X509_num(c.certificates) && !status; i++) {
		X509 *x = sk_X509_value(c.certificates, i);
		SecCertificateRef certificate = certificateOf(x);
		if (!certificate)
			continue;
		status = store(in, certificate, NULL);
		CFTypeRef item = CFRetain(certificate);
		for (int k = 0; k < c.count && in->keychain && !status; k++)
			if (made[k] && X509_check_private_key(x, c.keys[k]) == 1) {
				CFRelease(item);
				item = _SecIdentityCreate(certificate, made[k]);
				CFRelease(made[k]);
				made[k] = NULL;
				break;
			}
		if (!status)
			CFArrayAppendValue(in->items, item);
		CFRelease(item);
		CFRelease(certificate);
	}
	for (int i = 0; i < c.count; i++) {
		if (made[i] && in->keychain && !status)
			CFArrayAppendValue(in->items, made[i]);
		if (made[i])
			CFRelease(made[i]);
		if (c.labels[i])
			CFRelease(c.labels[i]);
		EVP_PKEY_free(c.keys[i]);
	}
	sk_X509_pop_free(c.certificates, X509_free);
	PKCS12_free(p12);
	wipe(pass, length);
	ERR_clear_error();
	return status;
}

static OSStatus importWrapped(Import *in, const Part *part)
{
	char *pass = NULL;
	int length = 0;
	OSStatus status = copyPassphrase(in->parameters, &pass, &length);
	if (status)
		return status == errSecParam && !in->parameters->given && part->format == kSecFormatWrappedPKCS8
		    ? errSecPassphraseRequired : status;
	const unsigned char *p = CFDataGetBytePtr(part->data);
	int size = (int)CFDataGetLength(part->data);
	EVP_PKEY *key = NULL;
	status = errSecUnknownFormat;
	if (part->format == kSecFormatWrappedPKCS8) {
		X509_SIG *sealed = d2i_X509_SIG(NULL, &p, size);
		PKCS8_PRIV_KEY_INFO *info = sealed ? PKCS8_decrypt_ex(sealed, pass, length, _SecPKCS12Context(), NULL) : NULL;
		if (sealed)
			status = errSecInvalidData;
		key = info ? EVP_PKCS82PKEY(info) : NULL;
		PKCS8_PRIV_KEY_INFO_free(info);
		X509_SIG_free(sealed);
	} else if (part->format == kSecFormatWrappedOpenSSL && part->cipher) {
		unsigned char secret[EVP_MAX_KEY_LENGTH];
		unsigned char *plain = malloc(size + EVP_MAX_BLOCK_LENGTH);
		EVP_CIPHER_CTX *c = EVP_CIPHER_CTX_new();
		int n = 0, last = 0;
		status = errSecInvalidData;
		if (plain && c && EVP_BytesToKey(part->cipher, EVP_md5(), part->iv, (const unsigned char *)pass, length, 1, secret, NULL) > 0 &&
		    EVP_DecryptInit_ex(c, part->cipher, NULL, secret, part->iv) > 0 && EVP_DecryptUpdate(c, plain, &n, p, size) > 0 &&
		    EVP_DecryptFinal_ex(c, plain + n, &last) > 0) {
			CFDataRef der = CFDataCreateWithBytesNoCopy(NULL, plain, n + last, kCFAllocatorNull);
			key = readKey(der, kSecItemTypePrivateKey, kSecFormatOpenSSL, part->algorithm);
			CFRelease(der);
		}
		EVP_CIPHER_CTX_free(c);
		OPENSSL_cleanse(secret, sizeof secret);
		if (plain)
			OPENSSL_cleanse(plain, size + EVP_MAX_BLOCK_LENGTH);
		free(plain);
	} else if (part->format == kSecFormatWrappedSSH)
		key = readSSH1Private(part->data, pass, length, &status);
	wipe(pass, length);
	ERR_clear_error();
	return key ? takeKey(in, key, true) : status;
}

static OSStatus importPart(Import *in, const Part *part)
{
	switch (part->format) {
	case kSecFormatX509Cert:
	case kSecFormatPKCS7:
		return importPKCS7(in, part->data);
	case kSecFormatPKCS12:
		return importPKCS12(in, part->data);
	case kSecFormatNetscapeCertSequence:
		return importSequence(in, part->data);
	case kSecFormatRawKey:
		return takeSession(in, part->data);
	case kSecFormatWrappedPKCS8:
	case kSecFormatWrappedOpenSSL:
	case kSecFormatWrappedSSH:
		return importWrapped(in, part);
	case kSecFormatWrappedLSH:
		return errSecUnsupportedFormat;
	default: {
		EVP_PKEY *key = readKey(part->data, part->type, part->format, part->algorithm);
		return key ? takeKey(in, key, part->type == kSecItemTypePrivateKey) : part->named ? errSecInvalidKeyRef : errSecUnknownFormat;
	}
	}
}

static OSStatus import(CFDataRef data, CFStringRef name, SecExternalFormat *format, SecExternalItemType *type,
	const Parameters *p, SecKeychainRef keychain, CFArrayRef *items)
{
	if (items)
		*items = NULL;
	if (!is(data, CFDataGetTypeID()) || !CFDataGetLength(data))
		return errSecParam;
	if (p->passphrase && p->flags & kSecKeySecurePassphrase)
		return errSecParam;
	Part *parts = NULL;
	CFIndex count = readText(data, &parts);
	bool text = count > 0;
	if (!text) {
		free(parts);
		parts = calloc(1, sizeof *parts);
		if (!parts)
			return errSecAllocate;
		parts->data = CFRetain(data);
		count = 1;
	}
	CFStringRef file = NULL;
	if (name && count == 1)
		file = text && hasSuffix(name, CFSTR(".pem"))
		    ? CFStringCreateWithSubstring(NULL, name, CFRangeMake(0, CFStringGetLength(name) - 4)) : CFRetain(name);
	OSStatus status = errSecSuccess;
	for (CFIndex i = 0; i < count && !status; i++)
		if (!recognize(&parts[i], file, count == 1 && format ? *format : kSecFormatUnknown,
		        count == 1 && type ? *type : kSecItemTypeUnknown))
			status = errSecUnknownFormat;
	Import in = {p, keychain, CFArrayCreateMutable(NULL, 0, &kCFTypeArrayCallBacks), p->flags & kSecKeyImportOnlyOne ? 1 : -1};
	for (CFIndex i = 0; i < count && !status; i++)
		status = importPart(&in, &parts[i]);
	if (!status) {
		if (format)
			*format = count > 1 ? kSecFormatPEMSequence : parts[0].format;
		if (type)
			*type = count > 1 ? kSecItemTypeAggregate : parts[0].type;
		if (items)
			*items = CFRetain(in.items);
	}
	CFRelease(in.items);
	if (file)
		CFRelease(file);
	for (CFIndex i = 0; i < count; i++)
		CFRelease(parts[i].data);
	free(parts);
	return status;
}

OSStatus SecItemImport(CFDataRef importedData, CFStringRef fileNameOrExtension, SecExternalFormat *inputFormat,
	SecExternalItemType *itemType, SecItemImportExportFlags flags, const SecItemImportExportKeyParameters *keyParams,
	SecKeychainRef importKeychain, CFArrayRef *outItems)
{
	Parameters p = parameters(keyParams);
	return import(importedData, fileNameOrExtension, inputFormat, itemType, &p, importKeychain, outItems);
}

OSStatus SecKeychainItemImport(CFDataRef importedData, CFStringRef fileNameOrExtension, SecExternalFormat *inputFormat,
	SecExternalItemType *itemType, SecItemImportExportFlags flags, const SecKeyImportExportParameters *keyParams,
	SecKeychainRef importKeychain, CFArrayRef *outItems)
{
	Parameters p = olderParameters(keyParams);
	return import(importedData, fileNameOrExtension, inputFormat, itemType, &p, importKeychain, outItems);
}

/* MARK: Exporting */

static void appendDER(CFMutableDataRef out, unsigned char *der, int length)
{
	if (length > 0)
		CFDataAppendBytes(out, der, length);
	OPENSSL_clear_free(der, length > 0 ? length : 0);
}

static OSStatus exportCertificate(SecCertificateRef c, SecExternalFormat format, CFMutableDataRef out, const char **header)
{
	*header = "CERTIFICATE";
	if (format && format != kSecFormatX509Cert)
		return errSecUnsupportedFormat;
	CFDataRef der = SecCertificateCopyData(c);
	if (!der)
		return errSecUnsupportedFormat;
	CFDataAppendBytes(out, CFDataGetBytePtr(der), CFDataGetLength(der));
	CFRelease(der);
	return errSecSuccess;
}

/* The encrypted forms of a private key. `text` is set if what's made is PEM already. */
static OSStatus exportWrapped(EVP_PKEY *key, SecExternalFormat format, const Parameters *p, CFMutableDataRef out,
	const char **header, bool *text)
{
	char *pass = NULL;
	int length = 0;
	OSStatus status = copyPassphrase(p, &pass, &length);
	if (status)
		return status;
	status = errSecInternalComponent;
	if (format == kSecFormatWrappedPKCS8) {
		/* PBES2 with triple DES and SHA-1, which every reader has. */
		*header = "ENCRYPTED PRIVATE KEY";
		unsigned char iv[8];
		PKCS8_PRIV_KEY_INFO *info = EVP_PKEY2PKCS8(key);
		RAND_bytes(iv, sizeof iv);
		X509_ALGOR *scheme = PKCS5_pbe2_set_iv(EVP_des_ede3_cbc(), PKCS12_DEFAULT_ITER, NULL, 8, iv, NID_hmacWithSHA1);
		X509_SIG *sealed = info && scheme ? PKCS8_set0_pbe(pass, length, info, scheme) : NULL;
		if (!sealed)
			X509_ALGOR_free(scheme);
		unsigned char *der = NULL;
		int n = sealed ? i2d_X509_SIG(sealed, &der) : 0;
		if (n > 0)
			status = errSecSuccess;
		appendDER(out, der, n);
		X509_SIG_free(sealed);
		PKCS8_PRIV_KEY_INFO_free(info);
	} else if (format == kSecFormatWrappedOpenSSL) {
		BIO *bio = BIO_new(BIO_s_mem());
		if (bio && PEM_write_bio_PrivateKey_traditional(bio, key, EVP_des_ede3_cbc(), (const unsigned char *)pass, length, NULL, NULL) > 0) {
			char *bytes = NULL;
			long n = BIO_get_mem_data(bio, &bytes);
			CFDataAppendBytes(out, (const UInt8 *)bytes, n);
			*text = true;
			status = errSecSuccess;
		}
		BIO_free(bio);
	} else if (EVP_PKEY_get_base_id(key) == EVP_PKEY_RSA) {
		*header = "UNKNOWN";   /* (as macOS calls it) */
		appendSSH1Private(out, EVP_PKEY_get0_RSA(key), pass, length);
		status = errSecSuccess;
	} else
		status = errSecInvalidAlgorithm;
	wipe(pass, length);
	ERR_clear_error();
	return status;
}

static OSStatus exportKey(SecKeyRef ref, SecExternalFormat format, const Parameters *p, CFMutableDataRef out,
	const char **header, bool *text)
{
	SecKeyImportTraits traits = _SecKeyGetImportTraits(ref);
	EVP_PKEY *key = _SecKeyGetEVP(ref);
	if (_SecKeyIsSymmetric(ref)) {
		*header = "SYMMETRIC KEY";
		if (format && format != kSecFormatRawKey)
			return errSecUnsupportedFormat;
		if (traits.imported && !traits.extractable)
			return errSecDataNotAvailable;
		size_t n = 0;
		EVP_PKEY_get_raw_private_key(key, NULL, &n);
		CFIndex start = CFDataGetLength(out);
		CFDataIncreaseLength(out, n);
		return EVP_PKEY_get_raw_private_key(key, CFDataGetMutableBytePtr(out) + start, &n) > 0 ? errSecSuccess : errSecInternalComponent;
	}
	bool secret = _SecKeyIsPrivate(ref);
	int kind = EVP_PKEY_get_base_id(key);
	*header = kind == EVP_PKEY_RSA ? secret ? "RSA PRIVATE KEY" : "RSA PUBLIC KEY"
	    : kind == EVP_PKEY_DSA     ? secret ? "DSA PRIVATE KEY" : "DSA PUBLIC KEY"
	                               : secret ? "EC PRIVATE KEY" : "ECDSA PUBLIC KEY";
	switch (format) {
	case kSecFormatWrappedPKCS8: case kSecFormatWrappedOpenSSL: case kSecFormatWrappedSSH:
		if (!p->given)
			return errSecParam;
		if (!secret)
			return errSecInvalidKeyRef;
		if (traits.imported && !traits.extractable)
			return errSecDataNotAvailable;
		return exportWrapped(key, format, p, out, header, text);
	case kSecFormatUnknown:
		format = kSecFormatOpenSSL;
		break;
	case kSecFormatOpenSSL:
		break;
	case kSecFormatBSAFE:
		/* (macOS writes DSA keys here in a form with an algorithm number from before X9.57.) */
		if (kind != EVP_PKEY_RSA)
			return errSecUnsupportedFormat;
		break;
	case kSecFormatSSH:
		if (kind != EVP_PKEY_RSA)
			return errSecUnsupportedFormat;
		break;
	case kSecFormatSSHv2:
		if (secret || kind == EVP_PKEY_EC)
			return errSecUnsupportedFormat;
		break;
	default:
		return errSecUnsupportedFormat;
	}
	if (secret && traits.imported && !traits.extractable)
		return errSecDataNotAvailable;
	/* In the clear only if the import said so: any other private key counts as sensitive. */
	if (secret && (!traits.imported || traits.sensitive))
		return errSecPassphraseRequired;
	unsigned char *der = NULL;
	CFIndex before = CFDataGetLength(out);
	if (format == kSecFormatSSHv2)
		appendSSH2(out, key);
	else if (format == kSecFormatSSH && secret)
		appendSSH1Private(out, EVP_PKEY_get0_RSA(key), NULL, 0);
	else if (format == kSecFormatSSH) {
		const RSA *rsa = EVP_PKEY_get0_RSA(key);
		char *e = BN_bn2dec(RSA_get0_e(rsa)), *n = BN_bn2dec(RSA_get0_n(rsa)), *line = NULL;
		int size = asprintf(&line, "%d %s %s\n", RSA_bits(rsa), e, n);
		if (size > 0)
			CFDataAppendBytes(out, (const UInt8 *)line, size);
		free(line);
		OPENSSL_free(e);
		OPENSSL_free(n);
	} else if (format == kSecFormatOpenSSL) {
		int n = secret ? i2d_PrivateKey(key, &der) : i2d_PUBKEY(key, &der);
		appendDER(out, der, n);
	} else if (secret) {
		CFDataRef info = _SecKeyCopyPrivateKeyInfo(ref);
		if (info) {
			CFDataAppendBytes(out, CFDataGetBytePtr(info), CFDataGetLength(info));
			CFRelease(info);
		}
	} else {
		int n = kind == EVP_PKEY_RSA ? i2d_PublicKey(key, &der) : i2d_PUBKEY(key, &der);
		appendDER(out, der, n);
	}
	return CFDataGetLength(out) > before ? errSecSuccess : errSecInternalComponent;
}

/* The certificates of a set are in the order of their DER, as macOS writes them. */
static CFComparisonResult compareDER(const void *a, const void *b, void *context)
{
	CFDataRef x = SecCertificateCopyData((SecCertificateRef)a), y = SecCertificateCopyData((SecCertificateRef)b);
	CFIndex m = CFDataGetLength(x), n = CFDataGetLength(y);
	int order = memcmp(CFDataGetBytePtr(x), CFDataGetBytePtr(y), m < n ? m : n);
	CFRelease(x);
	CFRelease(y);
	return order < 0 || (!order && m < n) ? kCFCompareLessThan : order || m > n ? kCFCompareGreaterThan : kCFCompareEqualTo;
}

static OSStatus exportPKCS7(CFMutableArrayRef items, CFMutableDataRef out)
{
	for (CFIndex i = 0; i < CFArrayGetCount(items); i++)
		if (!is(CFArrayGetValueAtIndex(items, i), SecCertificateGetTypeID()))
			return errSecParam;
	CFArraySortValues(items, CFRangeMake(0, CFArrayGetCount(items)), compareDER, NULL);
	PKCS7 *p7 = PKCS7_new();
	OSStatus status = p7 && PKCS7_set_type(p7, NID_pkcs7_signed) && PKCS7_content_new(p7, NID_pkcs7_data)
	    ? errSecSuccess : errSecInternalComponent;
	for (CFIndex i = 0; i < CFArrayGetCount(items) && !status; i++) {
		if (!PKCS7_add_certificate(p7, _SecCertificateGetX509((SecCertificateRef)CFArrayGetValueAtIndex(items, i))))
			status = errSecInternalComponent;
	}
	if (!status) {
		PKCS7_set_detached(p7, 1);   /* certificates only: no content */
		unsigned char *der = NULL;
		int n = i2d_PKCS7(p7, &der);
		if (n <= 0)
			status = errSecInternalComponent;
		appendDER(out, der, n);
	}
	PKCS7_free(p7);
	return status;
}

static OSStatus exportPKCS12(CFArrayRef items, const Parameters *p, CFMutableDataRef out)
{
	char *pass = NULL;
	int length = 0;
	OSStatus status = copyPassphrase(p, &pass, &length);
	if (status)
		return p->given ? status : errSecPassphraseRequired;
	STACK_OF(PKCS12_SAFEBAG) *certificates = NULL, *keys = NULL;
	STACK_OF(PKCS7) *safes = NULL;
	OSSL_LIB_CTX *context = _SecPKCS12Context();
	for (CFIndex i = 0; i < CFArrayGetCount(items) && !status; i++) {
		CFTypeRef item = CFArrayGetValueAtIndex(items, i);
		PKCS12_SAFEBAG *bag = NULL;
		unsigned char id[EVP_MAX_MD_SIZE];
		unsigned int size = 0;
		if (is(item, SecCertificateGetTypeID())) {
			X509 *x = _SecCertificateGetX509((SecCertificateRef)item);
			CFStringRef name = SecCertificateCopySubjectSummary((SecCertificateRef)item);
			char text[256] = "";
			if (name) {
				CFStringGetCString(name, text, sizeof text, kCFStringEncodingUTF8);
				CFRelease(name);
			}
			bag = PKCS12_add_cert(&certificates, x);
			if (bag && *text)
				PKCS12_add_friendlyname_utf8(bag, text, -1);
			if (bag && X509_pubkey_digest(x, EVP_sha1(), id, &size))
				PKCS12_add_localkeyid(bag, id, size);
		} else if (!_SecKeyIsPrivate((SecKeyRef)item) || _SecKeyIsSymmetric((SecKeyRef)item)) {
			status = errSecParam;
			break;
		} else {
			SecKeyRef key = (SecKeyRef)item;
			SecKeyImportTraits traits = _SecKeyGetImportTraits(key);
			if (traits.imported && !traits.extractable) {
				status = errSecDataNotAvailable;
				break;
			}
			bag = PKCS12_add_key_ex(&keys, _SecKeyGetEVP(key), 0, PKCS12_DEFAULT_ITER, NID_pbe_WithSHA1And3_Key_TripleDES_CBC, pass, context, NULL);
			CFDictionaryRef attributes = SecKeyCopyAttributes(key);
			CFDataRef label = attributes ? CFDictionaryGetValue(attributes, kSecAttrApplicationLabel) : NULL;
			if (bag && label)
				PKCS12_add_localkeyid(bag, (unsigned char *)CFDataGetBytePtr(label), (int)CFDataGetLength(label));
			if (attributes)
				CFRelease(attributes);
		}
		if (!bag)
			status = errSecInternalComponent;
	}
	PKCS12 *p12 = NULL;
	if (!status) {
		bool ok = (!certificates || PKCS12_add_safe_ex(&safes, certificates, NID_pbe_WithSHA1And3_Key_TripleDES_CBC, PKCS12_DEFAULT_ITER, pass, context, NULL)) &&
		    (!keys || PKCS12_add_safe_ex(&safes, keys, -1, 0, NULL, context, NULL));
		p12 = ok ? PKCS12_add_safes_ex(safes, 0, context, NULL) : NULL;
		unsigned char *der = NULL;
		int n = p12 && PKCS12_set_mac(p12, pass, length, NULL, 0, 1, EVP_sha1()) ? i2d_PKCS12(p12, &der) : 0;
		if (n <= 0)
			status = errSecInternalComponent;
		appendDER(out, der, n);
	}
	PKCS12_free(p12);
	sk_PKCS7_pop_free(safes, PKCS7_free);
	sk_PKCS12_SAFEBAG_pop_free(certificates, PKCS12_SAFEBAG_free);
	sk_PKCS12_SAFEBAG_pop_free(keys, PKCS12_SAFEBAG_free);
	wipe(pass, length);
	ERR_clear_error();
	return status;
}

static OSStatus exportOne(CFTypeRef item, SecExternalFormat format, const Parameters *p, CFMutableDataRef out,
	const char **header, bool *text)
{
	return is(item, SecCertificateGetTypeID()) ? exportCertificate((SecCertificateRef)item, format, out, header)
	                                           : exportKey((SecKeyRef)item, format, p, out, header, text);
}

/* What's to be exported, an identity as its certificate and its key. */
static OSStatus collect(CFTypeRef item, CFMutableArrayRef items)
{
	if (is(item, SecIdentityGetTypeID())) {
		SecCertificateRef c = NULL;
		SecKeyRef k = NULL;
		OSStatus status = SecIdentityCopyCertificate((SecIdentityRef)item, &c);
		if (!status)
			status = SecIdentityCopyPrivateKey((SecIdentityRef)item, &k);
		if (!status) {
			CFArrayAppendValue(items, c);
			CFArrayAppendValue(items, k);
		}
		if (c)
			CFRelease(c);
		if (k)
			CFRelease(k);
		return status;
	}
	if (!is(item, SecCertificateGetTypeID()) && !is(item, SecKeyGetTypeID()))
		return errSecInvalidItemRef;
	CFArrayAppendValue(items, item);
	return errSecSuccess;
}

static OSStatus export(CFTypeRef what, SecExternalFormat format, SecItemImportExportFlags flags, const Parameters *p, CFDataRef *exported)
{
	if (!what || (p->passphrase && p->flags & kSecKeySecurePassphrase))
		return errSecParam;
	CFMutableArrayRef items = CFArrayCreateMutable(NULL, 0, &kCFTypeArrayCallBacks);
	CFMutableDataRef out = CFDataCreateMutable(NULL, 0);
	OSStatus status = errSecSuccess;
	if (is(what, CFArrayGetTypeID()))
		for (CFIndex i = 0; i < CFArrayGetCount(what) && !status; i++)
			status = collect(CFArrayGetValueAtIndex(what, i), items);
	else
		status = collect(what, items);
	CFIndex count = CFArrayGetCount(items);
	const char *header = "UNKNOWN";
	bool text = false;
	if (format == kSecFormatUnknown && count > 1)
		format = kSecFormatPEMSequence;
	if (status)
		;
	else if (format == kSecFormatPEMSequence) {
		text = true;
		for (CFIndex i = 0; i < count && !status; i++) {
			CFMutableDataRef one = CFDataCreateMutable(NULL, 0);
			bool never = false;
			status = exportOne(CFArrayGetValueAtIndex(items, i), kSecFormatUnknown, p, one, &header, &never);
			if (!status)
				appendText(out, header, one);
			CFRelease(one);
		}
	} else if (format == kSecFormatPKCS7) {
		header = "PKCS7";
		status = exportPKCS7(items, out);
	} else if (format == kSecFormatPKCS12) {
		header = "PKCS12";
		status = exportPKCS12(items, p, out);
	} else if (format > kSecFormatSSHv2 || format == kSecFormatNetscapeCertSequence || count != 1 ||
	    (format && (format == kSecFormatX509Cert) != is(CFArrayGetValueAtIndex(items, 0), SecCertificateGetTypeID())))
		status = errSecParam;
	else
		status = exportOne(CFArrayGetValueAtIndex(items, 0), format, p, out, &header, &text);
	if (!status && !exported)
		status = errSecParam;
	if (!status && flags & kSecItemPemArmour && !text) {
		CFMutableDataRef armoured = CFDataCreateMutable(NULL, 0);
		appendText(armoured, header, out);
		CFRelease(out);
		out = armoured;
	}
	if (!status)
		*exported = CFRetain(out);
	CFRelease(out);
	CFRelease(items);
	return status;
}

OSStatus SecItemExport(CFTypeRef secItemOrArray, SecExternalFormat outputFormat, SecItemImportExportFlags flags,
	const SecItemImportExportKeyParameters *keyParams, CFDataRef *exportedData)
{
	Parameters p = parameters(keyParams);
	return export(secItemOrArray, outputFormat, flags, &p, exportedData);
}

OSStatus SecKeychainItemExport(CFTypeRef keychainItemOrArray, SecExternalFormat outputFormat, SecItemImportExportFlags flags,
	const SecKeyImportExportParameters *keyParams, CFDataRef *exportedData)
{
	Parameters p = olderParameters(keyParams);
	return export(keychainItemOrArray, outputFormat, flags, &p, exportedData);
}
