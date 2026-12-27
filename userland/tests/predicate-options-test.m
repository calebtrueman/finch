/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * finch-predicate-options-test: every combination of a comparison predicate's string options
 * ([c], [d], [n], [l], [w]) with every string operator over strings that differ by case,
 * accent, composition, width and ligature; the words of the format language in key paths;
 * and key paths of other expressions. For the diff between Apple's Foundation and Finch's.
 */
#import <Foundation/Foundation.h>
#import <objc/runtime.h>

static const char *
answer(NSString *a, NSString *b, NSPredicateOperatorType type, NSUInteger options)
{
    @try {
        NSPredicate *p = [NSComparisonPredicate predicateWithLeftExpression:[NSExpression expressionForConstantValue:a]
            rightExpression:[NSExpression expressionForConstantValue:b] modifier:NSDirectPredicateModifier type:type options:options];
        return [p evaluateWithObject:nil] ? "1" : "0";
    } @catch (NSException *e) { return "X"; }
}

static void
table(NSArray *left, NSArray *right, const NSPredicateOperatorType *types, int n)
{
    for (NSUInteger options = 0; options < 32; options++)
        for (int t = 0; t < n; t++)
            for (NSString *a in left) {
                printf("%2lu %2lu %-6s ", (unsigned long)options, (unsigned long)types[t], [[a description] UTF8String]);
                for (NSString *b in right) printf("%s", answer(a, b, types[t], options));
                printf("\n");
            }
}

static void
show(NSString *format)
{
    @try {
        NSComparisonPredicate *p = (id)[NSPredicate predicateWithFormat:format];
        printf("%-24s %s options %lu\n", [format UTF8String], [[p predicateFormat] UTF8String], (unsigned long)[p options]);
    } @catch (NSException *e) { printf("%-24s %s\n", [format UTF8String], [[e name] UTF8String]); }
}

int
main(void)
{
    @autoreleasepool {
        NSArray *words = @[@"a", @"B", @"b", @"Á", @"á", @"a\u0301", @"A\u0301", @"a2", @"a10", @"", @"ﬁx", @"fix", @"fi", @"a b", @"z",
            @"ａ", @"㎏", @"kg", @"가", @"\u1100\u1161", @"-a", @"xÉ"];
        const NSPredicateOperatorType order[] = { NSLessThanPredicateOperatorType, NSLessThanOrEqualToPredicateOperatorType, NSGreaterThanPredicateOperatorType,
            NSGreaterThanOrEqualToPredicateOperatorType, NSEqualToPredicateOperatorType, NSNotEqualToPredicateOperatorType,
            NSBeginsWithPredicateOperatorType, NSEndsWithPredicateOperatorType, NSContainsPredicateOperatorType };
        table(words, words, order, 9);

        NSArray *patterns = @[@".", @"..", @"...", @"?", @"??", @"???", @"*", @"é", @"e.", @"[a-z]+", @"[é]", @"\\*", @"x\\*", @"a\\?b", @"a*b", @"a.b",
            @"(", @"\\\\", @"\\", @"a\\\\b", @""];
        const NSPredicateOperatorType match[] = { NSMatchesPredicateOperatorType, NSLikePredicateOperatorType };
        table(@[@"é", @"e\u0301", @"É", @"①", @"ﬁ", @"가", @"", @"a\nb", @"x*", @"a?b", @"\\", @"a\\b"], patterns, match, 2);

        for (NSString *f in @[@"a ==[l] 'x'", @"a ==[cl] 'x'", @"a ==[w] 'x'", @"a ==[lw] 'x'", @"a ==[ncd] 'x'", @"a ==[x] 'x'", @"a ==[] 'x'",
                              @"a CONTAINS[cdl] 'x'", @"a <[l] 'x'", @"#first == 1", @"a.#size == 1",
                              @"a.#in.b == 1", @"$x.length == 1", @"$x.a.b == 1", @"f.@count == 1"])
            show(f);
        for (NSString *k in @[@"first", @"a.LAST.b", @"size", @"count", @"a.#self", @"beginsWith", @"desc", @"true", @"a.nil", @"cast.function"])
            printf("%s: %s\n", [k UTF8String], [[[NSExpression expressionForKeyPath:k] description] UTF8String]);

        NSExpression *e = [(NSComparisonPredicate *)[NSPredicate predicateWithFormat:@"$x.a.b == 1"] leftExpression];
        printf("%s type %lu operand %s function %s arguments %s\n", class_getName([e class]), (unsigned long)[e expressionType],
            [[[e operand] description] UTF8String], [[e function] UTF8String], [[[e arguments] componentsJoinedByString:@","] UTF8String]);
        @try { printf("%s\n", [[e keyPath] UTF8String]); } @catch (NSException *x) { printf("%s: %s\n", [[x name] UTF8String], [[x reason] UTF8String]); }
        printf("%s\n", [[[e expressionValueWithObject:nil context:[@{@"x": @{@"a": @{@"b": @7}}} mutableCopy]] description] UTF8String]);
    }
    return 0;
}
