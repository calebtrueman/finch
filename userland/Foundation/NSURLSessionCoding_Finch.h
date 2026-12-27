/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* Bodies sent compressed (Content-Encoding), undone as they arrive (NSURLSessionCoding.m). */
#import <Foundation/Foundation.h>

typedef struct BodyDecoder BodyDecoder;

/* What undoes a response's coding, or NULL when its body is to be left as it is. *outType is set
   when the body is a gzip file to keep, whatever type the server gave it. */
__attribute__((visibility("hidden"))) BodyDecoder *body_decoder_create(NSHTTPURLResponse *response, NSURL *url, NSString **outType);
/* Decode more of the body, giving what comes out to emit. NO: it isn't in its coding at all. */
__attribute__((visibility("hidden"))) BOOL body_decoder_feed(BodyDecoder *d, const void *p, size_t n,
                                                             void (^emit)(const void *p, size_t n));
__attribute__((visibility("hidden"))) void body_decoder_free(BodyDecoder *d);

/* Accept-Language as macOS makes it of the user's first language. */
__attribute__((visibility("hidden"))) NSString *accept_language(void);
