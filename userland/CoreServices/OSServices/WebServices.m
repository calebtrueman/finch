/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* Web Services Core: remote methods called with XML-RPC and SOAP 1.1 over HTTP. WSProtocolHandler makes and reads
   the documents, WSMethodInvocation sends one and hands out the reply. */
#import <CFNetwork/CFNetwork.h>
#import <CoreFoundation/CFRuntime.h>
#import <Foundation/Foundation.h>
#import <OSServices/WSMethodInvocation.h>
#import <OSServices/WSProtocolHandler.h>
#import <OSServices/WSTypes.h>

typedef NS_ENUM(int, Kind) { kindRPC, kindSOAP1999, kindSOAP2001 };

#define NEWLINE @"\r\n"
#define ENVELOPE @"http://schemas.xmlsoap.org/soap/envelope/"
#define ENCODING @"http://schemas.xmlsoap.org/soap/encoding/"

static NSString *const methodNameKey = @"/WSMethodName", *const parametersKey = @"/WSMethodParameters", *const orderKey = @"/WSMethodParameterOrder";
static NSString *const isFaultKey = @"/kWSResultIsFault";

/* What a program gave to write its own types, or to read those of a service. */
@interface _FinchWSOverride : NSObject {
@public
    void *function;
    WSClientContext context;
    CFTypeID type;
    NSString *space, *name;
}
- (instancetype)initWithFunction:(void *)value context:(WSClientContext *)given;
@end

@implementation _FinchWSOverride
- (instancetype)initWithFunction:(void *)value context:(WSClientContext *)given
{
    if ((self = [super init])) {
        function = value;
        if (given) {
            context = *given;
            if (context.retain)
                context.info = context.retain(context.info);
        }
    }
    return self;
}

- (void)dealloc
{
    if (context.release)
        context.release(context.info);
    [space release];
    [name release];
    [super dealloc];
}
@end

struct OpaqueWSProtocolHandlerRef {
    CFRuntimeBase base;
    Kind kind;
    CFTypeRef owner; /* what an override is told: the handler, or the invocation it belongs to (not retained) */
    NSMutableDictionary *properties;
    NSMutableArray<_FinchWSOverride *> *writers, *readers;
};

struct OpaqueWSMethodInvocationRef {
    CFRuntimeBase base;
    NSURL *url;
    NSString *method, *protocol;
    NSDictionary *parameters;
    NSArray *order;
    WSProtocolHandlerRef handler; /* has the properties */
    _FinchWSOverride *callback;
    /* While it runs: */
    CFReadStreamRef stream;
    CFRunLoopTimerRef timer;
    NSMutableData *received;
    CFHTTPMessageRef request;
    NSData *document;
    NSURL *target; /* after a redirect */
    int hops;
    CFMutableArrayRef loops; /* each a run loop and a mode, for the next request after a redirect */
    NSDictionary *result;
};

static void
handlerFinalize(CFTypeRef value)
{
    WSProtocolHandlerRef handler = (WSProtocolHandlerRef)value;
    [handler->properties release];
    [handler->writers release];
    [handler->readers release];
}

static void stop(WSMethodInvocationRef invocation);

static void
invocationFinalize(CFTypeRef value)
{
    WSMethodInvocationRef invocation = (WSMethodInvocationRef)value;
    stop(invocation);
    [invocation->url release];
    [invocation->method release];
    [invocation->protocol release];
    [invocation->parameters release];
    [invocation->order release];
    [invocation->callback release];
    [invocation->result release];
    if (invocation->loops)
        CFRelease(invocation->loops);
    if (invocation->handler)
        CFRelease(invocation->handler);
}

static CFStringRef
invocationDescription(CFTypeRef value)
{
    WSMethodInvocationRef invocation = (WSMethodInvocationRef)value;
    return CFStringCreateWithFormat(NULL, NULL, CFSTR("WSMethodInvocation{%ld} [%@] [%@]"), (long)CFGetRetainCount(value), invocation->url, invocation->method);
}

static const CFRuntimeClass handlerClass = { .className = "OpaqueWSProtocolHandlerRef", .finalize = handlerFinalize };
static const CFRuntimeClass invocationClass = { .className = "WSMethodInvocation", .finalize = invocationFinalize, .copyDebugDesc = invocationDescription };

CFTypeID
WSProtocolHandlerGetTypeID(void)
{
    static CFTypeID type;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ type = _CFRuntimeRegisterClass(&handlerClass); });
    return type;
}

CFTypeID
WSMethodInvocationGetTypeID(void)
{
    static CFTypeID type;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ type = _CFRuntimeRegisterClass(&invocationClass); });
    return type;
}

#pragma mark Types

WSTypeID
WSGetWSTypeIDFromCFType(CFTypeRef ref)
{
    if (!ref || ref == kCFNull)
        return eWSNullType;
    CFTypeID type = CFGetTypeID(ref);
    if (type == CFBooleanGetTypeID())
        return eWSBooleanType;
    if (type == CFNumberGetTypeID())
        return CFNumberIsFloatType(ref) ? eWSDoubleType : eWSIntegerType;
    if (type == CFStringGetTypeID())
        return eWSStringType;
    if (type == CFDateGetTypeID())
        return eWSDateType;
    if (type == CFDataGetTypeID())
        return eWSDataType;
    if (type == CFArrayGetTypeID())
        return eWSArrayType;
    if (type == CFDictionaryGetTypeID())
        return eWSDictionaryType;
    return eWSUnknownType;
}

CFTypeID
WSGetCFTypeIDFromWSTypeID(WSTypeID typeID)
{
    switch (typeID) {
    case eWSNullType: return CFNullGetTypeID();
    case eWSBooleanType: return CFBooleanGetTypeID();
    case eWSIntegerType:
    case eWSDoubleType: return CFNumberGetTypeID();
    case eWSStringType: return CFStringGetTypeID();
    case eWSDateType: return CFDateGetTypeID();
    case eWSDataType: return CFDataGetTypeID();
    case eWSArrayType: return CFArrayGetTypeID();
    case eWSDictionaryType: return CFDictionaryGetTypeID();
    default: return 0;
    }
}

#pragma mark Writing

static NSString *
escaped(NSString *text)
{
    NSMutableString *result = [NSMutableString string];
    for (NSUInteger i = 0; i < text.length; i++) {
        UTF32Char c = [text characterAtIndex:i];
        if (CFStringIsSurrogateHighCharacter(c) && i + 1 < text.length && CFStringIsSurrogateLowCharacter([text characterAtIndex:i + 1]))
            c = CFStringGetLongCharacterForSurrogatePair(c, [text characterAtIndex:++i]);
        switch (c) {
        case '<': [result appendString:@"&lt;"]; break;
        case '>': [result appendString:@"&gt;"]; break;
        case '&': [result appendString:@"&amp;"]; break;
        case '"': [result appendString:@"&quot;"]; break;
        default:
            if (c >= 0x7f)
                [result appendFormat:@"&#x%04X;", (unsigned)c];
            else if (c >= ' ' || c == '\t' || c == '\n' || c == '\r')
                [result appendFormat:@"%c", (char)c];
        }
    }
    return result;
}

static NSString *
timestamp(NSDate *date, const char *format)
{
    time_t seconds = (time_t)floor(date.timeIntervalSince1970);
    struct tm parts;
    char text[40];
    gmtime_r(&seconds, &parts);
    strftime(text, sizeof(text), format, &parts);
    return @(text);
}

static NSString *
base64(NSData *data, NSUInteger width, NSString *indent)
{
    NSString *all = [data base64EncodedStringWithOptions:0];
    NSMutableArray *lines = [NSMutableArray array];
    for (NSUInteger i = 0; i < all.length; i += width)
        [lines addObject:[indent stringByAppendingString:[all substringWithRange:NSMakeRange(i, MIN(width, all.length - i))]]];
    return [lines componentsJoinedByString:@"\n"];
}

static NSString *
coerced(id value)
{
    if (value == (id)kCFNull)
        return @"null";
    if ([value isKindOfClass:NSURL.class])
        return [value absoluteString];
    return [value description];
}

static void
line(NSMutableString *text, int indent, NSString *content)
{
    [text appendFormat:@"%*s%@" NEWLINE, indent, "", content];
}

static NSString *
overridden(WSProtocolHandlerRef handler, id value)
{
    CFTypeID type = CFGetTypeID(value);
    for (_FinchWSOverride *each in handler->writers.reverseObjectEnumerator)
        if (each->type == type) {
            CFStringRef made = ((WSProtocolHandlerSerializationProcPtr)each->function)((WSProtocolHandlerRef)handler->owner, value, each->context.info);
            if (made)
                return [(NSString *)made autorelease];
        }
    return nil;
}

static int
integer(id value)
{
    long long number = 0;
    CFNumberGetValue((CFNumberRef)value, kCFNumberLongLongType, &number);
    return (int)number;
}

/* The names in a record's order, or all but the keys that say what it is. */
static NSArray *
members(NSDictionary *value)
{
    NSArray *order = value[(id)kWSRecordParameterOrder];
    if ([order isKindOfClass:NSArray.class])
        return order;
    NSMutableArray *names = [NSMutableArray array];
    for (id name in value)
        if (![name isEqual:(id)kWSRecordType] && ![name isEqual:(id)kWSRecordNamespaceURI])
            [names addObject:name];
    return names;
}

static void
writeRPC(WSProtocolHandlerRef handler, NSMutableString *text, int n, id value)
{
    NSString *own = value ? overridden(handler, value) : nil;
    if (own) {
        line(text, n, own);
        return;
    }
    switch (WSGetWSTypeIDFromCFType(value)) {
    case eWSBooleanType:
        line(text, n, [NSString stringWithFormat:@"<boolean>%d</boolean>", [value boolValue]]);
        break;
    case eWSIntegerType:
        line(text, n, [NSString stringWithFormat:@"<i4>%d</i4>", integer(value)]);
        break;
    case eWSDoubleType:
        line(text, n, [NSString stringWithFormat:@"<double>%g</double>", [value doubleValue]]);
        break;
    case eWSStringType:
        line(text, n, [NSString stringWithFormat:@"<string>%@</string>", escaped(value)]);
        break;
    case eWSDateType:
        line(text, n, [NSString stringWithFormat:@"<dateTime.iso8601>%@</dateTime.iso8601>", timestamp(value, "%Y%m%dT%H:%M:%SZ")]);
        break;
    case eWSDataType:
        line(text, n, @"<base64>");
        if ([value length])
            line(text, 0, base64(value, 44, @"\t\t\t\t"));
        line(text, n, @"</base64>");
        break;
    case eWSArrayType:
        line(text, n, @"<array>");
        line(text, n + 2, @"<data>");
        for (id each in value) {
            line(text, n + 4, @"<value>");
            writeRPC(handler, text, n + 6, each);
            line(text, n + 4, @"</value>");
        }
        line(text, n + 2, @"</data>");
        line(text, n, @"</array>");
        break;
    case eWSDictionaryType:
        line(text, n, @"<struct>");
        for (id name in members(value)) {
            line(text, n + 2, @"<member>");
            line(text, n + 4, [NSString stringWithFormat:@"<name>%@</name>", escaped([name description])]);
            line(text, n + 6, @"<value>");
            writeRPC(handler, text, n + 8, value[name] ?: @"");
            line(text, n + 6, @"</value>");
            line(text, n + 2, @"</member>");
        }
        line(text, n, @"</struct>");
        break;
    default:
        line(text, n, [NSString stringWithFormat:@"<!-- Unknown CFType (%lu) for parameter - trying string coercion -->", CFGetTypeID(value ?: (id)kCFNull)]);
        line(text, n, [NSString stringWithFormat:@"<string>%@</string>", escaped(coerced(value ?: (id)kCFNull))]);
    }
}

static void
writeSOAP(WSProtocolHandlerRef handler, NSMutableString *text, int n, NSString *name, id value)
{
    BOOL old = handler->kind == kindSOAP1999;
    NSString *own = value ? overridden(handler, value) : nil;
    if (own) {
        line(text, n, own);
        return;
    }
    NSString *type = nil, *content = nil;
    switch (WSGetWSTypeIDFromCFType(value)) {
    case eWSNullType:
        line(text, n, [NSString stringWithFormat:@"<%@ xsi:type=\"nil\"/>", name]);
        return;
    case eWSBooleanType:
        type = @"boolean", content = [value boolValue] ? @"true" : @"false";
        break;
    case eWSIntegerType:
        type = @"int", content = [NSString stringWithFormat:@"%d", integer(value)];
        break;
    case eWSDoubleType:
        type = @"double", content = [NSString stringWithFormat:@"%.8g", [value doubleValue]];
        break;
    case eWSStringType:
        type = @"string", content = escaped(value);
        break;
    case eWSDateType:
        type = old ? @"timeInstant" : @"dateTime", content = timestamp(value, "%Y-%m-%dT%H:%M:%SZ");
        break;
    case eWSDataType:
        type = old ? @"base64" : @"base64Binary", content = base64(value, 56, @"\t\t");
        break;
    case eWSArrayType: {
        line(text, n, [NSString stringWithFormat:@"<%@ SOAP-ENC:arrayType=\"xsd:%@[%lu]\" xsi:type=\"SOAP-ENC:Array\">", name, old ? @"ur-type" : @"anyType", [value count]]);
        NSUInteger i = 0;
        for (id each in value)
            writeSOAP(handler, text, n + 2, [NSString stringWithFormat:@"item_%lu", i++], each);
        line(text, n, [NSString stringWithFormat:@"</%@>", name]);
        return;
    }
    case eWSDictionaryType: {
        NSString *record = value[(id)kWSRecordType], *space = value[(id)kWSRecordNamespaceURI];
        line(text, n, [NSString stringWithFormat:@"<%@ xsi:type=\"%@\"%@>", name, record ? escaped(record) : @"SOAP-ENC:Dictionary",
                       record && space ? [NSString stringWithFormat:@" xmlns=\"%@\"", escaped(space)] : @""]);
        for (id each in members(value))
            writeSOAP(handler, text, n + 2, [each description], value[each]);
        line(text, n, [NSString stringWithFormat:@"</%@>", name]);
        return;
    }
    default:
        line(text, n, [NSString stringWithFormat:@"<%@>%@</%@> <!-- UNKNOWN PARAMETER TYPE %lu -->", name, escaped(coerced(value)), name, CFGetTypeID(value)]);
        return;
    }
    line(text, n, [NSString stringWithFormat:@"<%@ xsi:type=\"xsd:%@\">%@</%@>", name, type, content, name]);
}

static NSMutableString *
document(void)
{
    return [NSMutableString stringWithString:@"<?xml version=\"1.0\" encoding=\"utf-8\"?>" NEWLINE];
}

static void
openEnvelope(WSProtocolHandlerRef handler, NSMutableString *text)
{
    BOOL old = handler->kind == kindSOAP1999;
    NSString *year = old ? @"1999" : @"2001", *encoding = @"xmlns:SOAP-ENC=\"" ENCODING "\"";
    line(text, 2, @"<SOAP-ENV:Envelope");
    line(text, 4, [NSString stringWithFormat:@"xmlns:xsd=\"http://www.w3.org/%@/XMLSchema\"", year]);
    line(text, 4, [NSString stringWithFormat:@"xmlns:xsi=\"http://www.w3.org/%@/XMLSchema-instance\"", year]);
    if (!old)
        line(text, 4, encoding);
    line(text, 4, @"SOAP-ENV:encodingStyle=\"" ENCODING "\"");
    line(text, 4, old ? @"xmlns:SOAP-ENV=\"" ENVELOPE "\"" : @"xmlns:SOAP-ENV=\"" ENVELOPE "\">");
    if (old)
        line(text, 4, [encoding stringByAppendingString:@">"]);
}

static CFDataRef
finished(NSString *text)
{
    return CFStringCreateExternalRepresentation(NULL, (CFStringRef)text, kCFStringEncodingUTF8, 0);
}

CFDataRef
WSProtocolHandlerCopyRequestDocument(WSProtocolHandlerRef ref, CFStringRef methodName, CFDictionaryRef methodParams, CFArrayRef methodParamOrder, CFDictionaryRef methodExtras)
{
    if (!ref || !methodName)
        return NULL;
    @autoreleasepool {
        NSDictionary *parameters = (id)methodParams;
        NSString *name = escaped((id)methodName);
        NSMutableString *text = document();
        if (ref->kind == kindRPC) {
            NSArray *order = (id)methodParamOrder ?: parameters.allKeys;
            line(text, 2, @"<methodCall>");
            line(text, 4, [NSString stringWithFormat:@"<methodName>%@</methodName>", name]);
            if (order.count) {
                line(text, 4, @"<params>");
                for (id each in order) {
                    line(text, 6, @"<param>");
                    line(text, 10, @"<value>");
                    if (parameters[each])
                        writeRPC(ref, text, 12, parameters[each]);
                    else
                        line(text, 6, @"<i4>0</i4> <!-- parameter has no (nil) value -->");
                    line(text, 10, @"</value>");
                    line(text, 6, @"</param>");
                }
                line(text, 4, @"</params>");
            }
            line(text, 2, @"</methodCall>");
            return finished(text);
        }
        openEnvelope(ref, text);
        NSArray *headers = ref->properties[(id)kWSSOAPMessageHeaders];
        if ([headers isKindOfClass:NSString.class])
            headers = @[ headers ];
        if ([headers isKindOfClass:NSArray.class] && headers.count) {
            line(text, 6, @"<SOAP-ENV:Header>");
            for (NSString *header in headers)
                line(text, 8, header);
            line(text, 6, @"</SOAP-ENV:Header>");
        }
        NSString *space = escaped(ref->properties[(id)kWSSOAPMethodNamespaceURI] ?: @"http://anonuri/");
        line(text, 6, @"<SOAP-ENV:Body>");
        line(text, 8, [NSString stringWithFormat:ref->kind == kindSOAP1999 ? @"<m:%@ xmlns:m=\"%@\">" : @"<%@ xmlns=\"%@\">", name, space]);
        for (id each in (id)methodParamOrder)
            writeSOAP(ref, text, 10, [each description], parameters[each]);
        line(text, 8, [NSString stringWithFormat:ref->kind == kindSOAP1999 ? @"</m:%@>" : @"</%@>", name]);
        line(text, 6, @"</SOAP-ENV:Body>");
        line(text, 4, @"</SOAP-ENV:Envelope>");
        return finished(text);
    }
}

CFDataRef
WSProtocolHandlerCopyReplyDocument(WSProtocolHandlerRef ref, CFDictionaryRef methodContext, CFTypeRef resultValue)
{
    if (!ref)
        return NULL;
    @autoreleasepool {
        NSDictionary *context = (id)methodContext;
        NSMutableString *text = document();
        if (ref->kind == kindRPC) {
            line(text, 0, @"<methodResponse>");
            if (resultValue) {
                line(text, 2, @"<params>");
                line(text, 4, @"<param>");
                line(text, 6, @"<value>");
                writeRPC(ref, text, 8, (id)resultValue);
                line(text, 6, @"</value>");
                line(text, 4, @"</param>");
                line(text, 2, @"</params>");
            }
            line(text, 0, @"</methodResponse>");
            return finished(text);
        }
        NSString *name = context[methodNameKey], *space = context[(id)kWSSOAPMethodNamespaceURI];
        if (!name)
            return NULL;
        openEnvelope(ref, text);
        line(text, 6, @"<SOAP-ENV:Body>");
        line(text, 8, space ? [NSString stringWithFormat:@"<m:%@Response xmlns:m=\"%@\">", escaped(name), escaped(space)] : [NSString stringWithFormat:@"<%@Response>", escaped(name)]);
        writeSOAP(ref, text, 10, context[(id)kWSMethodInvocationResultParameterName] ?: @"Result", (id)resultValue);
        line(text, 8, [NSString stringWithFormat:space ? @"</m:%@Response>" : @"</%@Response>", escaped(name)]);
        line(text, 6, @"</SOAP-ENV:Body>");
        line(text, 2, @"</SOAP-ENV:Envelope>");
        return finished(text);
    }
}

CFDataRef
WSProtocolHandlerCopyFaultDocument(WSProtocolHandlerRef ref, CFDictionaryRef methodContext, CFDictionaryRef faultDict)
{
    if (!ref)
        return NULL;
    @autoreleasepool {
        NSDictionary *fault = (id)faultDict;
        id reason = fault[(id)kWSFaultString] ?: @"Unknown Fault", extra = fault[(id)kWSFaultExtra];
        NSMutableString *text = document();
        if (ref->kind == kindRPC) {
            NSMutableDictionary *value = [NSMutableDictionary dictionaryWithObjectsAndKeys:fault[(id)kWSFaultCode] ?: @-1, @"faultCode", reason, @"faultString", extra, @"faultExtra", nil];
            value[(id)kWSRecordParameterOrder] = extra ? @[ @"faultCode", @"faultString", @"faultExtra" ] : @[ @"faultCode", @"faultString" ];
            line(text, 0, @"<methodResponse>");
            line(text, 2, @"<fault>");
            line(text, 4, @"<value>");
            writeRPC(ref, text, 6, value);
            line(text, 4, @"</value>");
            line(text, 2, @"</fault>");
            line(text, 0, @"</methodResponse>");
            return finished(text);
        }
        openEnvelope(ref, text);
        line(text, 6, @"<SOAP-ENV:Body>");
        line(text, 8, @"<SOAP-ENV:Fault>");
        line(text, 10, @"<faultcode>SOAP-ENV:Client</faultcode>");
        line(text, 10, [NSString stringWithFormat:@"<faultstring>%@</faultstring>", escaped([reason description])]);
        line(text, 8, @"</SOAP-ENV:Fault>");
        line(text, 6, @"</SOAP-ENV:Body>");
        line(text, 2, @"</SOAP-ENV:Envelope>");
        return finished(text);
    }
}

#pragma mark Reading

static NSDictionary *
transportFault(CFIndex domain, SInt32 error, NSString *message)
{
    return @{
        (id)kWSFaultCode : @(errWSTransportError),
        (id)kWSFaultString : (id)kWSNetworkStreamFaultString,
        (id)kWSFaultExtra : @{ (id)kWSStreamErrorDomain : @(domain), (id)kWSStreamErrorError : @(error), (id)kWSStreamErrorMessage : message },
        isFaultKey : @YES,
    };
}

static NSDictionary *
parseFault(NSString *message)
{
    return transportFault(-1, errWSParseError, message);
}

static BOOL
isElement(CFXMLTreeRef tree)
{
    return CFXMLNodeGetTypeCode(CFXMLTreeGetNode(tree)) == kCFXMLNodeTypeElement;
}

static NSString *
localName(NSString *name)
{
    NSRange colon = [name rangeOfString:@":"];
    return colon.length ? [name substringFromIndex:NSMaxRange(colon)] : name;
}

static NSString *
nameOf(CFXMLTreeRef tree)
{
    return localName((id)CFXMLNodeGetString(CFXMLTreeGetNode(tree)));
}

static NSArray *
elements(CFXMLTreeRef tree)
{
    NSMutableArray *result = [NSMutableArray array];
    for (CFTreeRef child = CFTreeGetFirstChild(tree); child; child = CFTreeGetNextSibling(child))
        if (isElement(child))
            [result addObject:(id)child];
    return result;
}

static CFXMLTreeRef
childNamed(CFXMLTreeRef tree, NSString *name)
{
    for (id child in tree ? elements(tree) : nil)
        if ([nameOf((CFXMLTreeRef)child) isEqualToString:name])
            return (CFXMLTreeRef)child;
    return NULL;
}

static NSDictionary *
attributes(CFXMLTreeRef tree)
{
    const CFXMLElementInfo *info = isElement(tree) ? CFXMLNodeGetInfoPtr(CFXMLTreeGetNode(tree)) : NULL;
    return info ? (id)info->attributes : nil;
}

/* The namespace that a name's prefix stands for where the element is. */
static NSString *
namespaceOf(CFXMLTreeRef tree, NSString *name)
{
    NSRange colon = [name rangeOfString:@":"];
    NSString *key = colon.length ? [@"xmlns:" stringByAppendingString:[name substringToIndex:colon.location]] : @"xmlns";
    for (; tree; tree = CFTreeGetParent(tree)) {
        NSString *space = attributes(tree)[key];
        if (space)
            return space;
    }
    return nil;
}

static NSString *
attribute(CFXMLTreeRef tree, NSString *name)
{
    NSDictionary *all = attributes(tree);
    for (NSString *key in all)
        if (![key hasPrefix:@"xmlns"] && [localName(key) isEqualToString:name])
            return all[key];
    return nil;
}

static NSString *
textOf(CFXMLTreeRef tree)
{
    NSMutableString *text = [NSMutableString string];
    for (CFTreeRef child = CFTreeGetFirstChild(tree); child; child = CFTreeGetNextSibling(child)) {
        CFXMLNodeRef node = CFXMLTreeGetNode(child);
        NSString *string = (id)CFXMLNodeGetString(node);
        switch (CFXMLNodeGetTypeCode(node)) {
        case kCFXMLNodeTypeText:
        case kCFXMLNodeTypeCDATASection:
        case kCFXMLNodeTypeWhitespace:
            [text appendString:string];
            break;
        case kCFXMLNodeTypeEntityReference:
            if (((const CFXMLEntityReferenceInfo *)CFXMLNodeGetInfoPtr(node))->entityType == kCFXMLEntityTypeCharacter) {
                BOOL hex = [string hasPrefix:@"#x"] || [string hasPrefix:@"x"];
                const char *digits = [string stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"#x"]].UTF8String;
                UTF32Char c = (UTF32Char)strtoul(digits, NULL, hex ? 16 : 10);
                UniChar pair[2];
                if (c < 0x10000)
                    [text appendFormat:@"%C", (unichar)c];
                else if (c < 0x110000 && CFStringGetSurrogatePairForLongCharacter(c, pair))
                    [text appendString:[NSString stringWithCharacters:pair length:2]];
            } else {
                NSString *character = @{ @"lt" : @"<", @"gt" : @">", @"amp" : @"&", @"quot" : @"\"", @"apos" : @"'" }[string];
                if (character)
                    [text appendString:character];
            }
            break;
        default:
            break;
        }
    }
    return text;
}

/* "19980717T14:08:55" or "2001-02-03T04:05:06.5+01:00"; without a zone it is Greenwich's. */
static NSDate *
dateIn(NSString *string)
{
    const char *text = [string stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].UTF8String;
    struct tm parts = { 0 };
    int read = 0;
    if (sscanf(text, "%4d-%2d-%2dT%2d:%2d:%2d%n", &parts.tm_year, &parts.tm_mon, &parts.tm_mday, &parts.tm_hour, &parts.tm_min, &parts.tm_sec, &read) != 6 &&
        sscanf(text, "%4d%2d%2dT%2d:%2d:%2d%n", &parts.tm_year, &parts.tm_mon, &parts.tm_mday, &parts.tm_hour, &parts.tm_min, &parts.tm_sec, &read) != 6)
        return nil;
    parts.tm_year -= 1900;
    parts.tm_mon--;
    double time = (double)timegm(&parts);
    text += read;
    if (*text == '.') {
        char *end;
        time += strtod(text, &end);
        text = end;
    }
    int hours, minutes = 0;
    if ((*text == '+' || *text == '-') && sscanf(text + 1, "%2d:%2d", &hours, &minutes) >= 1)
        time -= (*text == '-' ? -60 : 60) * (hours * 60 + minutes);
    return [NSDate dateWithTimeIntervalSince1970:time];
}

/* The value of one of the types that both protocols have; nil when the type isn't known. */
static id
simple(NSString *type, NSString *text)
{
    static NSSet *integers, *doubles;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        integers = [[NSSet alloc] initWithObjects:@"i4", @"int", @"integer", @"long", @"short", @"byte", @"unsignedInt", @"unsignedShort", @"unsignedByte", @"unsignedLong", @"nonNegativeInteger",
                    @"positiveInteger", @"negativeInteger", @"nonPositiveInteger", nil];
        doubles = [[NSSet alloc] initWithObjects:@"double", @"float", @"decimal", nil];
    });
    if ([integers containsObject:type])
        return @(text.longLongValue);
    if ([doubles containsObject:type])
        return @(text.doubleValue);
    if ([type isEqualToString:@"boolean"])
        return [text caseInsensitiveCompare:@"true"] == NSOrderedSame || text.intValue ? @YES : @NO;
    if ([type hasPrefix:@"dateTime"] || [type isEqualToString:@"timeInstant"])
        return dateIn(text);
    if ([type hasPrefix:@"base64"])
        return [[[NSData alloc] initWithBase64EncodedString:text options:NSDataBase64DecodingIgnoreUnknownCharacters] autorelease];
    return nil;
}

static id
readOverride(WSProtocolHandlerRef handler, CFXMLTreeRef root, CFXMLTreeRef element, NSString *space, NSString *type)
{
    for (_FinchWSOverride *each in handler->readers.reverseObjectEnumerator)
        if ([each->name isEqualToString:type] && (!each->space || [each->space isEqualToString:space])) {
            CFTypeRef value = ((WSProtocolHandlerDeserializationProcPtr)each->function)((WSProtocolHandlerRef)handler->owner, root, element, each->context.info);
            if (value)
                return [(id)value autorelease];
        }
    return nil;
}

/* What is in a <value>: nil for an empty one, and *problem for what can't be read. */
static id
readRPC(WSProtocolHandlerRef handler, CFXMLTreeRef root, CFXMLTreeRef value, NSString **problem)
{
    CFXMLTreeRef element = (CFXMLTreeRef)elements(value).firstObject;
    if (!element) {
        NSString *text = textOf(value);
        return text.length ? text : nil;
    }
    NSString *type = nameOf(element);
    id own = readOverride(handler, root, element, nil, type);
    if (own)
        return own;
    if ([type isEqualToString:@"string"]) {
        NSString *text = textOf(element);
        return text.length ? text : nil;
    }
    if ([type isEqualToString:@"array"]) {
        NSMutableArray *array = [NSMutableArray array];
        CFXMLTreeRef data = childNamed(element, @"data");
        for (id each in data ? elements(data) : nil)
            [array addObject:readRPC(handler, root, (CFXMLTreeRef)each, problem) ?: @""];
        return array;
    }
    if ([type isEqualToString:@"struct"]) {
        NSMutableDictionary *result = [NSMutableDictionary dictionary];
        for (id member in elements(element)) {
            CFXMLTreeRef name = childNamed((CFXMLTreeRef)member, @"name"), content = childNamed((CFXMLTreeRef)member, @"value");
            if (name && content)
                result[textOf(name)] = readRPC(handler, root, content, problem) ?: (id)kCFNull;
        }
        return result;
    }
    id result = simple(type, textOf(element));
    if (!result && !*problem)
        *problem = [@"Don't know how to deserialize " stringByAppendingString:type];
    return result;
}

static CFXMLTreeRef
withIdentifier(CFXMLTreeRef tree, NSString *identifier)
{
    for (id child in elements(tree)) {
        if ([attributes((CFXMLTreeRef)child)[@"id"] isEqual:identifier])
            return (CFXMLTreeRef)child;
        CFXMLTreeRef found = withIdentifier((CFXMLTreeRef)child, identifier);
        if (found)
            return found;
    }
    return NULL;
}

static NSMutableDictionary *readMembers(WSProtocolHandlerRef handler, CFXMLTreeRef root, CFXMLTreeRef element, NSMutableArray *order, int depth);

static id
readSOAP(WSProtocolHandlerRef handler, CFXMLTreeRef root, CFXMLTreeRef element, int depth)
{
    NSString *reference = attributes(element)[@"href"];
    if ([reference hasPrefix:@"#"]) {
        CFXMLTreeRef target = withIdentifier(root, [reference substringFromIndex:1]);
        if (target)
            element = target;
    }
    if (depth > 200) /* a value that refers to itself */
        return (id)kCFNull;
    NSString *qualified = attribute(element, @"type"), *type = localName(qualified);
    id own = type ? readOverride(handler, root, element, namespaceOf(element, qualified), type) : nil;
    if (own)
        return own;
    NSArray *children = elements(element);
    if ([type isEqualToString:@"Array"] || attribute(element, @"arrayType")) {
        NSMutableArray *array = [NSMutableArray array];
        for (id child in children)
            [array addObject:readSOAP(handler, root, (CFXMLTreeRef)child, depth + 1)];
        return array;
    }
    if (children.count || [type isEqualToString:@"Dictionary"])
        return readMembers(handler, root, element, nil, depth + 1);
    NSString *text = textOf(element);
    if (!text.length)
        return (id)kCFNull;
    return (type ? simple(type, text) : nil) ?: text;
}

static NSMutableDictionary *
readMembers(WSProtocolHandlerRef handler, CFXMLTreeRef root, CFXMLTreeRef element, NSMutableArray *order, int depth)
{
    NSMutableDictionary *result = [NSMutableDictionary dictionary];
    for (id child in elements(element)) {
        NSString *name = nameOf((CFXMLTreeRef)child);
        if (!result[name])
            [order addObject:name];
        result[name] = readSOAP(handler, root, (CFXMLTreeRef)child, depth);
    }
    return result;
}

static CFXMLTreeRef
parse(CFDataRef data, NSString **problem)
{
    CFDictionaryRef error = NULL;
    CFXMLTreeRef tree = data && CFDataGetLength(data) ? CFXMLTreeCreateFromDataWithError(NULL, data, NULL, kCFXMLParserSkipWhitespace | kCFXMLParserSkipMetaData, kCFXMLNodeCurrentVersion, &error) : NULL;
    if (!tree || !elements(tree).count) {
        NSDictionary *details = (id)error;
        *problem = details ? [NSString stringWithFormat:@"%@ (line %@)", details[(id)kCFXMLTreeErrorDescription], details[(id)kCFXMLTreeErrorLineNumber]] : @"No valid XML data in response";
        if (tree)
            CFRelease(tree);
        tree = NULL;
    }
    if (error)
        CFRelease(error);
    return (CFXMLTreeRef)[(id)tree autorelease];
}

static NSDictionary *
readReply(WSProtocolHandlerRef handler, NSString *method, CFDataRef data)
{
    NSString *problem = nil;
    CFXMLTreeRef tree = parse(data, &problem);
    if (!tree)
        return parseFault(problem);
    if (handler->kind == kindRPC) {
        CFXMLTreeRef response = childNamed(tree, @"methodResponse");
        if (!response)
            return parseFault(@"Can't find a 'methodResponse' element");
        CFXMLTreeRef fault = childNamed(response, @"fault"), parameters = childNamed(response, @"params");
        if (fault) {
            CFXMLTreeRef value = childNamed(fault, @"value");
            NSDictionary *read = value ? readRPC(handler, tree, value, &problem) : nil;
            NSMutableDictionary *result = [NSMutableDictionary dictionaryWithObject:@YES forKey:isFaultKey];
            read = [read isKindOfClass:NSDictionary.class] ? read : nil;
            result[(id)kWSFaultCode] = read[@"faultCode"];
            result[(id)kWSFaultString] = read[@"faultString"];
            return result;
        }
        if (!parameters)
            return parseFault(@"Can't find any child of the 'methodResponse' element");
        CFXMLTreeRef parameter = childNamed(parameters, @"param"), value = childNamed(parameter, @"value");
        if (!parameter)
            return parseFault(@"<params> must contain a single <param> entry");
        id result = value ? readRPC(handler, tree, value, &problem) : nil;
        if (problem)
            return parseFault(problem);
        return result ? @{ (id)kWSMethodInvocationResult : result } : @{};
    }
    CFXMLTreeRef body = childNamed(childNamed(tree, @"Envelope"), @"Body"), fault = childNamed(body, @"Fault");
    if (fault) {
        CFXMLTreeRef reason = childNamed(fault, @"faultstring");
        return @{ (id)kWSFaultCode : @-1, (id)kWSFaultString : reason ? textOf(reason) : @"", isFaultKey : @YES };
    }
    CFXMLTreeRef response = childNamed(body, [method ?: @"" stringByAppendingString:@"Response"]);
    if (!response)
        return @{};
    NSMutableDictionary *values = readMembers(handler, body, response, nil, 0), *result = [[values mutableCopy] autorelease];
    NSString *wanted = handler->properties[(id)kWSMethodInvocationResultParameterName];
    id value = wanted ? values[wanted] : values;
    if (value)
        result[(id)kWSMethodInvocationResult] = value;
    return result;
}

CFDictionaryRef
WSProtocolHandlerCopyReplyDictionary(WSProtocolHandlerRef ref, CFStringRef methodName, CFDataRef data)
{
    if (!ref)
        return NULL;
    @autoreleasepool {
        return (CFDictionaryRef)[readReply(ref, (id)methodName, data) copy];
    }
}

CFDictionaryRef
WSProtocolHandlerCopyRequestDictionary(WSProtocolHandlerRef ref, CFDataRef data)
{
    if (!ref)
        return NULL;
    @autoreleasepool {
        NSString *problem = nil;
        CFXMLTreeRef tree = parse(data, &problem);
        if (!tree)
            return (CFDictionaryRef)[parseFault(problem) copy];
        NSMutableDictionary *result = [NSMutableDictionary dictionary], *values = [NSMutableDictionary dictionary];
        NSMutableArray *order = [NSMutableArray array];
        if (ref->kind == kindRPC) {
            CFXMLTreeRef call = childNamed(tree, @"methodCall"), name = childNamed(call, @"methodName"), parameters = childNamed(call, @"params");
            result[@"/WSTextEncoding"] = @(kCFStringEncodingUTF8);
            if (!call)
                result[@"/WSXMLRPCTopLevelExtensions"] = elements(tree);
            if (name)
                result[methodNameKey] = textOf(name);
            for (id parameter in parameters ? elements(parameters) : nil) {
                CFXMLTreeRef content = childNamed((CFXMLTreeRef)parameter, @"value");
                id value = content ? readRPC(ref, tree, content, &problem) : nil;
                if (!value)
                    continue;
                NSString *key = [NSString stringWithFormat:@"anon%lu", order.count];
                [order addObject:key];
                values[key] = value;
            }
            if (problem)
                return (CFDictionaryRef)[parseFault(problem) copy];
        } else {
            CFXMLTreeRef body = childNamed(childNamed(tree, @"Envelope"), @"Body"), call = body ? (CFXMLTreeRef)elements(body).firstObject : NULL;
            if (!call)
                return (CFDictionaryRef)[result copy];
            result[methodNameKey] = nameOf(call);
            NSString *space = namespaceOf(call, (id)CFXMLNodeGetString(CFXMLTreeGetNode(call)));
            if (space)
                result[(id)kWSSOAPMethodNamespaceURI] = space;
            values = readMembers(ref, body, call, order, 0);
        }
        if (order.count) {
            result[parametersKey] = values;
            result[orderKey] = order;
        }
        return (CFDictionaryRef)[result copy];
    }
}

#pragma mark Handlers

WSProtocolHandlerRef
WSProtocolHandlerCreate(CFAllocatorRef allocator, CFStringRef protocol)
{
    Kind kind;
    if (!protocol)
        return NULL;
    if (CFEqual(protocol, kWSXMLRPCProtocol))
        kind = kindRPC;
    else if (CFEqual(protocol, kWSSOAP1999Protocol))
        kind = kindSOAP1999;
    else if (CFEqual(protocol, kWSSOAP2001Protocol))
        kind = kindSOAP2001;
    else
        return NULL;
    WSProtocolHandlerRef handler = (WSProtocolHandlerRef)_CFRuntimeCreateInstance(allocator, WSProtocolHandlerGetTypeID(), sizeof(struct OpaqueWSProtocolHandlerRef) - sizeof(CFRuntimeBase), NULL);
    if (!handler)
        return NULL;
    handler->kind = kind;
    handler->owner = handler;
    handler->properties = [NSMutableDictionary new];
    handler->writers = [NSMutableArray new];
    handler->readers = [NSMutableArray new];
    return handler;
}

CFTypeRef
WSProtocolHandlerCopyProperty(WSProtocolHandlerRef ref, CFStringRef propertyName)
{
    return ref && propertyName ? [ref->properties[(id)propertyName] retain] : NULL;
}

void
WSProtocolHandlerSetProperty(WSProtocolHandlerRef ref, CFStringRef propertyName, CFTypeRef propertyValue)
{
    if (ref && propertyName)
        ref->properties[(id)propertyName] = (id)propertyValue;
}

void
WSProtocolHandlerSetSerializationOverride(WSProtocolHandlerRef protocol, CFTypeID objType, WSProtocolHandlerSerializationProcPtr serializationProc, WSClientContext *context)
{
    if (!protocol || !serializationProc)
        return;
    _FinchWSOverride *override = [[_FinchWSOverride alloc] initWithFunction:(void *)serializationProc context:context];
    override->type = objType;
    [protocol->writers addObject:override];
    [override release];
}

void
WSProtocolHandlerSetDeserializationOverride(WSProtocolHandlerRef protocol, CFStringRef typeNamespace, CFStringRef typeName, WSProtocolHandlerDeserializationProcPtr deserializationProc, WSClientContext *context)
{
    if (!protocol || !typeName || !deserializationProc)
        return;
    _FinchWSOverride *override = [[_FinchWSOverride alloc] initWithFunction:(void *)deserializationProc context:context];
    override->space = [(id)typeNamespace copy];
    override->name = [(id)typeName copy];
    [protocol->readers addObject:override];
    [override release];
}

#pragma mark Invocations

WSMethodInvocationRef
WSMethodInvocationCreate(CFURLRef url, CFStringRef methodName, CFStringRef protocol)
{
    WSProtocolHandlerRef handler = url && methodName ? WSProtocolHandlerCreate(NULL, protocol) : NULL;
    if (!handler)
        return NULL;
    WSMethodInvocationRef invocation = (WSMethodInvocationRef)_CFRuntimeCreateInstance(NULL, WSMethodInvocationGetTypeID(), sizeof(struct OpaqueWSMethodInvocationRef) - sizeof(CFRuntimeBase), NULL);
    if (!invocation) {
        CFRelease(handler);
        return NULL;
    }
    invocation->url = (id)CFRetain(url);
    invocation->method = [(id)methodName copy];
    invocation->protocol = [(id)protocol copy];
    invocation->loops = CFArrayCreateMutable(NULL, 0, &kCFTypeArrayCallBacks);
    invocation->handler = handler;
    handler->owner = invocation;
    return invocation;
}

CFDataRef
WSMethodInvocationCopySerialization(WSMethodInvocationRef invocation)
{
    if (!invocation)
        return NULL;
    @autoreleasepool {
        NSMutableDictionary *contract = [NSMutableDictionary dictionary], *properties = [NSMutableDictionary dictionary];
        NSDictionary *all = invocation->handler->properties;
        for (NSString *name in all) /* (a message isn't something that a file can hold) */
            if (CFPropertyListIsValid(all[name], kCFPropertyListXMLFormat_v1_0))
                properties[name] = all[name];
        contract[@"ServiceURL"] = invocation->url.absoluteString;
        contract[@"MethodName"] = invocation->method;
        contract[@"ProtocolType"] = invocation->protocol;
        contract[@"ParamValues"] = invocation->parameters;
        contract[@"ParamOrder"] = invocation->order;
        contract[@"Properties"] = properties;
        return CFPropertyListCreateData(NULL, contract, kCFPropertyListXMLFormat_v1_0, 0, NULL);
    }
}

WSMethodInvocationRef
WSMethodInvocationCreateFromSerialization(CFDataRef data)
{
    if (!data)
        return NULL;
    @autoreleasepool {
        NSDictionary *contract = [(id)CFPropertyListCreateWithData(NULL, data, kCFPropertyListImmutable, NULL, NULL) autorelease];
        if (![contract isKindOfClass:NSDictionary.class])
            return NULL;
        NSString *address = contract[@"ServiceURL"], *method = contract[@"MethodName"], *protocol = contract[@"ProtocolType"];
        NSDictionary *parameters = contract[@"ParamValues"], *properties = contract[@"Properties"];
        NSArray *order = contract[@"ParamOrder"];
        if (![address isKindOfClass:NSString.class] || ![method isKindOfClass:NSString.class] || ![protocol isKindOfClass:NSString.class])
            return NULL;
        WSMethodInvocationRef invocation = WSMethodInvocationCreate((CFURLRef)[NSURL URLWithString:address], (CFStringRef)method, (CFStringRef)protocol);
        if (!invocation)
            return NULL;
        if ([parameters isKindOfClass:NSDictionary.class])
            WSMethodInvocationSetParameters(invocation, (CFDictionaryRef)parameters, [order isKindOfClass:NSArray.class] ? (CFArrayRef)order : NULL);
        if ([properties isKindOfClass:NSDictionary.class])
            [invocation->handler->properties setDictionary:properties];
        return invocation;
    }
}

void
WSMethodInvocationSetParameters(WSMethodInvocationRef invocation, CFDictionaryRef parameters, CFArrayRef parameterOrder)
{
    if (!invocation)
        return;
    [invocation->parameters release];
    [invocation->order release];
    invocation->parameters = [(id)parameters copy];
    invocation->order = parameterOrder ? [(id)parameterOrder copy] : [invocation->parameters.allKeys copy];
}

CFDictionaryRef
WSMethodInvocationCopyParameters(WSMethodInvocationRef invocation, CFArrayRef *parameterOrder)
{
    if (parameterOrder)
        *parameterOrder = invocation ? (CFArrayRef)[invocation->order retain] : NULL;
    return invocation ? (CFDictionaryRef)[invocation->parameters retain] : NULL;
}

void
WSMethodInvocationSetProperty(WSMethodInvocationRef invocation, CFStringRef propertyName, CFTypeRef propertyValue)
{
    if (invocation)
        WSProtocolHandlerSetProperty(invocation->handler, propertyName, propertyValue);
}

CFTypeRef
WSMethodInvocationCopyProperty(WSMethodInvocationRef invocation, CFStringRef propertyName)
{
    return invocation ? WSProtocolHandlerCopyProperty(invocation->handler, propertyName) : NULL;
}

void
WSMethodInvocationAddSerializationOverride(WSMethodInvocationRef invocation, CFTypeID objType, WSMethodInvocationSerializationProcPtr serializationProc, WSClientContext *context)
{
    if (invocation)
        WSProtocolHandlerSetSerializationOverride(invocation->handler, objType, (WSProtocolHandlerSerializationProcPtr)serializationProc, context);
}

void
WSMethodInvocationAddDeserializationOverride(WSMethodInvocationRef invocation, CFStringRef typeNamespace, CFStringRef typeName, WSMethodInvocationDeserializationProcPtr deserializationProc,
                                             WSClientContext *context)
{
    if (invocation)
        WSProtocolHandlerSetDeserializationOverride(invocation->handler, typeNamespace, typeName, (WSProtocolHandlerDeserializationProcPtr)deserializationProc, context);
}

Boolean
WSMethodResultIsFault(CFDictionaryRef methodResult)
{
    return [((NSDictionary *)methodResult)[isFaultKey] boolValue];
}

static void
stop(WSMethodInvocationRef invocation)
{
    if (invocation->timer) {
        CFRunLoopTimerInvalidate(invocation->timer);
        CFRelease(invocation->timer);
        invocation->timer = NULL;
    }
    if (invocation->stream) {
        CFReadStreamSetClient(invocation->stream, kCFStreamEventNone, NULL, NULL);
        CFReadStreamClose(invocation->stream);
        CFRelease(invocation->stream);
        invocation->stream = NULL;
    }
    if (invocation->request) {
        CFRelease(invocation->request);
        invocation->request = NULL;
    }
    [invocation->received release];
    invocation->received = nil;
    [invocation->document release];
    invocation->document = nil;
    [invocation->target release];
    invocation->target = nil;
    invocation->hops = 0;
}

/* The exchange is over: the result is made and the program told. */
static void
end(WSMethodInvocationRef invocation, NSDictionary *fault)
{
    CFRetain(invocation);
    @autoreleasepool {
        NSDictionary *properties = invocation->handler->properties;
        CFHTTPMessageRef response = invocation->stream ? (CFHTTPMessageRef)CFReadStreamCopyProperty(invocation->stream, kCFStreamPropertyHTTPResponseHeader) : NULL;
        NSString *problem = nil;
        if (!fault && response && CFHTTPMessageGetResponseStatusCode(response) / 100 != 2 && !parse((CFDataRef)invocation->received, &problem))
            fault = parseFault(@"No valid XML data in response");
        NSMutableDictionary *result = [[(fault ?: readReply(invocation->handler, invocation->method, (CFDataRef)invocation->received)) mutableCopy] autorelease];
        if (response)
            result[(id)kWSHTTPResponseMessage] = (id)response;
        if ([properties[(id)kWSDebugOutgoingBody] boolValue] && invocation->document)
            result[(id)kWSDebugOutgoingBody] = [[[NSString alloc] initWithData:invocation->document encoding:NSUTF8StringEncoding] autorelease];
        if ([properties[(id)kWSDebugOutgoingHeaders] boolValue] && invocation->request)
            result[(id)kWSDebugOutgoingHeaders] = [(id)CFHTTPMessageCopyAllHeaderFields(invocation->request) autorelease];
        if ([properties[(id)kWSDebugIncomingBody] boolValue] && invocation->received)
            result[(id)kWSDebugIncomingBody] = [[[NSString alloc] initWithData:invocation->received encoding:NSUTF8StringEncoding] autorelease] ?: (id)[[invocation->received copy] autorelease];
        if ([properties[(id)kWSDebugIncomingHeaders] boolValue] && response)
            result[(id)kWSDebugIncomingHeaders] = [(id)CFHTTPMessageCopyAllHeaderFields(response) autorelease];
        if (response)
            CFRelease(response);
        stop(invocation);
        [invocation->result release];
        invocation->result = [result copy];
        if (invocation->callback) {
            _FinchWSOverride *callback = [[invocation->callback retain] autorelease];
            ((WSMethodInvocationCallBackProcPtr)callback->function)(invocation, callback->context.info, (CFDictionaryRef)invocation->result);
        }
    }
    CFRelease(invocation);
}

static BOOL openStream(WSMethodInvocationRef invocation);
static void schedule(WSMethodInvocationRef invocation, CFRunLoopRef loop, CFStringRef mode);

/* A redirect is followed with the same POST, unless the program doesn't want it. */
static BOOL
redirected(WSMethodInvocationRef invocation)
{
    id follows = invocation->handler->properties[(id)kWSHTTPFollowsRedirects];
    CFHTTPMessageRef response = (CFHTTPMessageRef)CFReadStreamCopyProperty(invocation->stream, kCFStreamPropertyHTTPResponseHeader);
    if (!response)
        return NO;
    CFIndex status = CFHTTPMessageGetResponseStatusCode(response);
    NSString *location = [(id)CFHTTPMessageCopyHeaderFieldValue(response, CFSTR("Location")) autorelease];
    CFRelease(response);
    if ((follows && ![follows boolValue]) || !location || invocation->hops >= 20 || (status != 301 && status != 302 && status != 303 && status != 307 && status != 308))
        return NO;
    NSURL *target = [NSURL URLWithString:location relativeToURL:invocation->target ?: invocation->url].absoluteURL;
    if (![target.scheme.lowercaseString isEqualToString:@"http"] && ![target.scheme.lowercaseString isEqualToString:@"https"])
        return NO;
    CFReadStreamRef old = invocation->stream;
    CFHTTPMessageRef request = invocation->request;
    [invocation->target release];
    invocation->target = [target retain];
    invocation->hops++;
    invocation->stream = NULL;
    invocation->request = NULL;
    [invocation->received setLength:0];
    if (!openStream(invocation)) {
        if (invocation->request)
            CFRelease(invocation->request);
        invocation->stream = old;
        invocation->request = request;
        return NO;
    }
    CFReadStreamSetClient(old, kCFStreamEventNone, NULL, NULL);
    CFReadStreamClose(old);
    CFRelease(old);
    CFRelease(request);
    for (CFIndex i = 0; i + 1 < CFArrayGetCount(invocation->loops); i += 2)
        CFReadStreamScheduleWithRunLoop(invocation->stream, (CFRunLoopRef)CFArrayGetValueAtIndex(invocation->loops, i), (CFStringRef)CFArrayGetValueAtIndex(invocation->loops, i + 1));
    if (!CFReadStreamOpen(invocation->stream)) {
        CFStreamError error = CFReadStreamGetError(invocation->stream);
        end(invocation, transportFault(error.domain, error.error, @"Stream Error"));
    }
    return YES;
}

static void
happened(CFReadStreamRef stream, CFStreamEventType event, void *info)
{
    WSMethodInvocationRef invocation = info;
    if (event == kCFStreamEventHasBytesAvailable) {
        UInt8 bytes[16384];
        CFIndex count = CFReadStreamRead(stream, bytes, sizeof(bytes));
        if (count > 0)
            [invocation->received appendBytes:bytes length:(NSUInteger)count];
    } else if (event == kCFStreamEventErrorOccurred) {
        CFStreamError error = CFReadStreamGetError(stream);
        end(invocation, transportFault(error.domain, error.error, @"Stream Error"));
    } else if (event == kCFStreamEventEndEncountered) {
        @autoreleasepool {
            if (!redirected(invocation))
                end(invocation, nil);
        }
    }
}

static void
timedOut(CFRunLoopTimerRef timer, void *info)
{
    end(info, transportFault(-1, errWSTimeoutError, @"Timed Out"));
}

static void
setHeader(CFHTTPMessageRef message, NSString *name, id value, BOOL replace)
{
    CFStringRef old = CFHTTPMessageCopyHeaderFieldValue(message, (CFStringRef)name);
    if (!old || replace)
        CFHTTPMessageSetHeaderFieldValue(message, (CFStringRef)name, (CFStringRef)[value description]);
    if (old)
        CFRelease(old);
}

/* The request to the service, or to where it was moved, and its stream. */
static BOOL
openStream(WSMethodInvocationRef invocation)
{
    NSDictionary *properties = invocation->handler->properties;
    NSURL *url = invocation->target ?: invocation->url;
    CFHTTPMessageRef given = (CFHTTPMessageRef)properties[(id)kWSHTTPMessage], message;
    if (given && CFGetTypeID(given) == CFHTTPMessageGetTypeID() && !invocation->target)
        message = CFHTTPMessageCreateCopy(NULL, given);
    else
        message = CFHTTPMessageCreateRequest(NULL, CFSTR("POST"), (CFURLRef)url, (CFStringRef)(properties[(id)kWSHTTPVersion] ?: (id)kCFHTTPVersion1_1));
    if (!message)
        return NO;
    if (url.host)
        setHeader(message, @"Host", url.port ? [NSString stringWithFormat:@"%@:%@", url.host, url.port] : url.host, NO);
    setHeader(message, @"User-Agent", @"Mac OS X; WebServicesCore (1141.1)", NO);
    setHeader(message, @"Content-Type", @"text/xml", NO);
    NSDictionary *extra = properties[(id)kWSHTTPExtraHeaders];
    if ([extra isKindOfClass:NSDictionary.class])
        for (NSString *name in extra) {
            BOOL secret = [name caseInsensitiveCompare:@"Authorization"] == NSOrderedSame || [name caseInsensitiveCompare:@"Cookie"] == NSOrderedSame;
            BOOL same = !invocation->target || ([url.host isEqual:invocation->url.host] && [url.scheme isEqual:invocation->url.scheme] && (url.port ?: @0).intValue == (invocation->url.port ?: @0).intValue);
            if (!secret || same) /* what proves who one is stays with the server it was for */
                setHeader(message, name, extra[name], YES);
        }
    CFHTTPMessageSetBody(message, (CFDataRef)invocation->document);
    invocation->request = message;
    invocation->stream = CFReadStreamCreateForHTTPRequest(NULL, message);
    if (!invocation->stream)
        return NO;
    CFReadStreamSetProperty(invocation->stream, kCFStreamPropertyHTTPShouldAutoredirect, kCFBooleanFalse);
    if (properties[(id)kWSHTTPProxy])
        CFReadStreamSetProperty(invocation->stream, kCFStreamPropertyHTTPProxy, properties[(id)kWSHTTPProxy]);
    CFStreamClientContext context = { .info = invocation };
    CFReadStreamSetClient(invocation->stream, kCFStreamEventHasBytesAvailable | kCFStreamEventErrorOccurred | kCFStreamEventEndEncountered, happened, &context);
    return YES;
}

/* The request is made; its stream runs in the loops that it is scheduled in. */
static BOOL
begin(WSMethodInvocationRef invocation)
{
    invocation->document = (id)WSProtocolHandlerCopyRequestDocument(invocation->handler, (CFStringRef)invocation->method, (CFDictionaryRef)invocation->parameters, (CFArrayRef)invocation->order, NULL);
    invocation->received = [NSMutableData new];
    CFArrayRemoveAllValues(invocation->loops);
    if (!openStream(invocation)) {
        stop(invocation);
        return NO;
    }
    double limit = [invocation->handler->properties[(id)kWSMethodInvocationTimeoutValue] doubleValue];
    if (limit > 0) {
        CFRunLoopTimerContext timerContext = { .info = invocation };
        invocation->timer = CFRunLoopTimerCreate(NULL, CFAbsoluteTimeGetCurrent() + limit, 0, 0, 0, timedOut, &timerContext);
    }
    return YES;
}

static void
schedule(WSMethodInvocationRef invocation, CFRunLoopRef loop, CFStringRef mode)
{
    CFReadStreamScheduleWithRunLoop(invocation->stream, loop, mode);
    CFArrayAppendValue(invocation->loops, loop);
    CFArrayAppendValue(invocation->loops, mode);
    if (invocation->timer)
        CFRunLoopAddTimer(loop, invocation->timer, mode);
}

/* Starts it; what goes wrong at once is told like what goes wrong later, by the stream's events. */
static void
start(WSMethodInvocationRef invocation)
{
    CFReadStreamRef stream = invocation->stream;
    if (!CFReadStreamOpen(stream) && invocation->stream == stream) {
        CFStreamError error = CFReadStreamGetError(stream);
        end(invocation, transportFault(error.domain, error.error, @"Stream Error"));
    }
}

CFDictionaryRef
WSMethodInvocationInvoke(WSMethodInvocationRef invocation)
{
    static CFStringRef const mode = CFSTR("com.apple.WebServices.invoke");
    if (!invocation)
        return NULL;
    CFRetain(invocation);
    CFDictionaryRef result = NULL;
    @autoreleasepool {
        _FinchWSOverride *callback = invocation->callback; /* is for one that is scheduled */
        invocation->callback = nil;
        stop(invocation);
        [invocation->result release];
        invocation->result = nil;
        if (begin(invocation)) {
            schedule(invocation, CFRunLoopGetCurrent(), mode);
            start(invocation);
            while (!invocation->result)
                CFRunLoopRunInMode(mode, 60, true);
            result = (CFDictionaryRef)[invocation->result retain];
        } else {
            result = (CFDictionaryRef)[transportFault(-1, errWSInternalError, @"The request could not be made") retain];
        }
        invocation->callback = callback;
    }
    CFRelease(invocation);
    return result;
}

void
WSMethodInvocationSetCallBack(WSMethodInvocationRef invocation, WSMethodInvocationCallBackProcPtr clientCB, WSClientContext *context)
{
    if (!invocation)
        return;
    [invocation->callback release];
    invocation->callback = clientCB ? [[_FinchWSOverride alloc] initWithFunction:(void *)clientCB context:context] : nil;
}

void
WSMethodInvocationScheduleWithRunLoop(WSMethodInvocationRef invocation, CFRunLoopRef runLoop, CFStringRef runLoopMode)
{
    if (!invocation || !runLoop || !runLoopMode)
        return;
    @autoreleasepool {
        BOOL fresh = !invocation->stream;
        if (fresh && !begin(invocation)) {
            end(invocation, transportFault(-1, errWSInternalError, @"The request could not be made"));
            return;
        }
        schedule(invocation, runLoop, runLoopMode);
        if (fresh)
            start(invocation);
    }
}

void
WSMethodInvocationUnscheduleFromRunLoop(WSMethodInvocationRef invocation, CFRunLoopRef runLoop, CFStringRef runLoopMode)
{
    if (!invocation || !runLoop || !runLoopMode || !invocation->stream)
        return;
    CFReadStreamUnscheduleFromRunLoop(invocation->stream, runLoop, runLoopMode);
    for (CFIndex i = CFArrayGetCount(invocation->loops) - 2; i >= 0; i -= 2)
        if (CFArrayGetValueAtIndex(invocation->loops, i) == runLoop && CFEqual(CFArrayGetValueAtIndex(invocation->loops, i + 1), runLoopMode))
            CFArrayReplaceValues(invocation->loops, CFRangeMake(i, 2), NULL, 0);
    if (invocation->timer)
        CFRunLoopRemoveTimer(runLoop, invocation->timer, runLoopMode);
}
