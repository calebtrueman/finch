/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * settings-test's computer, in place of Settings' System.m: a network in a file in the test's home, which the tools
 * run as an administrator change, as networksetup would, and which keeps what they were asked for.
 */
#import "Settings.h"

@implementation Service
@end

static NSString *
file(void)
{
    return [NSHomeDirectory() stringByAppendingPathComponent:@"computer.plist"];
}

NSArray<Service *> *
network_services(void)
{
    NSMutableArray *found = [NSMutableArray array];
    for (NSDictionary *d in [NSDictionary dictionaryWithContentsOfFile:file()][@"services"]) {
        Service *s = [Service new];
        [s setValuesForKeysWithDictionary:d];
        [found addObject:s];
    }
    return found;
}

NSString *
computer_name(void)
{
    return [NSDictionary dictionaryWithContentsOfFile:file()][@"name"] ?: @"";
}

void
watch_network(void (^changed)(void))
{
    static NSData *last;
    [NSTimer scheduledTimerWithTimeInterval:0.2 repeats:YES block:^(NSTimer *t) {
        NSData *now = [NSData dataWithContentsOfFile:file()];
        if (now && ![now isEqual:last]) {
            last = now;
            changed();
        }
    }];
}

void
as_administrator(NSString *tool, NSArray<NSArray<NSString *> *> *runs, NSData *input, void (^done)(NSString *))
{
    NSMutableDictionary *all = [NSPropertyListSerialization propertyListWithData:[NSData dataWithContentsOfFile:file()]
                                                                         options:NSPropertyListMutableContainers format:NULL error:NULL];
    NSString *wrong = nil;
    for (NSArray<NSString *> *a in runs) {
        [all[@"runs"] addObject:[[tool.lastPathComponent stringByAppendingString:@" "] stringByAppendingString:[a componentsJoinedByString:@" "]]];
        NSString *what = a[0];
        if ([what isEqualToString:@"-setcomputername"]) {
            if ([a[1] isEqualToString:@"cancel"])
                wrong = @"";
            else
                all[@"name"] = a[1];
            continue;
        }
        NSMutableDictionary *s = nil;
        for (NSMutableDictionary *each in all[@"services"])
            if ([each[@"name"] isEqualToString:a[1]])
                s = each;
        NSArray *rest = [a subarrayWithRange:NSMakeRange(2, a.count - 2)];
        if ([rest isEqualToArray:@[ @"Empty" ]])
            rest = @[];
        if ([what isEqualToString:@"-setmanual"]) {
            [s setValuesForKeysWithDictionary:@{@"method" : @"Manual", @"address" : a[2], @"mask" : a[3], @"router" : a[4]}];
        } else if ([what isEqualToString:@"-setdhcp"])
            s[@"method"] = @"DHCP";
        else if ([what isEqualToString:@"-setdnsservers"])
            s[@"servers"] = rest;
        else if ([what isEqualToString:@"-setsearchdomains"]) {
            if ([rest containsObject:@"refused.example"])
                wrong = @"Unable to commit changes to network database.";
            else
                s[@"domains"] = rest;
        } else if ([what isEqualToString:@"-setnetworkserviceenabled"])
            s[@"on"] = @([a[2] isEqualToString:@"on"]);
        if (wrong)
            break;
    }
    [all writeToFile:file() atomically:YES];
    /* (not at once: a question to a person takes a while) */
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 5), dispatch_get_main_queue(), ^{ done(wrong); });
}

@implementation Person
@end

/* The test's people, the first of whom is at the computer; their passwords are in the file. */
NSArray<Person *> *
people(void)
{
    NSMutableArray *found = [NSMutableArray array];
    for (NSDictionary *d in [NSDictionary dictionaryWithContentsOfFile:file()][@"people"]) {
        Person *p = [Person new];
        p.name = d[@"name"], p.full = d[@"full"], p.administrator = [d[@"administrator"] boolValue], p.me = !found.count;
        [found addObject:p];
    }
    return found;
}

static void
change(Answer done, NSString *(^how)(NSMutableArray<NSMutableDictionary *> *, NSString **))
{
    NSMutableDictionary *all = [NSPropertyListSerialization propertyListWithData:[NSData dataWithContentsOfFile:file()]
                                                                         options:NSPropertyListMutableContainers format:NULL error:NULL];
    NSString *but = nil, *wrong = how(all[@"people"], &but);
    [all writeToFile:file() atomically:YES];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 5), dispatch_get_main_queue(), ^{ done(wrong, but); });
}

static NSString *
set(NSMutableDictionary *me, NSString *password, NSString *key, NSString *value)
{
    if (![me[@"password"] isEqualToString:password])
        return @"That isn’t your password.";
    me[key] = value;
    return nil;
}

void
change_full_name(NSString *full, NSString *password, Answer done)
{
    change(done, ^(NSMutableArray<NSMutableDictionary *> *all, NSString **but) { return set(all[0], password, @"full", full); });
}

void
change_password(NSString *old, NSString *password, Answer done)
{
    change(done, ^(NSMutableArray<NSMutableDictionary *> *all, NSString **but) {
        NSString *wrong = set(all[0], old, @"password", password);
        /* (the test's login keychain, when it has one with a password of its own) */
        if (!wrong && all[0][@"keychain"])
            *but = @"Your password is changed, but your login keychain still opens with the one it had.";
        return wrong;
    });
}

void
add_person(Person *p, NSString *password, Answer done)
{
    change(done, ^NSString *(NSMutableArray<NSMutableDictionary *> *all, NSString **but) {
        for (NSDictionary *d in all)
            if ([d[@"name"] isEqualToString:p.name])
                return [NSString stringWithFormat:@"The name \"%@\" is taken.", p.name];
        [all addObject:[@{@"name" : p.name, @"full" : p.full, @"administrator" : @(p.administrator), @"password" : password} mutableCopy]];
        return nil;
    });
}
