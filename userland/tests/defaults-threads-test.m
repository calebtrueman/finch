/*
 * Copyright (c) 2026 The Finch Project contributors.
 * SPDX-License-Identifier: MIT OR Apache-2.0
 *
 * Eight threads share a new suite's defaults: what a thread sets it finds, from the first moment on, while the others set,
 * remove, list and write. The suites' files go to a home of the test's own, so this runs on Finch only: macOS's go to the
 * user's preferences whatever the home is said to be.
 */
#import <Foundation/Foundation.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <unistd.h>

enum { THREADS = 8, SUITES = 30, TIMES = 40 };

int
main(int argc, char **argv)
{
    (void)argc;
    @autoreleasepool {
        if (!getenv("DEFAULTS_THREADS_HOME")) {
            char home[] = "/tmp/defaults-threads.XXXXXX";
            if (!mkdtemp(home))
                return 1;
            setenv("DEFAULTS_THREADS_HOME", home, 1);
            setenv("CFFIXED_USER_HOME", home, 1);
            setenv("HOME", home, 1);
            [NSFileManager.defaultManager createDirectoryAtPath:[@(home) stringByAppendingPathComponent:@"Library/Preferences"] withIntermediateDirectories:YES attributes:nil error:NULL];
            execv(argv[0], argv); /* (the home is read once) */
            return 1;
        }
        static _Atomic int right, listed;
        for (int s = 0; s < SUITES; s++) {
            NSUserDefaults *d = [[NSUserDefaults alloc] initWithSuiteName:[NSString stringWithFormat:@"defaults-threads-test.%d", s]];
            dispatch_group_t all = dispatch_group_create();
            __block _Atomic int ready = 0;
            for (int t = 0; t < THREADS; t++) {
                dispatch_group_enter(all);
                [NSThread detachNewThreadWithBlock:^{
                  ready++;
                  while (ready < THREADS)
                      ;
                  for (int i = 0; i < TIMES; i++)
                      @autoreleasepool {
                          NSString *key = [NSString stringWithFormat:@"key %d", t];
                          NSDictionary *value = @{@"time" : @(i), @"thread" : @[ @(t) ]};
                          [d setObject:value forKey:key];
                          BOOL good = [[d objectForKey:key] isEqual:value];
                          if (i % 10 == 0)
                              good &= [d synchronize];
                          if (i % 13 == 0)
                              listed += [d.dictionaryRepresentation[key] isEqual:value];
                          [d removeObjectForKey:key];
                          right += good && ![d objectForKey:key];
                      }
                  dispatch_group_leave(all);
                }];
            }
            dispatch_group_wait(all, DISPATCH_TIME_FOREVER);
        }
        printf("set and removed: %d of %d right\n", right, SUITES * THREADS * TIMES);
        printf("listed: %d of %d right\n", listed, SUITES * THREADS * 4);
        [NSFileManager.defaultManager removeItemAtPath:@(getenv("DEFAULTS_THREADS_HOME")) error:NULL];
    }
    return 0;
}
