/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* Symbols' Objective-C classes: every effect, transition and option made every way there is,
   what each holds, its equality, archive and copy, and the options made from others; compared
   with Apple's. The effects' contents are read from their instance variables, the only place
   they show. */
#import <Symbols/Symbols.h>
#import <objc/message.h>
#import <objc/runtime.h>

/* An object as its class and instance variables. */
static NSString *
show(id o)
{
    if (!o)
        return @"nil";
    NSMutableString *s = [NSMutableString stringWithFormat:@"%s{", object_getClassName(o)];
    for (Class k = [o class]; k != [NSObject class]; k = class_getSuperclass(k)) {
        unsigned n;
        Ivar *ivars = class_copyIvarList(k, &n);
        for (unsigned i = 0; i < n; i++) {
            const char *type = ivar_getTypeEncoding(ivars[i]), *at = (char *)o + ivar_getOffset(ivars[i]);
            [s appendFormat:@"%s%s=", i ? " " : "", ivar_getName(ivars[i])];
            if (*type == 'q')
                [s appendFormat:@"%ld", *(const long *)at];
            else if (*type == 'd')
                [s appendFormat:@"%g", *(const double *)at];
            else if (*type == 'B')
                [s appendFormat:@"%d", *(const BOOL *)at];
            else {
                id v = object_getIvar(o, ivars[i]);
                [s appendString:[v isKindOfClass:[NSNumber class]] ? [v description] : show(v)];
            }
        }
        free(ivars);
    }
    [s appendString:@"}"];
    return s;
}

static void
print(NSString *name, id o)
{
    printf("%s: %s\n", name.UTF8String, show(o).UTF8String);
}

/* Its archive, what comes back from it, and a copy. */
static void
archive(id o)
{
    NSError *e = nil;
    NSData *data = [NSKeyedArchiver archivedDataWithRootObject:o requiringSecureCoding:YES error:&e];
    NSDictionary *plist = [NSPropertyListSerialization propertyListWithData:data options:0 format:NULL error:NULL];
    NSString *text = [[plist[@"$objects"] description] stringByReplacingOccurrencesOfString:@"0x[0-9a-f]+"
                                                                                 withString:@"P"
                                                                                    options:NSRegularExpressionSearch
                                                                                      range:NSMakeRange(0, [[plist[@"$objects"] description] length])];
    text = [[text componentsSeparatedByCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] componentsJoinedByString:@""];
    printf("   archive %s\n", text.UTF8String);
    id back = [NSKeyedUnarchiver unarchivedObjectOfClass:[o class] fromData:data error:&e];
    printf("   back %s same=%d equal=%d hash=%d error=%d\n", show(back).UTF8String, back == o, [back isEqual:o],
           [back hash] == [o hash], e != nil);
    id copy = [[o copy] autorelease];
    printf("   copy %s same=%d equal=%d\n", show(copy).UTF8String, copy == o, [copy isEqual:o]);
}

static int
by_name(const void *a, const void *b)
{
    return strcmp(sel_getName(method_getName(*(const Method *)a)), sel_getName(method_getName(*(const Method *)b)));
}

/* Everything a class's plain factories make, and the variants made from each. */
static void
factories(Class k)
{
    unsigned n, m;
    Method *made = class_copyMethodList(object_getClass(k), &n), *variants = class_copyMethodList(k, &m);
    qsort(made, n, sizeof *made, by_name);
    qsort(variants, m, sizeof *variants, by_name);
    for (unsigned i = 0; i < n; i++) {
        SEL s = method_getName(made[i]);
        NSString *name = NSStringFromSelector(s);
        /* (names starting with a dot or underscore are the runtime's and private ones) */
        if (method_getNumberOfArguments(made[i]) != 2 || [name hasPrefix:@"supports"] || [name hasPrefix:@"."] || [name hasPrefix:@"_"])
            continue;
        id o = ((id(*)(id, SEL))objc_msgSend)(k, s), again = ((id(*)(id, SEL))objc_msgSend)(k, s);
        printf("+[%s %s] %s same=%d equal=%d secure=%d\n", class_getName(k), name.UTF8String, show(o).UTF8String, o == again,
               [o isEqual:again], [k supportsSecureCoding]);
        archive(o);
        for (unsigned j = 0; j < m; j++) {
            NSString *variant = NSStringFromSelector(method_getName(variants[j]));
            if (method_getNumberOfArguments(variants[j]) != 2 || ![variant containsString:@"With"] || [variant hasPrefix:@"init"] ||
                [variant hasPrefix:@"_"])
                continue;
            id v = ((id(*)(id, SEL))objc_msgSend)(o, method_getName(variants[j]));
            printf("   -%s %s same=%d\n", variant.UTF8String, show(v).UTF8String, v == o);
        }
    }
    free(made);
    free(variants);
}

int
main(void)
{
    @autoreleasepool {
        printf("%s\n", class_getImageName([NSSymbolEffect class]));
        for (NSString *name in @[
                 @"NSSymbolEffect", @"NSSymbolPulseEffect", @"NSSymbolBounceEffect", @"NSSymbolVariableColorEffect", @"NSSymbolScaleEffect",
                 @"NSSymbolAppearEffect", @"NSSymbolDisappearEffect", @"NSSymbolWiggleEffect", @"NSSymbolRotateEffect",
                 @"NSSymbolBreatheEffect", @"NSSymbolDrawOnEffect", @"NSSymbolDrawOffEffect", @"NSSymbolContentTransition",
                 @"NSSymbolReplaceContentTransition", @"NSSymbolMagicReplaceContentTransition", @"NSSymbolAutomaticContentTransition",
                 @"NSSymbolEffectOptions", @"NSSymbolEffectOptionsRepeatBehavior"
             ]) {
            Class k = NSClassFromString(name);
            printf("== %s : %s\n", name.UTF8String, k ? class_getName(class_getSuperclass(k)) : "missing");
            if (k)
                factories(k);
        }

        puts("== numbers");
        double numbers[] = {0, 1, -1, 0.01, 0.1, 0.5, 3, 100, 1e9, -5, 45, -90, 360, 361, 720.5, -725, INFINITY, NAN};
        for (size_t i = 0; i < sizeof numbers / sizeof *numbers; i++) {
            double d = numbers[i];
            NSString *at = [NSString stringWithFormat:@"%g", d];
            print([@"speed " stringByAppendingString:at], [NSSymbolEffectOptions optionsWithSpeed:d]);
            print([@"delay " stringByAppendingString:at], [NSSymbolEffectOptionsRepeatBehavior behaviorPeriodicWithDelay:d]);
            print([@"count and delay " stringByAppendingString:at], [NSSymbolEffectOptionsRepeatBehavior behaviorPeriodicWithCount:3 delay:d]);
            print([@"angle " stringByAppendingString:at], [NSSymbolWiggleEffect wiggleCustomAngleEffect:d]);
        }
        NSInteger counts[] = {0, 1, -1, 2, 1000000, NSIntegerMax, NSIntegerMin};
        for (size_t i = 0; i < sizeof counts / sizeof *counts; i++) {
            NSString *at = [NSString stringWithFormat:@"%ld", (long)counts[i]];
            NSSymbolEffectOptionsRepeatBehavior *b = [NSSymbolEffectOptionsRepeatBehavior behaviorPeriodicWithCount:counts[i]];
            print([@"count " stringByAppendingString:at], [NSSymbolEffectOptions optionsWithRepeatCount:counts[i]]);
            print([@"behavior count " stringByAppendingString:at], b);
            print([@"options with it " stringByAppendingString:at], [NSSymbolEffectOptions optionsWithRepeatBehavior:b]);
        }

        puts("== options from options");
        NSArray *behaviors = @[
            [NSSymbolEffectOptionsRepeatBehavior behaviorPeriodic], [NSSymbolEffectOptionsRepeatBehavior behaviorContinuous],
            [NSSymbolEffectOptionsRepeatBehavior behaviorPeriodicWithCount:4 delay:2],
            [NSSymbolEffectOptionsRepeatBehavior behaviorPeriodicWithDelay:1.5],
            [NSSymbolEffectOptionsRepeatBehavior behaviorPeriodicWithCount:7]
        ];
        for (NSSymbolEffectOptionsRepeatBehavior *b in behaviors) {
            NSSymbolEffectOptions *o = [NSSymbolEffectOptions optionsWithRepeatBehavior:b];
            print(@"behavior", b);
            archive(b);
            print(@"options", o);
            archive(o);
            print(@"over others", [[[NSSymbolEffectOptions optionsWithSpeed:2] optionsWithRepeatCount:9] optionsWithRepeatBehavior:b]);
            print(@"then not repeating", [o optionsWithNonRepeating]);
            print(@"then repeating", [o optionsWithRepeating]);
            print(@"then a count", [o optionsWithRepeatCount:2]);
            print(@"then a speed", [o optionsWithSpeed:3]);
        }

        puts("== magic replace");
        id magic = [NSSymbolReplaceContentTransition
            magicTransitionWithFallback:[[NSSymbolReplaceContentTransition replaceUpUpTransition] transitionWithByLayer]];
        print(@"magic", magic);
        archive(magic);
    }
    return 0;
}
