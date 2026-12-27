/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* NTLM sign-in for NSURLSession (NSURLSessionNTLM.m), private to Foundation. */
#import <Foundation/Foundation.h>

/* The Authorization values, "NTLM ..." and all. */
__attribute__((visibility("hidden"))) NSString *ntlm_hello(void);
/* The answer to a server's challenge (its header's base64 part); nil if it isn't one. A user may be
   DOMAIN\user. */
__attribute__((visibility("hidden"))) NSString *ntlm_answer(NSString *challenge, NSString *user, NSString *password);
