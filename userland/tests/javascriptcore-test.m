// SPDX-License-Identifier: MIT OR Apache-2.0
//
// finch-javascriptcore-test: JavaScriptCore's C and Objective-C API, run against Apple's
// framework and Finch's to compare (tools/host-tests.sh): evaluation, exceptions, value
// conversions, exported objects, blocks, C classes, typed arrays, garbage collection,
// source URLs, contexts on many threads, and enough hot code to reach every compiler tier.

#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>
#import <JavaScriptCore/JavaScriptCore.h>
#include <dlfcn.h>
#include <objc/runtime.h>
#include <pthread.h>
#include <stdatomic.h>

static void section(const char *name) { printf("== %s\n", name); }

static const char *text(id object)
{
    return object ? [NSString stringWithFormat:@"%@", object].UTF8String : "(nil)";
}

// A dictionary's own description has no fixed order.
static NSString *describe(id object)
{
    if ([object isKindOfClass:NSDictionary.class]) {
        NSMutableArray *parts = [NSMutableArray array];
        for (id key in [[object allKeys] sortedArrayUsingSelector:@selector(compare:)])
            [parts addObject:[NSString stringWithFormat:@"%@: %@", key, describe(object[key])]];
        return [NSString stringWithFormat:@"{%@}", [parts componentsJoinedByString:@", "]];
    }
    if ([object isKindOfClass:NSArray.class]) {
        NSMutableArray *parts = [NSMutableArray array];
        for (id item in object) [parts addObject:describe(item)];
        return [NSString stringWithFormat:@"[%@]", [parts componentsJoinedByString:@", "]];
    }
    if ([object isKindOfClass:NSDate.class])
        return [NSString stringWithFormat:@"date %.3f", [object timeIntervalSince1970]];
    if (!object) return @"(nil)";
    const char *kind = [object isKindOfClass:NSString.class] ? "string"
        : [object isKindOfClass:NSNumber.class] ? "number" : class_getName([object class]);
    return [NSString stringWithFormat:@"%s %@", kind, object];
}

// Evaluate, and print the result or the exception.
static JSValue *show(JSContext *context, NSString *script)
{
    context.exception = nil;
    JSValue *value = [context evaluateScript:script];
    if (context.exception) {
        printf("%s -> threw %s\n", script.UTF8String, text(context.exception));
        context.exception = nil;
    } else {
        printf("%s -> %s\n", script.UTF8String, text(value));
    }
    return value;
}

static JSContext *quietContext(void)
{
    JSContext *context = [[JSContext alloc] init];
    context.exceptionHandler = ^(JSContext *c, JSValue *e) { c.exception = e; };
    return context;
}

#pragma mark - Evaluation

static void testEvaluation(void)
{
    section("evaluation");
    JSContext *c = quietContext();
    for (NSString *script in @[
        @"1 + 2", @"0.1 + 0.2", @"'a' + 1", @"[1, [2, 3]]", @"({a: 1})", @"null", @"undefined", @"void 0",
        @"1 / 0", @"-0", @"Object.is(-0, 0)", @"0 / 0", @"1e21", @"123456789012345680000", @"5e-324",
        @"(255).toString(16)", @"(0.000001234).toExponential(3)", @"(1234.5678).toFixed(2)", @"parseInt('0x1f')",
        @"typeof function () {}", @"(function f(a, b) { return a; }).toString()", @"(() => 1).name",
        @"class A { #x = 4; get x() { return this.#x } static s = 1 }; new A().x + A.s",
        @"[3, 1, 2].sort().join()", @"[1, 2, 3].at(-1)", @"[1, 2, 3, 4].findLast(x => x % 2)", @"[3, 1, 2].toSorted()",
        @"Object.groupBy([1, 2, 3], x => x % 2 ? 'odd' : 'even').odd", @"[...'a\\u{1F600}b'].length",
        @"'\\u{1F600}'.length", @"'abc'.replace(/(?<first>a)/, '[$<first>]')", @"/(?<=\\$)\\d+/.exec('cost $42')[0]",
        @"'aBc'.toUpperCase()", @"'I'.toLocaleLowerCase('tr')", @"'\\u00df'.toUpperCase()", @"'e\\u0301'.normalize('NFC').length",
        @"'a-b-c'.replaceAll('-', '+')", @"'x'.padStart(3, 'ab')", @"/\\p{Script=Greek}/u.test('\\u03b1')",
        @"/[\\p{L}--[a-z]]/v.test('a')", @"2n ** 100n", @"BigInt.asIntN(8, 255n)", @"-7n / 2n", @"1n + 1",
        @"JSON.stringify({a: [1, 'x', null], b: undefined, c: new Date(0)})", @"JSON.stringify([1, 2], null, 2)",
        @"JSON.parse('{\"a\": 01}')", @"new Date(0).toISOString()", @"new Date(NaN).getTime()",
        @"new Date(Date.UTC(2024, 1, 29, 12)).toUTCString()", @"Date.parse('2024-02-29T12:00:00Z')",
        @"[...new Set([1, 1, 2])].length", @"new Map([[1, 2]]).get(1)", @"[...(function* () { yield 1; yield 2 })()]",
        @"let {a, ...rest} = {a: 1, b: 2, c: 3}; JSON.stringify(rest)", @"null ?? 'default'", @"({a: null}).a?.b",
        @"Reflect.ownKeys({b: 1, a: 2, 1: 3}).join()", @"new Proxy({}, {get: (t, k) => k}).hello",
        @"Symbol('x').toString()", @"Symbol.for('x').description", @"new WeakRef({}) instanceof WeakRef",
        @"typeof globalThis", @"typeof window", @"typeof console", @"typeof setTimeout", @"typeof WebAssembly",
        @"typeof SharedArrayBuffer", @"typeof Atomics", @"typeof Intl", @"typeof Temporal", @"typeof Iterator",
        @"new Set([1, 2]).union(new Set([3])).size", @"Math.max()", @"Math.hypot(3, 4)", @"Math.clz32(1)", @"Math.fround(5.5)",
        @"Math.sumPrecise ? Math.sumPrecise([0.1, 0.2, 0.3]) : 'none'", @"Array.from({length: 3}, (_, i) => i * i)",
        @"encodeURIComponent('a b\\u00e9&')", @"decodeURIComponent('%zz')", @"escape('\\u0107')", @"unescape('%u0107')",
        @"structuredClone", @"label: for (;;) { break label }", @"with ({q: 7}) q", @"eval('1;;;')", @"new Function('a', 'return a * 2')(21)",
        @"Object.getOwnPropertyNames(globalThis).sort().join(' ')",
    ])
        show(c, script);

    section("Intl");
    for (NSString *script in @[
        @"new Intl.NumberFormat('en-US', {style: 'currency', currency: 'USD'}).format(1234.5)",
        @"new Intl.NumberFormat('de-DE').format(1234567.891)", @"new Intl.NumberFormat('en-IN').format(12345678)",
        @"new Intl.NumberFormat('en', {notation: 'compact'}).format(1234567)",
        @"new Intl.NumberFormat('en', {style: 'unit', unit: 'kilometer-per-hour'}).format(50)",
        @"new Intl.DateTimeFormat('en-US', {timeZone: 'UTC', dateStyle: 'full', timeStyle: 'long'}).format(0)",
        @"new Intl.DateTimeFormat('ja-JP-u-ca-japanese', {timeZone: 'Asia/Tokyo', dateStyle: 'long'}).format(0)",
        @"new Intl.DateTimeFormat('en', {timeZone: 'America/New_York', timeZoneName: 'short', hour: 'numeric'}).format(0)",
        @"new Intl.PluralRules('en', {type: 'ordinal'}).select(22)", @"new Intl.PluralRules('ar').select(3)",
        @"new Intl.RelativeTimeFormat('en', {numeric: 'auto'}).format(-1, 'day')",
        @"new Intl.ListFormat('en', {type: 'conjunction'}).format(['a', 'b', 'c'])",
        @"['z', 'a', '\\u00e4'].sort(new Intl.Collator('sv').compare).join()", @"['z', 'a', '\\u00e4'].sort(new Intl.Collator('de').compare).join()",
        @"new Intl.DisplayNames('fr', {type: 'region'}).of('DE')", @"new Intl.Locale('zh-TW').maximize().toString()",
        @"[...new Intl.Segmenter('en', {granularity: 'word'}).segment('Hello, big world')].length",
        @"Intl.supportedValuesOf('calendar').join()", @"new Intl.DurationFormat('en', {style: 'long'}).format({hours: 1, minutes: 2})",
        @"(1234.5).toLocaleString('fr-FR')", @"new Date(0).toLocaleDateString('en-GB', {timeZone: 'UTC'})",
        @"Intl.getCanonicalLocales('EN-us')", @"new Intl.NumberFormat('xx-invalid-locale-tag-zz-1')",
    ])
        show(c, script);
}

#pragma mark - Exceptions and source positions

static void showError(JSValue *error)
{
    printf("  message %s\n  name %s\n  line %d column %d\n  sourceURL %s\n", text(error[@"message"]), text(error[@"name"]),
           error[@"line"].toInt32, error[@"column"].toInt32, text(error[@"sourceURL"]));
    printf("  stack %s\n", [[text(error[@"stack"]) ? @(text(error[@"stack"])) : @"" stringByReplacingOccurrencesOfString:@"\n" withString:@" | "] UTF8String]);
}

static void testExceptions(void)
{
    section("exceptions");
    JSContext *c = [[JSContext alloc] init];
    c.name = @"exceptions";
    // The default handler stores the exception.
    JSValue *v = [c evaluateScript:@"throw new RangeError('far')"];
    printf("default handler: value %s exception %s\n", text(v), text(c.exception));
    c.exception = nil;

    __block int calls = 0;
    c.exceptionHandler = ^(JSContext *context, JSValue *e) {
        calls++;
        printf("handler: %s, in context %s, current %d\n", text(e), text(context.name), JSContext.currentContext == context);
        showError(e);
    };
    [c evaluateScript:@"\n\n  missing()" withSourceURL:[NSURL URLWithString:@"https://example.com/a.js"]];
    [c evaluateScript:@"function outer() {\n  inner();\n}\nfunction inner() {\n  throw new TypeError('deep');\n}\nouter();"
        withSourceURL:[NSURL fileURLWithPath:@"/tmp/deep.js"]];
    [c evaluateScript:@"var x = ;" withSourceURL:[NSURL URLWithString:@"app:///syntax.js"]];
    [c evaluateScript:@"null.foo"];
    [c evaluateScript:@"undefined.foo.bar"];
    [c evaluateScript:@"let o = {}; o.f()"];
    [c evaluateScript:@"const k = 1; k = 2"];
    [c evaluateScript:@"new Array(-1)"];
    [c evaluateScript:@"let t = tdz; let tdz = 1"];
    [c evaluateScript:@"[].reduce((a, b) => a)"];
    [c evaluateScript:@"//# sourceURL=named.js\nthrow new Error('named')"];
    printf("exception after a handler that doesn't store it: %s; calls %d\n", text(c.exception), calls);

    c = quietContext();
    show(c, @"throw 'a string'");
    show(c, @"throw {toString() { return 'custom' }}");
    show(c, @"throw null");
    show(c, @"(function f() { f() })()");
    show(c, @"try { (function f() { f() })() } catch (e) { e.constructor.name + ': ' + e.message }");
    show(c, @"try { throw new Error('x', {cause: 'why'}) } catch (e) { e.cause }");
    show(c, @"new AggregateError([new Error('1'), new Error('2')], 'both').errors.length");
    show(c, @"Error.stackTraceLimit");
    show(c, @"new SyntaxError('s') instanceof Error");
    show(c, @"'x'.repeat(2 ** 31)");

    // An exception set by a native callback is thrown in the script.
    c[@"fail"] = ^{ JSContext *cur = JSContext.currentContext; cur.exception = [JSValue valueWithNewErrorFromMessage:@"native" inContext:cur]; };
    show(c, @"try { fail(); 'no throw' } catch (e) { 'caught ' + e.message }");
    show(c, @"fail()");
}

#pragma mark - Values

static void testValues(void)
{
    section("values from objects");
    JSContext *c = quietContext();
    c[@"kind"] = [c evaluateScript:@"(v) => v === null ? 'null' : Array.isArray(v) ? 'array' : v instanceof Date ? 'Date' : typeof v"];
    NSArray *objects = @[
        @1, @1.5, @YES, @NO, @(INT64_MAX), [NSNumber numberWithUnsignedLongLong:UINT64_MAX], @(NAN), @"text", @"", @"\U0001F600", [NSNull null], @[@1, @"a", @[]],
        @{@"k": @1, @"n": NSNull.null}, @{@3: @"number key"}, [NSDate dateWithTimeIntervalSince1970:86400.25],
        [NSDecimalNumber decimalNumberWithString:@"1.25"], [NSURL URLWithString:@"http://a/"], [NSData dataWithBytes:"ab" length:2],
        NSObject.class, [NSOrderedSet orderedSetWithObject:@1],
    ];
    for (id object in objects) {
        JSValue *v = [JSValue valueWithObject:object inContext:c];
        printf("%s: kind %s, string %s, same back %d\n", [object isKindOfClass:NSString.class] ? "NSString" : [object isKindOfClass:NSDate.class] ? "NSDate" : text([object isKindOfClass:NSURL.class] ? @"NSURL" : [object isKindOfClass:NSData.class] ? @"NSData" : object),
               text([c[@"kind"] callWithArguments:@[v]]),
               [object isKindOfClass:NSData.class] || [object isKindOfClass:NSURL.class] || [object isKindOfClass:NSOrderedSet.class] ? "(object)" : text(v), [v.toObject isEqual:object]);
    }
    printf("nil object: %s\n", text([JSValue valueWithObject:nil inContext:c]));

    section("values to objects");
    for (NSString *script in @[
        @"1", @"-1.5", @"4294967296", @"NaN", @"Infinity", @"'12px'", @"' 42 '", @"''", @"true", @"false", @"null", @"undefined",
        @"[1, 'two', [3], {four: 4}]", @"({a: 1, b: {c: [2]}})", @"new Date(1000)", @"/x/g", @"new Number(7)", @"new String('s')",
        @"new Boolean(false)", @"[,1]", @"(function () {})", @"({valueOf() { return 9 }})", @"new Map([[1, 2]])", @"10n", @"2n ** 70n",
        @"Symbol('s')", @"new Error('e')", @"new Uint8Array([1, 2])", @"Object.create({inherited: 1}, {own: {value: 2, enumerable: true}})",
    ]) {
        JSValue *v = [c evaluateScript:script];
        printf("%s: undefined %d null %d boolean %d number %d string %d object %d array %d date %d symbol %d bigint %d\n", script.UTF8String,
               v.isUndefined, v.isNull, v.isBoolean, v.isNumber, v.isString, v.isObject, v.isArray, v.isDate, v.isSymbol, v.isBigInt);
        id object = v.toObject;
        BOOL opaque = object && ![object isKindOfClass:NSDictionary.class] && ![object isKindOfClass:NSArray.class] &&
            ![object isKindOfClass:NSString.class] && ![object isKindOfClass:NSNumber.class] && ![object isKindOfClass:NSDate.class];
        printf("  object %s\n", opaque ? class_getName([object class]) : describe(object).UTF8String);
        printf("  bool %d double %g int32 %d uint32 %u", v.toBool, v.toDouble, v.toInt32, v.toUInt32);
        printf(" int64 %lld uint64 %llu number %s string %s\n", v.toInt64, v.toUInt64, text(v.toNumber), text(v.toString));
        NSDate *date = v.toDate;
        printf("  date %s array %s dictionary %s exception %s\n", describe(date).UTF8String, describe(v.toArray).UTF8String,
               describe(v.toDictionary).UTF8String, text(c.exception));
        c.exception = nil;
    }
    JSValue *seven = [c evaluateScript:@"7"];
    printf("toObjectOfClass: %s %s\n", text([seven toObjectOfClass:NSNumber.class]), text([seven toObjectOfClass:NSString.class]));

    section("constructors");
    printf("%s %s %s %s %s\n", text([JSValue valueWithBool:YES inContext:c]), text([JSValue valueWithDouble:2.5 inContext:c]),
           text([JSValue valueWithInt32:-3 inContext:c]), text([JSValue valueWithUInt32:4000000000u inContext:c]), text([JSValue valueWithNullInContext:c]));
    printf("%s %s %s\n", text([JSValue valueWithUndefinedInContext:c]), text([JSValue valueWithNewObjectInContext:c]),
           text([JSValue valueWithNewArrayInContext:c]));
    JSValue *re = [JSValue valueWithNewRegularExpressionFromPattern:@"a+" flags:@"gi" inContext:c];
    printf("%s %d\n", text(re), [re invokeMethod:@"test" withArguments:@[@"xAAy"]].toBool);
    printf("bad regular expression: %s %s\n", text([JSValue valueWithNewRegularExpressionFromPattern:@"(" flags:@"" inContext:c]), text(c.exception));
    c.exception = nil;
    printf("%s %s\n", text([JSValue valueWithNewErrorFromMessage:@"m" inContext:c]), text([JSValue valueWithNewErrorFromMessage:nil inContext:c]));
    printf("%s\n", text([[JSValue valueWithNewSymbolFromDescription:@"sym" inContext:c] valueForProperty:@"description"]));
    printf("%s %s %s %s\n", text([JSValue valueWithNewBigIntFromString:@"123456789012345678901234567890" inContext:c]),
           text([JSValue valueWithNewBigIntFromInt64:INT64_MIN inContext:c]), text([JSValue valueWithNewBigIntFromUInt64:UINT64_MAX inContext:c]),
           text([JSValue valueWithNewBigIntFromDouble:1e20 inContext:c]));
    printf("bad BigInts: %s %s", text([JSValue valueWithNewBigIntFromString:@"12x" inContext:c]), text(c.exception));
    c.exception = nil;
    printf("; %s %s\n", text([JSValue valueWithNewBigIntFromDouble:1.5 inContext:c]), text(c.exception));
    c.exception = nil;

    section("comparison");
    JSValue *a = [c evaluateScript:@"1"], *b = [c evaluateScript:@"'1'"], *big = [c evaluateScript:@"2n"], *nan = [c evaluateScript:@"NaN"];
    printf("%d %d %d %d\n", [a isEqualToObject:b], [a isEqualWithTypeCoercionToObject:b], [a isEqualToObject:@1], [a isEqualToObject:@"1"]);
    printf("%d %d %d %d %d %d\n", (int)[a compareJSValue:big], (int)[big compareJSValue:a], (int)[a compareJSValue:b], (int)[a compareJSValue:nan],
           (int)[big compareInt64:2], (int)[big compareInt64:3]);
    printf("%d %d %d\n", (int)[big compareUInt64:1], (int)[big compareDouble:2.5], (int)[nan compareDouble:1]);
    printf("instance: %d %d\n", [[c evaluateScript:@"[]"] isInstanceOf:c[@"Array"]], [[c evaluateScript:@"[]"] isInstanceOf:c[@"Map"]]);
    [a isInstanceOf:@3];
    printf("isInstanceOf a number: %s\n", text(c.exception));
    c.exception = nil;

    section("properties");
    JSValue *o = [JSValue valueWithNewObjectInContext:c];
    o[@"x"] = @1;
    [o setValue:@"two" forProperty:@"y"];
    [o setValue:@"three" atIndex:3];
    o[5] = @[@5];
    JSValue *symbol = [JSValue valueWithNewSymbolFromDescription:@"key" inContext:c];
    [o setValue:@"by symbol" forProperty:symbol];
    printf("%s %s %s %s %s %s\n", text(o[@"x"]), text([o valueForProperty:@"y"]), text([o valueAtIndex:3]), text(o[5]), text([o valueForProperty:symbol]), text(o[@"none"]));
    printf("has %d %d %d; delete %d %d; has %d\n", [o hasProperty:@"x"], [o hasProperty:@"z"], [o hasProperty:symbol], [o deleteProperty:@"x"],
           [o deleteProperty:@"z"], [o hasProperty:@"x"]);
    [o defineProperty:@"fixed" descriptor:@{JSPropertyDescriptorValueKey: @8, JSPropertyDescriptorWritableKey: @NO,
        JSPropertyDescriptorEnumerableKey: @NO, JSPropertyDescriptorConfigurableKey: @NO}];
    o[@"fixed"] = @9;
    printf("fixed %s exception %s delete %d keys %s\n", text(o[@"fixed"]), text(c.exception), [o deleteProperty:@"fixed"],
           text([c[@"Object"] invokeMethod:@"keys" withArguments:@[o]]));
    __block int stored = 0;
    [o defineProperty:@"accessor" descriptor:@{JSPropertyDescriptorGetKey: ^{ return stored * 2; },
        JSPropertyDescriptorSetKey: ^(int v) { stored = v; }}];
    o[@"accessor"] = @21;
    printf("accessor %s\n", text(o[@"accessor"]));
    [[c evaluateScript:@"undefined"] valueForProperty:@"q"];
    printf("property of undefined: %s\n", text(c.exception));
    c.exception = nil;

    section("structures");
    JSValue *p = [JSValue valueWithPoint:CGPointMake(1, 2) inContext:c], *r = [JSValue valueWithRange:NSMakeRange(3, 4) inContext:c];
    JSValue *rect = [JSValue valueWithRect:CGRectMake(1, 2, 3, 4) inContext:c], *s = [JSValue valueWithSize:CGSizeMake(5, 6) inContext:c];
    for (JSValue *v in @[p, r, rect, s]) printf("%s ", text([c[@"JSON"] invokeMethod:@"stringify" withArguments:@[v]]));
    printf("\n%s %s %s %s\n", text(NSStringFromRange(r.toRange)), text(NSStringFromRect(rect.toRect)), text(NSStringFromSize(s.toSize)), text(NSStringFromPoint(p.toPoint)));
    printf("rect of a point %s\n", text(NSStringFromRect(p.toRect)));

    section("calling");
    JSValue *f = [c evaluateScript:@"(function (a, b) { return this === undefined ? 'u' : typeof this + (a + b) })"];
    printf("%s %s\n", text([f callWithArguments:@[@1, @2]]), text([f callWithArguments:nil]));
    printf("%s\n", text([[c[@"Date"] constructWithArguments:@[@0]] invokeMethod:@"toISOString" withArguments:@[]]));
    [[c evaluateScript:@"3"] callWithArguments:@[]];
    printf("call a number: %s\n", text(c.exception));
    c.exception = nil;
    [o invokeMethod:@"nope" withArguments:@[]];
    printf("missing method: %s\n", text(c.exception));
    c.exception = nil;

    section("promises");
    c[@"log"] = ^(NSString *line) { printf("  log %s\n", line.UTF8String); };
    [c evaluateScript:@"Promise.resolve(1).then(v => { log('then ' + v); return Promise.reject(new Error('r')) }).catch(e => log('catch ' + e.message)).finally(() => log('finally')); log('first')"];
    __block JSValue *later;
    JSValue *promise = [JSValue valueWithNewPromiseInContext:c fromExecutor:^(JSValue *resolve, JSValue *reject) { (void)reject; later = resolve; }];
    c[@"promise"] = promise;
    [c evaluateScript:@"(async () => { log('awaiting'); log('got ' + await promise) })()"];
    [later callWithArguments:@[@"value"]];
    later = nil;
    c[@"settled"] = @[[JSValue valueWithNewPromiseResolvedWithResult:@3 inContext:c], [JSValue valueWithNewPromiseRejectedWithReason:@"no" inContext:c]];
    [c evaluateScript:@"Promise.allSettled(settled).then(r => log(JSON.stringify(r)))"];
    [c evaluateScript:@"(async () => { for await (const x of (async function* () { yield 1; yield 2 })()) log(x) })()"];
}

#pragma mark - Exported objects

@protocol FinchShapeExport <JSExport>
@property (nonatomic) double width;
@property (nonatomic, readonly) double area;
@property (nonatomic, copy) NSString *title;
@property (nonatomic, getter=isHidden) BOOL hidden;
+ (instancetype)shapeWithWidth:(double)width;
+ (NSString *)kind;
- (instancetype)initWithWidth:(double)width title:(NSString *)title;
- (void)growBy:(double)amount times:(int)times;
- (id)echo:(id)value;
- (CGRect)frameAt:(CGPoint)origin;
- (NSString *)join:(NSArray *)parts with:(NSDictionary *)options;
- (JSValue *)callBack:(JSValue *)function;
JSExportAs(scaled, - (double)scaleWidth:(double)width by:(double)factor);
@end

@interface FinchShape : NSObject <FinchShapeExport>
- (void)hiddenMethod;
@end

@implementation FinchShape
@synthesize width = _width, title = _title, hidden = _hidden;
+ (instancetype)shapeWithWidth:(double)width { return [[self alloc] initWithWidth:width title:@"made"]; }
+ (NSString *)kind { return @"shape"; }
- (instancetype)initWithWidth:(double)width title:(NSString *)title
{
    if ((self = [super init])) { _width = width; _title = [title copy]; }
    return self;
}
- (double)area { return _width * _width; }
- (void)growBy:(double)amount times:(int)times { _width += amount * times; }
- (id)echo:(id)value { return value; }
- (CGRect)frameAt:(CGPoint)origin { return CGRectMake(origin.x, origin.y, _width, _width); }
- (NSString *)join:(NSArray *)parts with:(NSDictionary *)options { return [parts componentsJoinedByString:options[@"separator"]]; }
- (JSValue *)callBack:(JSValue *)function { return [function callWithArguments:@[self]]; }
- (double)scaleWidth:(double)width by:(double)factor { return width * factor; }
- (void)hiddenMethod { }
- (NSString *)description { return [NSString stringWithFormat:@"<shape %g>", _width]; }
@end

@interface FinchRoundShape : FinchShape
@end
@implementation FinchRoundShape
@end

static void testExport(void)
{
    section("JSExport");
    JSContext *c = quietContext();
    FinchShape *shape = [[FinchShape alloc] initWithWidth:3 title:@"t"];
    c[@"shape"] = shape;
    c[@"Shape"] = FinchShape.class;
    c[@"round"] = [[FinchRoundShape alloc] initWithWidth:2 title:@"r"];
    for (NSString *script in @[
        @"shape", @"typeof shape", @"shape.width", @"shape.area", @"shape.width = 4; shape.area", @"shape.area = 1; shape.area", @"shape.title = 'new'; shape.title",
        @"shape.hidden", @"shape.isHidden", @"shape.hidden = true; shape.hidden", @"shape.growByTimes(0.5, 2); shape.width", @"shape.growBy",
        @"shape.scaled(3, 7)", @"shape.scaleWidthBy", @"shape.hiddenMethod", @"JSON.stringify(shape.frameAt({x: 1, y: 2}))",
        @"shape.joinWith([1, 'b'], {separator: '/'})", @"shape.echo(shape) === shape", @"shape.echo([1, {a: 2}])", @"shape.echo(undefined)", @"shape.echo(null)",
        @"shape.callBack(s => s.width + 1)", @"shape.growByTimes('2', '1'); shape.width", @"shape.growByTimes()", @"shape.width",
        @"Shape.kind()", @"Shape.shapeWithWidth(6).title", @"new Shape(9, 'n').area", @"Shape(1)", @"new Shape(1, 'q') instanceof Shape", @"round instanceof Shape",
        @"round.area", @"Object.getOwnPropertyNames(Object.getPrototypeOf(shape)).sort().join()", @"Object.getOwnPropertyNames(Shape).sort().join()",
        @"shape.growByTimes.call({}, 1, 2)", @"Object.prototype.toString.call(shape)", @"Shape", @"shape.extra = 5; shape.extra", @"shape.growByTimes.length",
    ])
        show(c, script);
    printf("native %g %s %d\n", shape.width, text(shape.title), shape.hidden);
    printf("same object back %d, class back %d\n", c[@"shape"].toObject == shape, c[@"Shape"].toObject == (id)FinchShape.class);
    printf("toObjectOfClass %d %s\n", [c[@"shape"] toObjectOfClass:FinchShape.class] == shape, text([c[@"shape"] toObjectOfClass:NSString.class]));
    c[@"plain"] = [[NSObject alloc] init];
    printf("no exports: %s\n", text([c evaluateScript:@"Object.getOwnPropertyNames(Object.getPrototypeOf(plain)).join()"]));
}

#pragma mark - Blocks

static void testBlocks(void)
{
    section("blocks");
    JSContext *c = quietContext();
    c[@"add"] = ^(int a, double b) { return a + b; };
    c[@"types"] = ^(BOOL b, NSString *s, NSNumber *n, NSArray *a, NSDictionary *d, JSValue *v) {
        return [NSString stringWithFormat:@"%d %@ %@ %@ %@ %@", b, s, n, describe(a), describe(d), v];
    };
    c[@"where"] = ^{
        JSContext *cur = JSContext.currentContext;
        return [NSString stringWithFormat:@"this %@ callee %@ arguments %@", JSContext.currentThis, JSContext.currentCallee ? @"yes" : @"no",
            [[JSContext.currentArguments valueForKey:@"description"] componentsJoinedByString:@","]] ?: cur.name;
    };
    c[@"point"] = ^(CGPoint p) { return CGPointMake(p.y, p.x); };
    c[@"unsignedInt"] = ^(unsigned v) { return v; };
    c[@"longLong"] = ^(long long v) { return v; };
    c[@"character"] = ^(char v) { return v; };
    c[@"date"] = ^(NSDate *d) { return d.timeIntervalSince1970; };
    for (NSString *script in @[
        @"add(1, 2.5)", @"add('3', '4')", @"add(1.9)", @"add.length", @"typeof add", @"types(1, 2, '3', [4], {a: 5}, 6)", @"types()", @"where(1, 'x')",
        @"where.call('self', [1, 2])", @"JSON.stringify(point({x: 1, y: 2}))", @"unsignedInt(-1)", @"unsignedInt(2 ** 33 + 5)", @"longLong(2 ** 40)", @"character(65)",
        @"date(new Date(5000))", @"new add(1, 2)", @"[1, 2].map(add)",
    ])
        show(c, script);
    printf("outside a callback: %s %s %s\n", text(JSContext.currentContext), text(JSContext.currentThis), text(JSContext.currentArguments));
    NSString *(^block)(void) = ^{ return @"back"; };
    c[@"block"] = block;
    printf("block round trip %d\n", c[@"block"].toObject == (id)block);
}

#pragma mark - The C API

static char *string(JSStringRef s)
{
    static char buffer[8][512];
    static int next;
    char *b = buffer[next++ % 8];
    if (!s) return strcpy(b, "(null)");
    JSStringGetUTF8CString(s, b, sizeof buffer[0]);
    return b;
}
static char *valueString(JSContextRef c, JSValueRef v)
{
    if (!v) return string(NULL);
    JSStringRef s = JSValueToStringCopy(c, v, NULL);
    char *b = string(s);
    if (s) JSStringRelease(s);
    return b;
}
static JSValueRef evaluate(JSContextRef c, const char *script)
{
    JSStringRef s = JSStringCreateWithUTF8CString(script);
    JSValueRef exception = NULL, v = JSEvaluateScript(c, s, NULL, NULL, 1, &exception);
    JSStringRelease(s);
    if (exception) printf("  threw %s\n", valueString(c, exception));
    return v;
}

static _Atomic int initialized, finalized;
static void initialize(JSContextRef c, JSObjectRef o) { (void)c; (void)o; atomic_fetch_add(&initialized, 1); }
static void finalize(JSObjectRef o) { (void)o; atomic_fetch_add(&finalized, 1); }
static bool hasProperty(JSContextRef c, JSObjectRef o, JSStringRef name) { (void)c; (void)o; return JSStringIsEqualToUTF8CString(name, "dynamic"); }
static JSValueRef getProperty(JSContextRef c, JSObjectRef o, JSStringRef name, JSValueRef *e)
{
    (void)o;
    if (JSStringIsEqualToUTF8CString(name, "dynamic")) return JSValueMakeNumber(c, 77);
    if (JSStringIsEqualToUTF8CString(name, "explodes")) *e = JSValueMakeNumber(c, 13);
    return NULL;
}
static bool setProperty(JSContextRef c, JSObjectRef o, JSStringRef name, JSValueRef v, JSValueRef *e)
{
    (void)o; (void)e;
    if (!JSStringIsEqualToUTF8CString(name, "dynamic")) return false;
    printf("  set dynamic to %s\n", valueString(c, v));
    return true;
}
static bool deleteProperty(JSContextRef c, JSObjectRef o, JSStringRef name, JSValueRef *e)
{
    (void)c; (void)o; (void)e;
    return JSStringIsEqualToUTF8CString(name, "dynamic");
}
static void getNames(JSContextRef c, JSObjectRef o, JSPropertyNameAccumulatorRef names)
{
    (void)c; (void)o;
    JSStringRef s = JSStringCreateWithUTF8CString("dynamic");
    JSPropertyNameAccumulatorAddName(names, s);
    JSStringRelease(s);
}
static JSValueRef call(JSContextRef c, JSObjectRef f, JSObjectRef this, size_t n, const JSValueRef a[], JSValueRef *e)
{
    (void)f; (void)e;
    printf("  called with %zu arguments, first %s, this is object %d\n", n, n ? valueString(c, a[0]) : "-", JSValueIsObject(c, this));
    return JSValueMakeNumber(c, (double)n);
}
static JSObjectRef construct(JSContextRef c, JSObjectRef f, size_t n, const JSValueRef a[], JSValueRef *e)
{
    (void)f;
    return JSObjectMakeArray(c, n, a, e);
}
static bool hasInstance(JSContextRef c, JSObjectRef f, JSValueRef v, JSValueRef *e) { (void)f; (void)e; return JSValueIsNumber(c, v); }
static JSValueRef convert(JSContextRef c, JSObjectRef o, JSType type, JSValueRef *e)
{
    (void)o; (void)e;
    if (type == kJSTypeNumber) return JSValueMakeNumber(c, 5);
    if (type != kJSTypeString) return NULL;
    JSStringRef s = JSStringCreateWithUTF8CString("converted");
    JSValueRef v = JSValueMakeString(c, s);
    JSStringRelease(s);
    return v;
}
static JSValueRef getStatic(JSContextRef c, JSObjectRef o, JSStringRef name, JSValueRef *e)
{
    (void)name; (void)e;
    return JSValueMakeNumber(c, *(int *)JSObjectGetPrivate(o));
}
static bool setStatic(JSContextRef c, JSObjectRef o, JSStringRef name, JSValueRef v, JSValueRef *e)
{
    (void)name;
    *(int *)JSObjectGetPrivate(o) = (int)JSValueToNumber(c, v, e);
    return true;
}

static void testCAPI(void)
{
    section("C strings");
    const JSChar chars[] = {'h', 0xe9, 0xd83d, 0xde00};
    JSStringRef s = JSStringCreateWithCharacters(chars, 4), u = JSStringCreateWithUTF8CString("h\u00e9\U0001F600");
    char small[4] = "zzz";
    printf("length %zu equal %d max %zu", JSStringGetLength(s), JSStringIsEqual(s, u), JSStringGetMaximumUTF8CStringSize(s));
    printf(" copied %zu '%s'", JSStringGetUTF8CString(s, small, sizeof small), small);
    printf(" full %s first %x\n", string(s), JSStringGetCharactersPtr(s)[0]);
    CFStringRef cf = JSStringCopyCFString(NULL, s);
    JSStringRef fromCF = JSStringCreateWithCFString(cf);
    printf("CF length %ld, back equal %d, C string %d\n", CFStringGetLength(cf), JSStringIsEqual(fromCF, s), JSStringIsEqualToUTF8CString(s, "h"));
    CFRelease(cf);
    JSStringRelease(fromCF);
    JSStringRelease(JSStringRetain(s));
    JSStringRelease(s);
    JSStringRelease(u);

    section("C contexts");
    JSContextGroupRef group = JSContextGroupCreate();
    JSGlobalContextRef c = JSGlobalContextCreateInGroup(group, NULL), c2 = JSGlobalContextCreateInGroup(group, NULL);
    printf("same group %d, global context %d\n", JSContextGetGroup(c) == JSContextGetGroup(c2), JSContextGetGlobalContext(c) == c);
    JSStringRef name = JSStringCreateWithUTF8CString("named");
    printf("name %s", string(JSGlobalContextCopyName(c)));
    JSGlobalContextSetName(c, name);
    printf(" then %s; inspectable %d", string(JSGlobalContextCopyName(c)), JSGlobalContextIsInspectable(c));
    JSGlobalContextSetInspectable(c, true);
    printf(" then %d\n", JSGlobalContextIsInspectable(c));
    JSGlobalContextSetInspectable(c, false);
    JSStringRelease(name);
    // Values pass between contexts of one group.
    JSValueRef shared = evaluate(c, "({from: 'first'})");
    JSStringRef key = JSStringCreateWithUTF8CString("shared");
    JSObjectSetProperty(c2, JSContextGetGlobalObject(c2), key, shared, kJSPropertyAttributeReadOnly | kJSPropertyAttributeDontEnum, NULL);
    printf("shared %s\n", valueString(c2, evaluate(c2, "shared.from + ' ' + (shared instanceof Object) + ' ' + (shared = 1, shared.from) + ' ' + Object.keys(globalThis).includes('shared')")));

    section("C evaluation");
    JSStringRef script = JSStringCreateWithUTF8CString("\nthrow new Error(this.from)"), url = JSStringCreateWithUTF8CString("http://x/y.js");
    JSValueRef e = NULL;
    JSEvaluateScript(c, script, (JSObjectRef)shared, url, 10, &e);
    JSStringRef line = JSStringCreateWithUTF8CString("line"), source = JSStringCreateWithUTF8CString("sourceURL");
    printf("threw %s line %s url %s\n", valueString(c, e), valueString(c, JSObjectGetProperty(c, (JSObjectRef)e, line, NULL)),
           valueString(c, JSObjectGetProperty(c, (JSObjectRef)e, source, NULL)));
    JSStringRef bad = JSStringCreateWithUTF8CString("a b");
    e = NULL;
    printf("syntax %d %d", JSCheckScriptSyntax(c, script, NULL, 1, NULL), JSCheckScriptSyntax(c, bad, url, 7, &e));
    printf(" %s line %s\n", valueString(c, e), valueString(c, JSObjectGetProperty(c, (JSObjectRef)e, line, NULL)));

    section("C values");
    const char *scripts[] = {"undefined", "null", "true", "3.7", "'s'", "({})", "Symbol('q')", "5n", "[]", "new Date(0)", "'99'", "-1", "2 ** 63", "(-1n)"};
    for (size_t i = 0; i < sizeof scripts / sizeof *scripts; i++) {
        JSValueRef v = evaluate(c, scripts[i]);
        printf("%s: type %d", scripts[i], JSValueGetType(c, v));
        printf(" is %d%d%d%d%d%d%d%d%d%d", JSValueIsUndefined(c, v), JSValueIsNull(c, v), JSValueIsBoolean(c, v), JSValueIsNumber(c, v),
               JSValueIsString(c, v), JSValueIsSymbol(c, v), JSValueIsBigInt(c, v), JSValueIsObject(c, v), JSValueIsArray(c, v), JSValueIsDate(c, v));
        e = NULL;
        double number = JSValueToNumber(c, v, &e);
        printf(" boolean %d number %g%s", JSValueToBoolean(c, v), number, e ? " (threw)" : "");
        e = NULL;
        int32_t i32 = JSValueToInt32(c, v, &e);
        uint32_t u32 = JSValueToUInt32(c, v, NULL);
        int64_t i64 = JSValueToInt64(c, v, NULL);
        uint64_t u64 = JSValueToUInt64(c, v, NULL);
        printf(" ints %d %u %lld %llu%s", i32, u32, i64, u64, e ? " (threw)" : "");
        e = NULL;
        JSStringRef json = JSValueCreateJSONString(c, v, 0, &e);
        printf(" JSON %s%s", string(json), e ? " (threw)" : "");
        if (json) JSStringRelease(json);
        e = NULL;
        JSObjectRef object = JSValueToObject(c, v, &e);
        printf(" object %d%s\n", object != NULL, e ? " (threw)" : "");
    }
    JSStringRef json = JSStringCreateWithUTF8CString("{\"a\": [1, {\"b\": null}]}"), badJSON = JSStringCreateWithUTF8CString("{a}");
    JSValueRef parsed = JSValueMakeFromJSONString(c, json);
    JSStringRef pretty = JSValueCreateJSONString(c, parsed, 3, NULL);
    printf("%s; bad %d\n", string(pretty), JSValueMakeFromJSONString(c, badJSON) == NULL);
    JSStringRelease(pretty);
    JSValueRef one = JSValueMakeNumber(c, 1), oneString = evaluate(c, "'1'"), array = evaluate(c, "[]");
    JSStringRef digits = JSStringCreateWithUTF8CString("0x1F");
    printf("equal %d %d; compare %d %d %d %d\n", JSValueIsEqual(c, one, oneString, NULL), JSValueIsStrictEqual(c, one, oneString),
           JSValueCompare(c, one, JSBigIntCreateWithInt64(c, 2, NULL), NULL), JSValueCompareInt64(c, one, 1, NULL), JSValueCompareUInt64(c, one, 0, NULL),
           JSValueCompareDouble(c, one, NAN, NULL));
    printf("BigInt %s %s %s %s\n", valueString(c, JSBigIntCreateWithDouble(c, 1e15, NULL)), valueString(c, JSBigIntCreateWithInt64(c, -9, NULL)),
           valueString(c, JSBigIntCreateWithUInt64(c, UINT64_MAX, NULL)), valueString(c, JSBigIntCreateWithString(c, digits, NULL)));

    section("C objects");
    JSObjectRef object = (JSObjectRef)parsed;
    JSStringRef a = JSStringCreateWithUTF8CString("a"), b = JSStringCreateWithUTF8CString("b");
    printf("has %d %d delete %d has %d\n", JSObjectHasProperty(c, object, a), JSObjectHasProperty(c, object, b), JSObjectDeleteProperty(c, object, a, NULL), JSObjectHasProperty(c, object, a));
    JSObjectSetPropertyForKey(c, object, JSValueMakeSymbol(c, a), one, kJSPropertyAttributeNone, NULL);
    JSObjectSetPropertyForKey(c, object, one, oneString, kJSPropertyAttributeDontDelete, NULL);
    JSObjectSetProperty(c, object, b, one, kJSPropertyAttributeDontEnum, NULL);
    printf("key %d %s delete %d\n", JSObjectHasPropertyForKey(c, object, one, NULL), valueString(c, JSObjectGetPropertyForKey(c, object, one, NULL)), JSObjectDeletePropertyForKey(c, object, one, NULL));
    JSPropertyNameArrayRef names = JSObjectCopyPropertyNames(c, object);
    printf("names %zu", JSPropertyNameArrayGetCount(names));
    for (size_t i = 0; i < JSPropertyNameArrayGetCount(names); i++) printf(" %s", string(JSPropertyNameArrayGetNameAtIndex(names, i)));
    JSPropertyNameArrayRelease(JSPropertyNameArrayRetain(names));
    JSPropertyNameArrayRelease(names);
    JSValueRef args[] = {one, oneString};
    JSObjectRef made = JSObjectMakeArray(c, 2, args, NULL);
    JSObjectSetPropertyAtIndex(c, made, 4, one, NULL);
    printf("; array %s [1] %s\n", valueString(c, made), valueString(c, JSObjectGetPropertyAtIndex(c, made, 1, NULL)));
    JSStringRef pattern = JSStringCreateWithUTF8CString("a.c"), flags = JSStringCreateWithUTF8CString("i");
    JSValueRef expression[] = {JSValueMakeString(c, pattern), JSValueMakeString(c, flags)};
    printf("%s %s", valueString(c, JSObjectMakeRegExp(c, 2, expression, NULL)), valueString(c, JSObjectMakeError(c, 1, expression, NULL)));
    JSValueRef zero = JSValueMakeNumber(c, 0);
    JSObjectRef date = JSObjectMakeDate(c, 1, &zero, NULL);
    printf(" date %g\n", JSValueToNumber(c, date, NULL));
    JSStringRef parameters[] = {a, b}, body = JSStringCreateWithUTF8CString("return a * 10 + b"), fname = JSStringCreateWithUTF8CString("combine");
    JSObjectRef function = JSObjectMakeFunction(c, fname, 2, parameters, body, url, 1, NULL);
    printf("%s -> %s; function %d constructor %d %d\n", valueString(c, function), valueString(c, JSObjectCallAsFunction(c, function, NULL, 2, args, NULL)),
           JSObjectIsFunction(c, function), JSObjectIsConstructor(c, function), JSObjectIsFunction(c, made));
    e = NULL;
    JSObjectMakeFunction(c, NULL, 0, NULL, bad, url, 3, &e);
    printf("bad body: %s\n", valueString(c, e));
    JSObjectRef resolve, reject, promise = JSObjectMakeDeferredPromise(c, &resolve, &reject, NULL);
    printf("promise %s %d %d\n", valueString(c, promise), JSObjectIsFunction(c, resolve), JSObjectIsFunction(c, reject));
    printf("prototype %d", JSValueIsStrictEqual(c, JSObjectGetPrototype(c, made), evaluate(c, "Array.prototype")));
    JSObjectSetPrototype(c, made, JSValueMakeNull(c));
    printf(" null %d; array constructor %d\n", JSValueIsNull(c, JSObjectGetPrototype(c, made)), JSValueIsInstanceOfConstructor(c, array, (JSObjectRef)evaluate(c, "Array"), NULL));

    section("C classes");
    JSStaticValue values[] = {{"counter", getStatic, setStatic, kJSPropertyAttributeNone}, {0}};
    JSStaticFunction functions[] = {{"method", call, kJSPropertyAttributeDontEnum}, {0}};
    JSClassDefinition parentDefinition = kJSClassDefinitionEmpty, definition = kJSClassDefinitionEmpty;
    parentDefinition.className = "Parent";
    parentDefinition.staticFunctions = functions;
    JSClassRef parent = JSClassCreate(&parentDefinition);
    definition = (JSClassDefinition){.className = "Custom", .parentClass = parent, .staticValues = values, .initialize = initialize, .finalize = finalize,
        .hasProperty = hasProperty, .getProperty = getProperty, .setProperty = setProperty, .deleteProperty = deleteProperty, .getPropertyNames = getNames,
        .callAsFunction = call, .callAsConstructor = construct, .hasInstance = hasInstance, .convertToType = convert};
    JSClassRef class = JSClassCreate(&definition);
    int counter = 40;
    JSObjectRef custom = JSObjectMake(c, class, &counter);
    JSStringRef customName = JSStringCreateWithUTF8CString("custom");
    JSObjectSetProperty(c, JSContextGetGlobalObject(c), customName, custom, kJSPropertyAttributeNone, NULL);
    printf("of class %d parent %d plain %d private %d\n", JSValueIsObjectOfClass(c, custom, class), JSValueIsObjectOfClass(c, custom, parent),
           JSValueIsObjectOfClass(c, made, class), JSObjectGetPrivate(custom) == &counter);
    const char *uses[] = {"custom.dynamic", "custom.dynamic = 6", "custom.explodes", "delete custom.dynamic", "custom.counter += 2", "custom.method('m')", "custom(1, 2, 3)",
        "new custom(4, 5).length", "3 instanceof custom", "'' instanceof custom", "`${custom}`", "custom * 2", "Object.keys(custom).join()", "custom.other = 1; custom.other",
        "Object.prototype.toString.call(custom)", "typeof custom", "'method' in custom", "custom.method === custom.method"};
    for (size_t i = 0; i < sizeof uses / sizeof *uses; i++) printf("%s -> %s\n", uses[i], valueString(c, evaluate(c, uses[i])));
    printf("counter %d; initialized %d; private set %d on a plain object %d\n", counter, initialized, JSObjectSetPrivate(custom, &counter), JSObjectSetPrivate(made, &counter));
    JSObjectRef callback = JSObjectMakeFunctionWithCallback(c, fname, call), constructor = JSObjectMakeConstructor(c, class, NULL);
    printf("%s %s\n", valueString(c, callback), valueString(c, JSObjectCallAsConstructor(c, constructor, 0, NULL, NULL)));
    JSObjectDeleteProperty(c, JSContextGetGlobalObject(c), customName, NULL);
    JSClassRelease(JSClassRetain(class));

    JSGlobalContextRelease(JSGlobalContextRetain(c));
    JSGlobalContextRelease(c);
    JSGlobalContextRelease(c2);
    JSContextGroupRelease(group);
    printf("all finalized with their group: %d\n", initialized == finalized);
}

#pragma mark - Typed arrays

static void deallocate(void *bytes, void *context) { *(int *)context += 1; free(bytes); }

static void testTypedArrays(void)
{
    section("typed arrays");
    int freed = 0;
    @autoreleasepool {
        JSContext *context = quietContext();
        JSContextRef c = context.JSGlobalContextRef;
        const char *names[] = {"Int8", "Int16", "Int32", "Uint8", "Uint8Clamped", "Uint16", "Uint32", "Float32", "Float64", "ArrayBuffer", "None", "BigInt64", "BigUint64"};
        for (int type = 0; type <= kJSTypedArrayTypeBigUint64Array; type++) {
            JSValueRef e = NULL;
            JSObjectRef array = JSObjectMakeTypedArray(c, (JSTypedArrayType)type, 3, &e);
            printf("%s: ", names[type]);
            if (!array) { printf("none, exception %s\n", valueString(c, e)); continue; }
            e = NULL;
            printf("type %d length %zu bytes %zu", JSValueGetTypedArrayType(c, array, NULL), JSObjectGetTypedArrayLength(c, array, &e), JSObjectGetTypedArrayByteLength(c, array, NULL));
            context[@"array"] = [JSValue valueWithJSValueRef:array inContext:context];
            [context evaluateScript:@"try { array[0] = -1; array[1] = 300; array[2] = 1.5 } catch (e) { array[0] = -1n; array[1] = 2n ** 65n + 7n }"];
            printf(" values %s\n", valueString(c, array));
        }
        unsigned char *bytes = calloc(1, 16);
        for (int i = 0; i < 16; i++) bytes[i] = (unsigned char)i;
        JSObjectRef buffer = JSObjectMakeArrayBufferWithBytesNoCopy(c, bytes, 16, deallocate, &freed, NULL);
        printf("buffer %zu same bytes %d\n", JSObjectGetArrayBufferByteLength(c, buffer, NULL), JSObjectGetArrayBufferBytesPtr(c, buffer, NULL) == bytes);
        JSObjectRef view = JSObjectMakeTypedArrayWithArrayBufferAndOffset(c, kJSTypedArrayTypeUint16Array, buffer, 4, 3, NULL);
        printf("view %s offset %zu length %zu same buffer %d pointer %d\n", valueString(c, view), JSObjectGetTypedArrayByteOffset(c, view, NULL), JSObjectGetTypedArrayLength(c, view, NULL),
               JSValueIsStrictEqual(c, JSObjectGetTypedArrayBuffer(c, view, NULL), buffer), (int)((unsigned char *)JSObjectGetTypedArrayBytesPtr(c, view, NULL) - bytes));
        printf("whole %s\n", valueString(c, JSObjectMakeTypedArrayWithArrayBuffer(c, kJSTypedArrayTypeInt32Array, buffer, NULL)));
        JSValueRef e = NULL;
        JSObjectRef misaligned = JSObjectMakeTypedArrayWithArrayBufferAndOffset(c, kJSTypedArrayTypeInt32Array, buffer, 3, 1, &e);
        printf("misaligned %d %s\n", misaligned != NULL, valueString(c, e));
        e = NULL;
        misaligned = JSObjectMakeTypedArrayWithArrayBufferAndOffset(c, kJSTypedArrayTypeInt32Array, buffer, 8, 9, &e);
        printf("too long %d %s\n", misaligned != NULL, valueString(c, e));
        context[@"view"] = [JSValue valueWithJSValueRef:view inContext:context];
        [context evaluateScript:@"view[0] = 0xffff"];
        printf("written through %d %d\n", bytes[4], bytes[5]);
        JSObjectRef floats = JSObjectMakeTypedArrayWithBytesNoCopy(c, kJSTypedArrayTypeFloat64Array, calloc(2, 8), 16, deallocate, &freed, NULL);
        printf("floats %s\n", valueString(c, floats));
        show(context, @"let grow = new ArrayBuffer(4, {maxByteLength: 8}); let g = new Uint8Array(grow); grow.resize(8); g.length");
        show(context, @"let moved = grow.transfer(); grow.detached + ' ' + moved.byteLength + ' ' + g.length");
        show(context, @"new DataView(new Uint8Array([1, 2, 3, 4]).buffer).getUint16(1, true)");
        show(context, @"new Float16Array([1.1])[0]");
        show(context, @"new Uint8Array([1, 2]).toBase64()");
        show(context, @"Uint8Array.fromHex('0aff').join()");
    }
    printf("deallocators run with their context: %d\n", freed);
}

#pragma mark - Garbage collection

@interface FinchOwner : NSObject
@property (nonatomic, strong) JSManagedValue *callback;
@end
@implementation FinchOwner
@end

static _Atomic int deallocated;
@protocol FinchCountedExport <JSExport>
@end
@interface FinchCounted : NSObject <FinchCountedExport>
@end
@implementation FinchCounted
- (void)dealloc { atomic_fetch_add(&deallocated, 1); }
@end

// JSGarbageCollect only asks for a collection soon; this private call, which both export, does one.
extern void JSSynchronousGarbageCollectForDebugging(JSContextRef);

static void collect(JSContext *c)
{
    // The collector scans the stack conservatively: clear what earlier calls left on it.
    volatile char clear[16384];
    memset((void *)clear, 0, sizeof clear);
    for (int i = 0; i < 3; i++) JSSynchronousGarbageCollectForDebugging(c.JSGlobalContextRef);
}

static __attribute__((noinline)) void makeGarbage(JSContext *c, FinchOwner *kept, NSMutableArray<JSManagedValue *> *weak)
{
    @autoreleasepool {
        JSValue *callback = [c evaluateScript:@"(() => 'kept')"];
        kept.callback = [JSManagedValue managedValueWithValue:callback];
        [c.virtualMachine addManagedReference:kept.callback withOwner:kept];
        for (int i = 0; i < 200; i++)
            [weak addObject:[JSManagedValue managedValueWithValue:[c evaluateScript:@"({big: new Array(100).fill(1)})"]]];
        [weak addObject:[[JSManagedValue alloc] initWithValue:[c evaluateScript:@"5"]]];
        for (int i = 0; i < 200; i++) {
            c[@"counted"] = [[FinchCounted alloc] init];
            [c evaluateScript:@"counted.self = counted"];
        }
        c[@"counted"] = nil;
    }
}

static void testCollection(void)
{
    section("garbage collection");
    @autoreleasepool {
        JSContext *c = quietContext();
        FinchOwner *kept = [[FinchOwner alloc] init];
        c[@"owner"] = kept;  // a wrapper the script can reach keeps its managed references
        NSMutableArray<JSManagedValue *> *weak = [NSMutableArray array];
        makeGarbage(c, kept, weak);
        collect(c);
        @autoreleasepool {
            int alive = 0;
            for (JSManagedValue *m in weak) alive += m.value.isObject;
            printf("managed: kept %s; most unowned gone %d; a number stays %s\n", text([kept.callback.value callWithArguments:@[]]), alive < 50, text(weak.lastObject.value));
        }
        printf("most wrapped objects released %d\n", deallocated > 150);
        // Wrappers go with their context, whatever a stray word on the stack held.
        [c.virtualMachine removeManagedReference:kept.callback withOwner:kept];
        c[@"registry"] = [c evaluateScript:@"globalThis.cleaned = 0; new FinalizationRegistry(() => cleaned++)"];
        show(c, @"for (let i = 0; i < 1000; i++) registry.register({}, i); 'registered'");
        collect(c);
    }
    @autoreleasepool {
        JSManagedValue *outlives;
        @autoreleasepool {
            JSContext *c = quietContext();
            outlives = [JSManagedValue managedValueWithValue:[c evaluateScript:@"({})"]];
        }
        printf("managed value after its machine: %s\n", text(outlives.value));
    }
    printf("all wrapped objects released %d\n", deallocated == 200);

    JSGlobalContextRef c = JSGlobalContextCreate(NULL);
    JSValueRef v = evaluate(c, "({protected: 1})");
    JSValueProtect(c, v);
    evaluate(c, "for (let i = 0; i < 3e5; i++) ({i}); 1");
    JSGarbageCollect(c);
    printf("protected %s\n", valueString(c, evaluate(c, "'alive'")));
    JSStringRef json = JSValueCreateJSONString(c, v, 0, NULL);
    printf("%s\n", string(json));
    JSValueUnprotect(c, v);
    JSGlobalContextRelease(c);
}

#pragma mark - Machines and threads

static void testThreads(void)
{
    section("contexts");
    JSVirtualMachine *vm = [[JSVirtualMachine alloc] init];
    JSContext *a = [[JSContext alloc] initWithVirtualMachine:vm], *b = [[JSContext alloc] initWithVirtualMachine:vm];
    a[@"x"] = @1;
    printf("separate globals %s; shared machine %d\n", text(b[@"x"]), a.virtualMachine == b.virtualMachine);
    b[@"fromA"] = [a evaluateScript:@"[1, 2]"];
    printf("across contexts %s %s\n", text([b evaluateScript:@"fromA.length"]), text([b evaluateScript:@"fromA instanceof Array"]));
    printf("wrapping a C context %d\n", [JSContext contextWithJSGlobalContextRef:a.JSGlobalContextRef] == a);
    a.name = @"first";
    printf("name %s %s; inspectable %d; global %s\n", text(a.name), text(b.name), a.inspectable, text(a.globalObject));

    section("threads");
    __block _Atomic int right = 0;
    dispatch_queue_t queue = dispatch_queue_create("finch.jsc", DISPATCH_QUEUE_CONCURRENT);
    dispatch_group_t group = dispatch_group_create();
    NSString *work = @"function fib(n) { return n < 2 ? n : fib(n - 1) + fib(n - 2) } let s = ''; for (let i = 0; i < 2000; i++) s += i; fib(18) + ':' + s.length + ':' + JSON.parse(JSON.stringify({a: [1, 2, 3]})).a.length";
    for (int i = 0; i < 32; i++)
        dispatch_group_async(group, queue, ^{
            @autoreleasepool {
                JSContext *c = [[JSContext alloc] init];
                c[@"native"] = ^(int n) { return n + i; };
                NSString *result = [c evaluateScript:work].toString;
                if ([result isEqual:@"2584:6890:3"] && [c evaluateScript:@"native(1)"].toInt32 == i + 1) atomic_fetch_add(&right, 1);
            }
        });
    dispatch_group_wait(group, DISPATCH_TIME_FOREVER);
    printf("a machine per thread: %d of 32\n", right);
    a[@"total"] = @0;
    for (int i = 0; i < 16; i++)
        dispatch_group_async(group, queue, ^{
            @autoreleasepool {
                for (int k = 0; k < 200; k++) [(k % 2 ? a : b) evaluateScript:@"globalThis.total = (globalThis.total || 0) + 1"];
            }
        });
    dispatch_group_wait(group, DISPATCH_TIME_FOREVER);
    printf("one machine, many threads: %s %s\n", text(a[@"total"]), text(b[@"total"]));
}

#pragma mark - Compiled code

static void testHotCode(void)
{
    section("hot code");
    JSContext *c = quietContext();
    show(c, @"function sum(n) { let t = 0; for (let i = 0; i < n; i++) t = (t + i * 7) | 0; return t } let r; for (let k = 0; k < 200; k++) r = sum(20000); r");
    show(c, @"function mix(a, b) { return a + b } let m = 0; for (let i = 0; i < 1e6; i++) m = mix(m, i & 3); m + mix('x', 1)");
    show(c, @"let f64 = new Float64Array(4096); for (let k = 0; k < 300; k++) for (let i = 0; i < f64.length; i++) f64[i] = Math.sqrt(i) + f64[i] * 0.5; f64[4095].toFixed(9)");
    show(c, @"class P { constructor(x) { this.x = x } get twice() { return this.x * 2 } } let q = 0; for (let i = 0; i < 1e6; i++) q += new P(i).twice; q");
    show(c, @"let re = 0; for (let i = 0; i < 1e5; i++) if (/^(\\d+)-(\\w*)$/.test(i + '-abc')) re++; re");
    show(c, @"let str = ''; for (let i = 0; i < 1e5; i++) str += String.fromCharCode(97 + i % 26); str.split('z').length + ' ' + str.indexOf('zab')");
    show(c, @"let big = 1n; for (let i = 1n; i <= 200n; i++) big *= i; big.toString().length + ' ' + (big % 1000007n)");
    show(c, @"let e = 0; for (let i = 0; i < 2e5; i++) try { if (i % 3 == 0) throw i; e++ } catch (x) { e -= 1 } e");
    show(c, @"const arr = Array.from({length: 50000}, (_, i) => (i * 7919) % 50021); arr.sort((a, b) => a - b); arr[0] + ' ' + arr[25000] + ' ' + arr[49999]");

    section("WebAssembly");
    // (module (func (export "fac") (param i64) (result i64) local.get 0 i64.eqz if (result i64) i64.const 1
    //   else local.get 0 local.get 0 i64.const 1 i64.sub call 0 i64.mul end))
    show(c, @"const wasm = new Uint8Array([0,97,115,109,1,0,0,0,1,6,1,96,1,126,1,126,3,2,1,0,7,7,1,3,102,97,99,0,0,10,23,1,21,0,32,0,80,4,126,66,1,5,32,0,32,0,66,1,125,16,0,126,11,11]); WebAssembly.validate(wasm)");
    show(c, @"let inst = new WebAssembly.Instance(new WebAssembly.Module(wasm)); inst.exports.fac(20n)");
    show(c, @"let w; for (let i = 0; i < 1e5; i++) w = inst.exports.fac(15n); w");
    show(c, @"new WebAssembly.Module(new Uint8Array([0, 97, 115]))");
    show(c, @"let memory = new WebAssembly.Memory({initial: 1, maximum: 3}); memory.grow(1); memory.buffer.byteLength");
}

#pragma mark - The classes

static void testClasses(void)
{
    section("classes");
    for (Class class in @[JSContext.class, JSValue.class, JSManagedValue.class, JSVirtualMachine.class]) {
        NSMutableArray *names = [NSMutableArray array];
        for (int meta = 0; meta < 2; meta++) {
            unsigned count;
            Method *methods = class_copyMethodList(meta ? object_getClass(class) : class, &count);
            for (unsigned i = 0; i < count; i++)
                [names addObject:[NSString stringWithFormat:@"%s%@", meta ? "+" : "-", NSStringFromSelector(method_getName(methods[i]))]];
            free(methods);
        }
        [names sortUsingSelector:@selector(compare:)];
        printf("%s: %s size %zu\n", class_getName(class), text([names componentsJoinedByString:@" "]), class_getInstanceSize(class));
    }
    printf("%s %s %s %s %s %s\n", text(JSPropertyDescriptorWritableKey), text(JSPropertyDescriptorEnumerableKey), text(JSPropertyDescriptorConfigurableKey),
           text(JSPropertyDescriptorValueKey), text(JSPropertyDescriptorGetKey), text(JSPropertyDescriptorSetKey));
    NSBundle *bundle = [NSBundle bundleForClass:JSContext.class];
    printf("bundle %s %s\n", text(bundle.bundleIdentifier), text([bundle objectForInfoDictionaryKey:@"CFBundleVersion"]));
}

int main(void)
{
    setvbuf(stdout, NULL, _IOLBF, 0);
    setenv("TZ", "UTC", 1);
    Dl_info info;
    dladdr((void *)JSEvaluateScript, &info);
    printf("%s\n", info.dli_fname);
    void (*tests[])(void) = {testEvaluation, testExceptions, testValues, testExport, testBlocks, testCAPI, testTypedArrays, testCollection, testThreads, testHotCode, testClasses};
    for (size_t i = 0; i < sizeof tests / sizeof *tests; i++)
        @autoreleasepool { tests[i](); }
    return 0;
}
