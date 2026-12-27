// SPDX-License-Identifier: MIT OR Apache-2.0
#import <CryptoTokenKit/CryptoTokenKit.h>
#import <Foundation/Foundation.h>
#include <stdio.h>

int main(void)
{
    @autoreleasepool {
        TKTokenWatcher *watcher = [[TKTokenWatcher alloc] initWithInsertionHandler:^(NSString *tokenID) {
            (void)tokenID;
        }];
        __block NSUInteger removalCalls = 0;
        [watcher addRemovalHandler:^(NSString *tokenID) { (void)tokenID; removalCalls++; }
            forTokenID:@"finch-test-token-that-is-not-present"];
        TKSmartCardSlotManager *manager = [TKSmartCardSlotManager defaultManager];
        printf("tokens=%lu unknownToken=%d removalCalls=%lu slotManager=%d slots=%lu unknownSlot=%d\n",
            (unsigned long)watcher.tokenIDs.count,
            [watcher tokenInfoForTokenID:@"finch-test-token-that-is-not-present"] == nil,
            (unsigned long)removalCalls, manager != nil, (unsigned long)manager.slotNames.count,
            [manager slotNamed:@"finch-test-slot"] == nil);
        TKSmartCard *card = [[TKSmartCard alloc] init];
        dispatch_semaphore_t answered = dispatch_semaphore_create(0);
        [card beginSessionWithReply:^(BOOL success, NSError *error) {
            printf("no card: valid=%d session=%d error=%ld\n", card.valid, success, (long)error.code);
            dispatch_semaphore_signal(answered);
        }];
        if (dispatch_semaphore_wait(answered, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC)))
            printf("no card: no answer\n");
    }
    return 0;
}
