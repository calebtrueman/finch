/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* CoreAnalytics has no published header: the one call IOHIDLib makes. (Finch's
 * CoreAnalytics sends nothing anywhere.) */
#import <Foundation/Foundation.h>
#ifdef __cplusplus
extern "C"
#endif
void AnalyticsSendEventLazy(NSString *event, NSDictionary<NSString *, NSObject *> *(^payload)(void));
