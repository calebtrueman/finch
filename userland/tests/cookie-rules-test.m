/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Which cookies a site may set, for whom, and who gets them back: domains the site isn't in, names people register
 * domains under, addresses, the prefixes of cookies' names, secure ones, and paths. Nothing is loaded, and each cookie
 * goes into a storage of its own in memory.
 */
#import <Foundation/Foundation.h>

static NSHTTPCookieStorage *
storage(void)
{
    return [NSURLSessionConfiguration ephemeralSessionConfiguration].HTTPCookieStorage;
}

static void
kept(NSString *site, NSArray<NSHTTPCookie *> *cookies)
{
    NSURL *url = [NSURL URLWithString:site];
    NSHTTPCookieStorage *from = storage(), *plain = storage();
    [from setCookies:cookies forURL:url mainDocumentURL:nil];
    for (NSHTTPCookie *c in cookies)
        [plain setCookie:c];
    NSHTTPCookie *c = cookies.firstObject;
    printf(": %s %s%s; kept %lu, without the site %lu; back to", c.domain.UTF8String ?: "none", c.path.UTF8String ?: "",
           c.secure ? " secure" : "", from.cookies.count, plain.cookies.count);
    for (NSString *to in @[ site, @"https://example.com/", @"https://a.example.com/x/y", @"http://www.example.com/x", @"https://other.co.uk/", @"https://x.github.io/" ])
        printf(" %lu", [from cookiesForURL:[NSURL URLWithString:to]].count);
    printf(" / %lu\n", [plain cookiesForURL:url].count);
}

static void
header(NSString *site, NSString *line)
{
    printf("%s | %s", site.UTF8String, line.UTF8String);
    kept(site, [NSHTTPCookie cookiesWithResponseHeaderFields:@{ @"Set-Cookie" : line } forURL:[NSURL URLWithString:site]]);
}

int
main(void)
{
    @autoreleasepool {
        NSArray *lines = @[
            @"a=1", @"a=1; Domain=co.uk", @"a=1; Domain=.shop.co.uk", @"a=1; Domain=github.io", @"a=1; Domain=com", @"a=1; Domain=example.com",
            @"a=1; Domain=other.com", @"a=1; Domain=ww.example.com", @"__Host-a=1; Secure; Path=/", @"__Host-a=1; Path=/",
            @"__Host-a=1; Secure; Path=/; Domain=example.com", @"__Host-a=1; Secure", @"__Secure-a=1; Secure", @"__Secure-a=1", @"__host-a=1",
            @"a=1; Secure", @"a=1; Path=b", @"a=1; Path=", @"a=1; Path=/other", @"a=1; Domain=", @"a=1; Domain=.", @"a=1; Domain=example.com.",
            @"a=1; Domain=EXAMPLE.com", @"a=1; Max-Age=0", @"a=b=c==; path=/", @"a=\"x y\"; path=/", @"a", @"=v"
        ];
        for (NSString *site in @[ @"https://www.shop.co.uk/a/b", @"https://user.github.io/", @"https://WWW.Example.com/x/y", @"http://www.example.com/x", @"https://example.com/" ])
            for (NSString *line in lines)
                header(site, line);
        header(@"https://a.b.example.com/p/q", @"a=1; Domain=b.example.com");
        header(@"https://a.b.example.com/p/q", @"a=1; Domain=x.a.b.example.com");
        header(@"https://badexample.com/", @"a=1; Domain=example.com");
        header(@"https://github.io/", @"a=1; Domain=github.io");
        header(@"https://co.uk/", @"a=1; Domain=co.uk");
        for (NSString *line in @[ @"a=1", @"a=1; Domain=localhost", @"a=1; Domain=.localhost", @"a=1; Secure" ])
            header(@"http://localhost/", line);
        header(@"http://x.local/", @"a=1; Domain=local");
        header(@"http://a.intranet/", @"a=1; Domain=intranet");
        for (NSString *line in @[ @"a=1", @"a=1; Domain=127.0.0.1", @"a=1; Domain=0.0.1", @"a=1; Secure" ])
            header(@"http://127.0.0.1/", line);
        header(@"http://[::1]/", @"a=1");
        header(@"http://[::1]/", @"a=1; Domain=[::1]");
        printf("made from properties\n");
        for (NSArray *made in @[ @[ @"example.com", @"/", @"a" ], @[ @".example.com", @"/", @"a" ], @[ @"www.example.com", @"/", @"a" ], @[ @"com", @"/", @"a" ],
                                 @[ @".com", @"/", @"a" ], @[ @"other.com", @"/", @"a" ], @[ @"www.example.com", @"/", @"__Host-a" ] ]) {
            printf("%s %s", [made[2] UTF8String], [made[0] UTF8String]);
            NSHTTPCookie *c = [NSHTTPCookie cookieWithProperties:@{ NSHTTPCookieDomain : made[0], NSHTTPCookiePath : made[1], NSHTTPCookieName : made[2], NSHTTPCookieValue : @"1" }];
            kept(@"https://www.example.com/", c ? @[ c ] : @[]);
        }
    }
    return 0;
}
