/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* A key and a self-signed certificate for 127.0.0.1, made afresh for each run, as DER. */
#include <openssl/evp.h>
#include <openssl/rsa.h>
#include <openssl/x509.h>
#include <openssl/x509v3.h>
#include <stdint.h>

int finch_test_make_identity(unsigned char **key, int *keyLength, unsigned char **certificate, int *certificateLength)
{
	EVP_PKEY *pair = EVP_RSA_gen(2048);
	X509 *x509 = X509_new();
	if (!pair || !x509)
		return -1;
	X509_set_version(x509, 2);
	ASN1_INTEGER_set(X509_get_serialNumber(x509), 1);
	X509_gmtime_adj(X509_getm_notBefore(x509), -3600);
	X509_gmtime_adj(X509_getm_notAfter(x509), 86400);
	X509_set_pubkey(x509, pair);
	X509_NAME *name = X509_get_subject_name(x509);
	X509_NAME_add_entry_by_txt(name, "CN", MBSTRING_ASC, (const unsigned char *)"Network test", -1, -1, 0);
	X509_set_issuer_name(x509, name);
	X509_EXTENSION *extension = X509V3_EXT_conf_nid(NULL, NULL, NID_subject_alt_name, "IP:127.0.0.1");
	X509_add_ext(x509, extension, -1);
	X509_EXTENSION_free(extension);
	if (!X509_sign(x509, pair, EVP_sha256()))
		return -1;
	*key = NULL;
	*certificate = NULL;
	*keyLength = i2d_PrivateKey(pair, key);
	*certificateLength = i2d_X509(x509, certificate);
	X509_free(x509);
	EVP_PKEY_free(pair);
	return *keyLength > 0 && *certificateLength > 0 ? 0 : -1;
}
