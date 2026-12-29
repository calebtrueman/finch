/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* Web Services Core: the documents of XML-RPC and SOAP, made and read, and methods called from a server in this
   process, on the loopback. Left out, as macOS 26 has them wrong (docs/design/CORESERVICES.md): spaces beside an
   entity, characters beyond the BMP, fractions of a second, overrides for reading, invocations from a serialization,
   and one invocation used twice (which crashes). */
#import <CoreServices/CoreServices.h>
#import <Foundation/Foundation.h>
#include <arpa/inet.h>
#include <dlfcn.h>
#include <netinet/in.h>
#include <sys/socket.h>
#include <unistd.h>

#define P(...) printf(__VA_ARGS__)
#define CF(...) ((__bridge void *)(__VA_ARGS__))
#define KEY(x) ((__bridge NSString *)(x))

static NSString *
text(CFDataRef data)
{
    NSString *string = data ? [[NSString alloc] initWithData:(__bridge NSData *)data encoding:NSUTF8StringEncoding] : @"none\n";
    return [string stringByReplacingOccurrencesOfString:@"\r\n" withString:@"~\n"];
}

static void
show(const char *what, CFDataRef data)
{
    P("%s:\n%s", what, text(data).UTF8String);
    if (data)
        CFRelease(data);
}

/* A value with its types; an error's own words are the parser's, and only counted. */
static NSString *
described(id value)
{
    if ([value isKindOfClass:NSDictionary.class]) {
        NSMutableArray *parts = [NSMutableArray array];
        for (NSString *key in [[value allKeys] sortedArrayUsingSelector:@selector(compare:)])
            [parts addObject:[NSString stringWithFormat:@"%@=%@", key, [key isEqual:KEY(kWSStreamErrorMessage)] ? @"(words)" : described(value[key])]];
        return [NSString stringWithFormat:@"{%@}", [parts componentsJoinedByString:@", "]];
    }
    if ([value isKindOfClass:NSArray.class]) {
        NSMutableArray *parts = [NSMutableArray array];
        for (id each in value)
            [parts addObject:described(each)];
        return [NSString stringWithFormat:@"[%@]", [parts componentsJoinedByString:@", "]];
    }
    CFTypeRef one = CF(value);
    if (one && CFGetTypeID(one) == CFHTTPMessageGetTypeID())
        return [NSString stringWithFormat:@"response %ld", CFHTTPMessageGetResponseStatusCode((CFHTTPMessageRef)one)];
    if (one && CFGetTypeID(one) == CFTreeGetTypeID())
        return @"tree";
    if ([value isKindOfClass:NSString.class]) /* (macOS tells of a sent CR LF as two LFs) */
        value = [[value stringByReplacingOccurrencesOfString:@"\r" withString:@"\n"] stringByReplacingOccurrencesOfString:@"\n\n" withString:@"\n"];
    return value ? [NSString stringWithFormat:@"%d:%@", WSGetWSTypeIDFromCFType(one), value] : @"none";
}

static void
tell(const char *what, CFTypeRef value)
{
    P("%s: %s\n", what, described((__bridge_transfer id)value).UTF8String);
}

static CFStringRef
mine(WSProtocolHandlerRef handler, CFTypeRef value, void *info)
{
    return CFStringCreateWithFormat(NULL, NULL, CFSTR("<mine info=\"%ld\"/>"), (long)info);
}

static int port;
static NSString *reply, *request;

static void
serve(void)
{
    int server = socket(AF_INET, SOCK_STREAM, 0);
    struct sockaddr_in address = { .sin_len = sizeof(address), .sin_family = AF_INET, .sin_addr.s_addr = htonl(INADDR_LOOPBACK) };
    socklen_t length = sizeof(address);
    bind(server, (struct sockaddr *)&address, sizeof(address));
    listen(server, 5);
    getsockname(server, (struct sockaddr *)&address, &length);
    port = ntohs(address.sin_port);
    [NSThread detachNewThreadWithBlock:^{
        for (;;) {
            int client = accept(server, NULL, NULL);
            char *bytes = calloc(1, 65536);
            size_t count = 0;
            for (;;) {
                ssize_t got = read(client, bytes + count, 65535 - count);
                if (got <= 0)
                    break;
                count += (size_t)got;
                char *end = strstr(bytes, "\r\n\r\n"), *size = strcasestr(bytes, "content-length:");
                if (end && (!size || count >= (size_t)(end + 4 - bytes) + (size_t)atoi(size + 15)))
                    break;
            }
            request = @(bytes);
            NSString *answer = [request containsString:@" /moved "] ? [NSString stringWithFormat:@"HTTP/1.1 302 Found\r\nLocation: http://127.0.0.1:%d/there\r\nContent-Length: 0\r\n\r\n", port] : reply;
            if (!answer)
                sleep(3);
            write(client, answer.UTF8String, strlen(answer.UTF8String));
            close(client);
            free(bytes);
        }
    }];
}

static void
answer(int status, NSString *body)
{
    reply = [NSString stringWithFormat:@"HTTP/1.1 %d X\r\nX-Thing: y\r\nContent-Length: %lu\r\n\r\n%@", status, strlen(body.UTF8String), body];
}

/* The request's first line, its headers but Host (macOS leaves the port out) in order of their names, and its body. */
static void
asked(BOOL withBody)
{
    NSRange middle = [request rangeOfString:@"\r\n\r\n"];
    NSMutableArray *lines = [[[request substringToIndex:middle.location] componentsSeparatedByString:@"\r\n"] mutableCopy];
    P("  %s |", [lines[0] UTF8String]);
    [lines removeObjectAtIndex:0];
    for (NSString *line in [lines sortedArrayUsingSelector:@selector(compare:)])
        if (![line hasPrefix:@"Host:"])
            P(" %s |", line.UTF8String);
    P("\n");
    if (withBody)
        P("%s", text(CF([[request substringFromIndex:NSMaxRange(middle)] dataUsingEncoding:NSUTF8StringEncoding])).UTF8String);
}

static WSMethodInvocationRef
invocation(NSString *path, CFStringRef protocol)
{
    return WSMethodInvocationCreate(CF([NSURL URLWithString:[NSString stringWithFormat:@"http://127.0.0.1:%d%@", port, path]]), CFSTR("add"), protocol);
}

static void
finished(WSMethodInvocationRef ref, void *info, CFDictionaryRef result)
{
    P("called back with %ld, fault %d: %s\n", (long)info, WSMethodResultIsFault(result), described((__bridge NSDictionary *)result).UTF8String);
    CFRunLoopStop(CFRunLoopGetCurrent());
}

int
main(void)
{
    setvbuf(stdout, NULL, _IOLBF, 0);
    Dl_info info;
    dladdr((void *)WSMethodInvocationCreate, &info);
    P("%s\n", info.dli_fname);
    @autoreleasepool {
        for (id each in @[ @1, @1.5, @YES, @"s", [NSDate date], [NSData data], @[], @{}, [NSNull null], [NSURL URLWithString:@"a:b"] ])
            P("%d ", WSGetWSTypeIDFromCFType(CF(each)));
        P("\n");
        CFTypeID types[] = { CFNullGetTypeID(), CFBooleanGetTypeID(), CFNumberGetTypeID(), CFNumberGetTypeID(), CFStringGetTypeID(), CFDateGetTypeID(), CFDataGetTypeID(), CFArrayGetTypeID(), CFDictionaryGetTypeID() };
        for (int i = 0; i < 9; i++)
            P("%d ", WSGetCFTypeIDFromWSTypeID(i + 1) == types[i]);
        P("%lu %lu\n", WSGetCFTypeIDFromWSTypeID(0), WSGetCFTypeIDFromWSTypeID(10));

        NSDictionary *record = @{ KEY(kWSRecordType) : @"Point", KEY(kWSRecordNamespaceURI) : @"urn:geo", KEY(kWSRecordParameterOrder) : @[ @"y", @"x" ], @"x" : @1, @"y" : @2 };
        NSArray *cases = @[ @[ @"int", @42 ], @[ @"neg", @(INT_MIN) ], @[ @"big", @((1LL << 40) + 5) ], @[ @"real", @1.5 ], @[ @"tenth", @0.1 ], @[ @"third", @(1.0 / 3) ], @[ @"huge", @1e20 ], @[ @"yes", @YES ],
                            @[ @"no", @NO ], @[ @"text", @"a <b> & \"c\" 'd' é\t\n." ], @[ @"empty", @"" ], @[ @"date", [NSDate dateWithTimeIntervalSinceReferenceDate:0] ],
                            @[ @"data", [@"hello" dataUsingEncoding:NSUTF8StringEncoding] ], @[ @"long", [NSMutableData dataWithLength:80] ], @[ @"array", @[ @1, @"two", @[] ] ], @[ @"dict", @{ @"k" : @"v" } ],
                            @[ @"none", @{} ], @[ @"record", record ], @[ @"untyped", @{ KEY(kWSRecordParameterOrder) : @[ @"q", @"p" ], @"p" : @1, @"q" : @2 } ], @[ @"url", [NSURL URLWithString:@"http://a/b"] ] ];
        NSMutableDictionary *parameters = [NSMutableDictionary dictionary];
        NSMutableArray *order = [NSMutableArray array];
        for (NSArray *each in cases) {
            parameters[each[0]] = each[1];
            [order addObject:each[0]];
        }
        [order addObject:@"missing"];

        for (id protocol in @[ KEY(kWSXMLRPCProtocol), KEY(kWSSOAP1999Protocol), KEY(kWSSOAP2001Protocol) ]) {
            WSProtocolHandlerRef handler = WSProtocolHandlerCreate(NULL, CF(protocol));
            P("== %s %d\n", [protocol UTF8String], CFGetTypeID(handler) == WSProtocolHandlerGetTypeID());
            show("request", WSProtocolHandlerCopyRequestDocument(handler, CFSTR("do.It"), CF(parameters), CF(order), NULL));
            show("no order", WSProtocolHandlerCopyRequestDocument(handler, CFSTR("m"), CF(@{ @"x" : @1 }), NULL, NULL));
            show("no parameters", WSProtocolHandlerCopyRequestDocument(handler, CFSTR("m"), NULL, NULL, NULL));
            NSDictionary *context = @{ @"/WSMethodName" : @"m", KEY(kWSSOAPMethodNamespaceURI) : @"urn:x" };
            show("reply", WSProtocolHandlerCopyReplyDocument(handler, CF(context), CF(@{ @"q" : @[ @1, @2 ] })));
            show("empty reply", WSProtocolHandlerCopyReplyDocument(handler, CF(@{ @"/WSMethodName" : @"m" }), NULL));
            for (NSDictionary *fault in @[ @{}, @{ KEY(kWSFaultCode) : @4, KEY(kWSFaultString) : @"bad", KEY(kWSFaultExtra) : @"more" } ]) {
                CFDataRef made = WSProtocolHandlerCopyFaultDocument(handler, CF(context), CF(fault));
                tell("fault read", WSProtocolHandlerCopyReplyDictionary(handler, CFSTR("m"), made));
                show("fault", made);
            }
            NSDictionary *plain = @{ @"i" : @42, @"d" : @1.5, @"b" : @YES, @"s" : @"text", @"t" : parameters[@"date"], @"x" : parameters[@"data"], @"a" : @[ @1, @"two" ], @"o" : @{ @"k" : @"v" }, @"e" : @"" };
            CFDataRef made = WSProtocolHandlerCopyRequestDocument(handler, CFSTR("do.It"), CF(plain), CF(@[ @"i", @"d", @"b", @"s", @"t", @"x", @"a", @"o", @"e" ]), NULL);
            tell("request read", WSProtocolHandlerCopyRequestDictionary(handler, made));
            tell("not XML", WSProtocolHandlerCopyReplyDictionary(handler, CFSTR("m"), CF([@"<junk" dataUsingEncoding:NSUTF8StringEncoding])));
            tell("another document", WSProtocolHandlerCopyReplyDictionary(handler, CFSTR("m"), CF([@"<junk/>" dataUsingEncoding:NSUTF8StringEncoding])));
            tell("no property", WSProtocolHandlerCopyProperty(handler, CFSTR("zip")));
            WSProtocolHandlerSetProperty(handler, CFSTR("zip"), CFSTR("zap"));
            tell("property", WSProtocolHandlerCopyProperty(handler, CFSTR("zip")));
            WSProtocolHandlerSetProperty(handler, kWSSOAPMethodNamespaceURI, CFSTR("urn:p"));
            WSProtocolHandlerSetProperty(handler, kWSSOAPMessageHeaders, CF(@[ @"<a/>", @"<b/>" ]));
            WSClientContext five = { .info = (void *)5 };
            WSProtocolHandlerSetSerializationOverride(handler, CFNumberGetTypeID(), mine, &five);
            show("own", WSProtocolHandlerCopyRequestDocument(handler, CFSTR("m"), CF(@{ @"x" : @1, @"y" : @[ @2 ] }), CF(@[ @"x", @"y" ]), NULL));
        }
        P("another protocol %d none %d\n", WSProtocolHandlerCreate(NULL, CFSTR("zip")) != NULL, WSProtocolHandlerCreate(NULL, NULL) != NULL);

        P("== replies\n");
        WSProtocolHandlerRef rpc = WSProtocolHandlerCreate(NULL, kWSXMLRPCProtocol), soap = WSProtocolHandlerCreate(NULL, kWSSOAP2001Protocol);
        for (NSString *value in @[ @"<int>7</int>", @"<i4>-7</i4>", @"", @" x y ", @"<string> x y </string>", @"<string></string>", @"<dateTime.iso8601>19980717T14:08:55</dateTime.iso8601>",
                                   @"<dateTime.iso8601>19980717T14:08:55Z</dateTime.iso8601>", @"<boolean>0</boolean>", @"<boolean>1</boolean>", @"<double>-1.5e3</double>", @"<zip>9</zip>", @"<i8>9</i8>", @"<int>x</int>",
                                   @"<array><data><value>a</value><value><array><data/></array></value><value><string/></value></data></array>", @"<base64>aGVs\nbG8=</base64>", @"<struct></struct>",
                                   @"<struct><member><name>a</name><value><int>1</int></value></member><member><name>b</name><value></value></member></struct>" ])
            tell(value.UTF8String, WSProtocolHandlerCopyReplyDictionary(rpc, CFSTR("m"), CF([[NSString stringWithFormat:@"<?xml version=\"1.0\"?><methodResponse><params><param><value>%@</value></param></params></methodResponse>", value] dataUsingEncoding:NSUTF8StringEncoding])));
        for (NSString *body in @[ @"<methodResponse/>", @"<methodResponse><params/></methodResponse>", @"<methodResponse><params><param><value>1</value></param><param><value>2</value></param></params></methodResponse>" ])
            tell(body.UTF8String, WSProtocolHandlerCopyReplyDictionary(rpc, CFSTR("m"), CF([body dataUsingEncoding:NSUTF8StringEncoding])));
        tell("nothing", WSProtocolHandlerCopyReplyDictionary(rpc, CFSTR("m"), CF([NSData data])));
        for (NSString *body in @[ @"", @"<mResponse/>", @"<zResponse><a>5</a></zResponse>", @"<mResponse><Result>5</Result></mResponse>", @"<r:mResponse xmlns:r=\"u\"><a xsi:type=\"xsd:int\">5</a><b><k>1</k><l>2</l></b></r:mResponse>",
                                  @"<mResponse><d xsi:type=\"n:Array\" n:arrayType=\"xsd:int[2]\"><i>1</i><i/></d><f xsi:type=\"xsd:float\">2.5</f><g xsi:type=\"xsd:boolean\">1</g><h xsi:nil=\"true\"/><j xsi:type=\"xsd:long\">9999999999</j></mResponse>",
                                  @"<mResponse><a xsi:type=\"xsd:int\">q</a><b xsi:type=\"xsd:date\">2001-02-03</b><c xsi:type=\"xsd:dateTime\">2001-02-03T04:05:06+01:00</c><d xsi:type=\"xsd:unknown\">u</d><e xsi:type=\"xsd:decimal\">1.25</e></mResponse>",
                                  @"<mResponse><m href=\"#id1\"/><n>1</n><n>2</n></mResponse><multi id=\"id1\" xsi:type=\"xsd:string\">there</multi>",
                                  @"<e:Fault><faultcode>e:Server</faultcode><faultstring>boom</faultstring><detail><x>1</x></detail></e:Fault>" ])
            tell(body.UTF8String, WSProtocolHandlerCopyReplyDictionary(soap, CFSTR("m"), CF([[NSString stringWithFormat:@"<?xml version=\"1.0\"?><e:Envelope xmlns:e=\"http://schemas.xmlsoap.org/soap/envelope/\" xmlns:n=\"http://schemas.xmlsoap.org/soap/encoding/\" xmlns:xsi=\"http://www.w3.org/2001/XMLSchema-instance\" xmlns:xsd=\"http://www.w3.org/2001/XMLSchema\"><e:Body>%@</e:Body></e:Envelope>", body] dataUsingEncoding:NSUTF8StringEncoding])));

        P("== invocations\n");
        serve();
        NSString *three = @"<?xml version=\"1.0\"?><methodResponse><params><param><value><i4>3</i4></value></param></params></methodResponse>";
        NSString *sum = @"<?xml version=\"1.0\"?><e:Envelope xmlns:e=\"http://schemas.xmlsoap.org/soap/envelope/\" xmlns:xsi=\"http://www.w3.org/2001/XMLSchema-instance\" xmlns:xsd=\"http://www.w3.org/2001/XMLSchema\"><e:Body><r:addResponse xmlns:r=\"urn:calc\"><sum xsi:type=\"xsd:int\">3</sum><other>x</other></r:addResponse></e:Body></e:Envelope>";
        WSMethodInvocationRef call = invocation(@"/path?q", kWSXMLRPCProtocol);
        CFArrayRef names = (CFArrayRef)CFSTR("");
        P("type %d nothing %d", CFGetTypeID(call) == WSMethodInvocationGetTypeID(), WSMethodInvocationCopyParameters(call, &names) == NULL);
        P(" order %d another protocol %d\n", names == NULL, invocation(@"/", CFSTR("zip")) != NULL);
        WSMethodInvocationSetParameters(call, CF(@{ @"a" : @1, @"b" : @2 }), CF(@[ @"b", @"a" ]));
        tell("parameters", WSMethodInvocationCopyParameters(call, &names));
        tell("order", names);
        for (id key in @[ KEY(kWSDebugIncomingBody), KEY(kWSDebugIncomingHeaders), KEY(kWSDebugOutgoingBody) ])
            WSMethodInvocationSetProperty(call, CF(key), kCFBooleanTrue);
        WSMethodInvocationSetProperty(call, kWSHTTPExtraHeaders, CF(@{ @"X-Mine" : @"1" }));
        tell("property", WSMethodInvocationCopyProperty(call, kWSHTTPExtraHeaders));
        P("%s", [text(WSMethodInvocationCopySerialization(call)) stringByReplacingOccurrencesOfString:[NSString stringWithFormat:@":%d", port] withString:@":port"].UTF8String);
        P("not a serialization %d\n", WSMethodInvocationCreateFromSerialization(CF([@"x" dataUsingEncoding:NSUTF8StringEncoding])) != NULL);
        answer(200, three);
        tell("result", WSMethodInvocationInvoke(call));
        asked(YES);

        call = invocation(@"/path", kWSSOAP2001Protocol);
        WSMethodInvocationSetProperty(call, kWSSOAPMethodNamespaceURI, CFSTR("urn:calc"));
        WSMethodInvocationSetProperty(call, kWSHTTPExtraHeaders, CF(@{ @"SOAPAction" : @"urn:act" }));
        WSMethodInvocationSetProperty(call, kWSSOAPMessageHeaders, CFSTR("<h>1</h>"));
        WSMethodInvocationSetProperty(call, kWSMethodInvocationResultParameterName, CFSTR("sum"));
        WSMethodInvocationSetParameters(call, CF(@{ @"a" : @1 }), NULL);
        answer(200, sum);
        tell("SOAP", WSMethodInvocationInvoke(call));
        asked(YES);

        tell("moved", WSMethodInvocationInvoke(invocation(@"/moved", kWSSOAP2001Protocol)));
        asked(NO);
        answer(200, @"nothing");
        tell("not XML", WSMethodInvocationInvoke(invocation(@"/", kWSXMLRPCProtocol)));
        answer(500, @"nothing");
        tell("500", WSMethodInvocationInvoke(invocation(@"/", kWSXMLRPCProtocol)));
        answer(200, three);
        call = invocation(@"/", kWSXMLRPCProtocol);
        WSMethodInvocationSetProperty(call, kWSHTTPVersion, kCFHTTPVersion1_0);
        tell("HTTP 1.0", WSMethodInvocationInvoke(call));
        asked(NO);
        call = invocation(@"/", kWSXMLRPCProtocol);
        CFHTTPMessageRef message = CFHTTPMessageCreateRequest(NULL, CFSTR("POST"), CF([NSURL URLWithString:[NSString stringWithFormat:@"http://127.0.0.1:%d/own", port]]), kCFHTTPVersion1_1);
        CFHTTPMessageSetHeaderFieldValue(message, CFSTR("User-Agent"), CFSTR("me"));
        WSMethodInvocationSetProperty(call, kWSHTTPMessage, message);
        tell("own message", WSMethodInvocationInvoke(call));
        asked(NO);

        WSClientContext nine = { .info = (void *)9 };
        call = invocation(@"/", kWSXMLRPCProtocol);
        WSMethodInvocationSetCallBack(call, finished, &nine);
        WSMethodInvocationScheduleWithRunLoop(call, CFRunLoopGetCurrent(), kCFRunLoopDefaultMode);
        CFRunLoopRunInMode(kCFRunLoopDefaultMode, 10, false);
        WSMethodInvocationUnscheduleFromRunLoop(call, CFRunLoopGetCurrent(), kCFRunLoopDefaultMode);

        tell("refused", WSMethodInvocationInvoke(WSMethodInvocationCreate(CF([NSURL URLWithString:@"http://127.0.0.1:1/"]), CFSTR("add"), kWSXMLRPCProtocol)));
        reply = nil;
        call = invocation(@"/", kWSXMLRPCProtocol);
        WSMethodInvocationSetProperty(call, kWSMethodInvocationTimeoutValue, CF(@1));
        tell("too late", WSMethodInvocationInvoke(call));
        P("fault %d %d\n", WSMethodResultIsFault(CF(@{ @"/kWSResultIsFault" : @YES })), WSMethodResultIsFault(CF(@{ KEY(kWSFaultString) : @"x" })));
    }
    return 0;
}
