/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* Defaults given on the command line, as NSUserDefaults, CFPreferences and the locale's languages
   see them: the same output on Apple's frameworks and Finch's (tools/host-tests.sh). */
#import <Foundation/Foundation.h>
#include <dlfcn.h>
#include <spawn.h>
#include <stdio.h>

extern char **environ;

static void show(const char *what, id v)
{
    NSString *s = v ? [v description] : @"nil";
    s = [[s componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] componentsJoinedByString:@""];
    printf("%s: %s\n", what, s.UTF8String);
}

static id app_value(NSString *key, CFStringRef app)
{
    return CFBridgingRelease(CFPreferencesCopyAppValue((__bridge CFStringRef)key, app));
}

static void state(const char *when, NSUserDefaults *d)
{
    printf("-- %s\n", when);
    show("Foo", [d objectForKey:@"FinchFoo"]);
    show("Foo by CF", app_value(@"FinchFoo", kCFPreferencesCurrentApplication));
    show("Foo in another app", app_value(@"FinchFoo", CFSTR("org.finch.nothing")));
    show("Foo in a domain", CFBridgingRelease(CFPreferencesCopyValue(CFSTR("FinchFoo"), kCFPreferencesCurrentApplication,
                                                                     kCFPreferencesCurrentUser, kCFPreferencesAnyHost)));
    show("Foo in a suite", [[[NSUserDefaults alloc] initWithSuiteName:@"org.finch.nothing"] objectForKey:@"FinchFoo"]);
    show("arguments", [d volatileDomainForName:NSArgumentDomain]);
    show("names", [[d volatileDomainNames] sortedArrayUsingSelector:@selector(compare:)]);
    show("whole", [d dictionaryRepresentation][@"FinchFoo"]);
    show("languages", NSLocale.preferredLanguages);
}

int main(int argc, char **argv)
{
    @autoreleasepool {
        setvbuf(stdout, NULL, _IONBF, 0);
        if (argc == 1) {
            Dl_info info;
            dladdr((__bridge const void *)[NSUserDefaults class], &info);
            fprintf(stderr, "%s\n", info.dli_fname);
            char *runs[][8] = {{argv[0], "-AppleLanguages", "(fr-CA, de)", "-FinchFoo", "bar", "-FinchYes", "YES"},
                               {argv[0], "-AppleLanguages", "(\"pt-BR\")", "-FinchFoo", "{a = 1;}"},
                               {argv[0], "-FinchNumber", "42", "-AppleLanguages", "(ja)"}};
            for (int i = 0; i < 3; i++) {
                pid_t child;
                int status;
                printf("== run %d\n", i);
                if (posix_spawn(&child, argv[0], NULL, NULL, runs[i], environ) == 0) waitpid(child, &status, 0);
            }
            return 0;
        }
        /* CFPreferences and the locale first, before there are any defaults */
        show("languages", NSLocale.preferredLanguages);
        Boolean valid = 9;
        Boolean yes = CFPreferencesGetAppBooleanValue(CFSTR("FinchYes"), kCFPreferencesCurrentApplication, &valid);
        printf("yes %d %d\n", yes, valid);
        CFIndex number = CFPreferencesGetAppIntegerValue(CFSTR("FinchNumber"), kCFPreferencesCurrentApplication, &valid);
        printf("number %ld %d\n", number, valid);
        NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
        state("at first", d);
        /* (a domain for this run: macOS's daemon writes its files when it likes) */
        NSString *own = [NSString stringWithFormat:@"org.finch.arguments-test.%d", getpid()];
        CFStringRef app = (__bridge CFStringRef)own;
        CFPreferencesSetAppValue(CFSTR("FinchFoo"), CFSTR("stored"), app);
        show("stored under it", app_value(@"FinchFoo", app));
        CFPreferencesSetAppValue(CFSTR("FinchFoo"), NULL, app);
        CFPreferencesAppSynchronize(app);
        unlink([NSString stringWithFormat:@"%@/Library/Preferences/%@.plist", NSHomeDirectory(), own].fileSystemRepresentation);
        [d setVolatileDomain:@{ @"FinchFoo" : @"changed", @"AppleLanguages" : @[ @"it", @"es-MX" ] } forName:NSArgumentDomain];
        state("set", d);
        [d removeVolatileDomainForName:NSArgumentDomain];
        state("removed", d);
        [d setVolatileDomain:@{} forName:NSArgumentDomain];
        show("Foo when empty", [d objectForKey:@"FinchFoo"]);
        [d registerDefaults:@{ @"FinchFoo" : @"registered" }];
        show("Foo registered", [d objectForKey:@"FinchFoo"]);
        show("registered by CF", app_value(@"FinchFoo", kCFPreferencesCurrentApplication));
        show("registration", [d volatileDomainForName:NSRegistrationDomain][@"FinchFoo"]);
        [d setVolatileDomain:@{ @"FinchFoo" : @"mine" } forName:@"Mine"];
        show("Foo in another volatile domain", [d objectForKey:@"FinchFoo"]);
        show("names", [[d volatileDomainNames] sortedArrayUsingSelector:@selector(compare:)]);
    }
    return 0;
}
