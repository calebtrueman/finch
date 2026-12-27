// SPDX-License-Identifier: MIT OR Apache-2.0
// What the settings classes share: encoding, decoding and copying by a table of fields, and what
// they say of themselves. A value of a class that its field can't have fails the decoding.
#import "NESettings_Finch.h"

static NSSet<Class> *classes_of(const char *kind)
{
    NSMutableSet *all = [NSMutableSet set];
    for (NSString *name in [@(kind) componentsSeparatedByString:@" "])
        [all addObject:NSClassFromString(name)];
    return all;
}

void NEFinchEncode(id settings, NSCoder *coder, const NEFinchCoded *fields, size_t count)
{
    for (size_t i = 0; i < count; i++) {
        id value = [settings valueForKey:@(fields[i].name)];
        if (fields[i].kind[0] == 'b')
            [coder encodeBool:[value boolValue] forKey:@(fields[i].key)];
        else if (fields[i].kind[0] == 'i')
            [coder encodeInt32:[value intValue] forKey:@(fields[i].key)];
        else
            [coder encodeObject:value forKey:@(fields[i].key)];
    }
}

BOOL NEFinchDecode(id settings, NSCoder *coder, const NEFinchCoded *fields, size_t count)
{
    for (size_t i = 0; i < count; i++) {
        NSString *key = @(fields[i].key);
        if (!strcmp(fields[i].kind, "NSNull"))
            continue;
        id value;
        if (fields[i].kind[0] == 'b')
            value = @([coder decodeBoolForKey:key]);
        else if (fields[i].kind[0] == 'i')
            value = @([coder decodeInt32ForKey:key]);
        else {
            NSSet *classes = classes_of(fields[i].kind);
            value = [coder decodeObjectOfClasses:classes forKey:key];
            /* (any of the classes may be inside; the first is the field's own) */
            Class own = NSClassFromString([@(fields[i].kind) componentsSeparatedByString:@" "][0]);
            if (value && ![value isKindOfClass:own]) {
                [coder failWithError:[NSError errorWithDomain:NSCocoaErrorDomain code:NSCoderReadCorruptError userInfo:nil]];
                return NO;
            }
        }
        if (coder.error)
            return NO;
        [settings setValue:value forKey:@(fields[i].name)];
    }
    return YES;
}

void NEFinchCopy(id from, id to, const NEFinchCoded *fields, size_t count)
{
    for (size_t i = 0; i < count; i++) {
        id value = [from valueForKey:@(fields[i].name)];
        /* (as on macOS: a copy has its own connection rules, and shares routes and tools) */
        if (value && !strcmp(fields[i].kind, "NSArray NEEvaluateConnectionRule"))
            value = [[NSArray alloc] initWithArray:value copyItems:YES];
        else if ([value conformsToProtocol:@protocol(NSCopying)])
            value = [value copy];
        [to setValue:value forKey:@(fields[i].name)];
    }
}

static void say_value(NSMutableString *to, id value, int indent, BOOL forLog, BOOL hide)
{
    int inner = 4 * (indent + 1), outer = 4 * indent;
    if ([value conformsToProtocol:@protocol(NEFinchSettings)]) {
        [to appendString:@"{"];
        [value finchSayTo:to indent:indent + 1 forLog:forLog];
        [to appendFormat:@"\n%*s}", outer, ""];
    } else if ([value isKindOfClass:NSArray.class]) {
        if (![value count]) {
            [to appendString:@"()"];
            return;
        }
        [to appendString:@"("];
        for (id one in value) {
            [to appendFormat:@"\n%*s", inner, ""];
            say_value(to, one, indent + 1, forLog, hide);
            [to appendString:@","];
        }
        [to appendFormat:@"\n%*s)", outer, ""];
    } else if ([value isKindOfClass:NSDictionary.class]) {
        [to appendString:@"{"];
        for (id key in value) {
            [to appendFormat:@"\n%*s%@ = ", inner, "", key];
            say_value(to, value[key], indent + 1, forLog, hide);
            [to appendString:@","];
        }
        [to appendFormat:@"\n%*s}", outer, ""];
    } else if (hide && [value isKindOfClass:NSURL.class]) {
        [to appendFormat:@"<%lu-char-str>", [value absoluteString].length];
    } else if (hide && [value isKindOfClass:NSString.class]) {
        [to appendFormat:@"<%lu-char-str>", [value length]];
    } else {
        [to appendFormat:@"%@", value];
    }
}

void NEFinchSay(NSMutableString *to, id settings, const NEFinchSaidField *fields, size_t count, int indent, BOOL forLog)
{
    for (size_t i = 0; i < count; i++) {
        if (forLog && fields[i].how == NEFinchInternal)
            continue;
        id value = [settings valueForKey:@(fields[i].name)];
        if (!value)
            continue;
        if (fields[i].names) {
            long long number = [value longLongValue];
            const char *name = number >= 0 && number < fields[i].count ? fields[i].names[number] : NULL;
            if (!name)
                continue;
            value = @(name);
        } else if (CFGetTypeID((__bridge CFTypeRef)value) == CFBooleanGetTypeID()) {
            value = [value boolValue] ? @"YES" : @"NO";
        }
        [to appendFormat:@"\n%*s%s = ", 4 * indent, "", fields[i].label];
        say_value(to, value, indent, forLog, forLog && fields[i].how == NEFinchPrivate);
    }
}

BOOL NEFinchAllStrings(NSArray *values, NSString *otherwise, NSMutableArray *errors)
{
    BOOL all = YES;
    for (id value in values)
        if (![value isKindOfClass:NSString.class]) {
            [errors addObject:otherwise];
            all = NO;
        }
    return all;
}

BOOL NEFinchValid(id settings, NSMutableArray *errors)
{
    return !settings || [settings checkValidityAndCollectErrors:errors];
}
