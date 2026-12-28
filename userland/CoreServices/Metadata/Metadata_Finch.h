/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* What Metadata's own files share. */
#import <Foundation/Foundation.h>
#include "../CarbonCore/CarbonCore_Finch.h"

/* CF's runtime class interface (CFRuntime.h, private to CF). */
typedef struct {
    CFIndex version;
    const char *className;
    void (*init)(CFTypeRef);
    CFTypeRef (*copy)(CFAllocatorRef, CFTypeRef);
    void (*finalize)(CFTypeRef);
    Boolean (*equal)(CFTypeRef, CFTypeRef);
    CFHashCode (*hash)(CFTypeRef);
    CFStringRef (*copyFormattingDesc)(CFTypeRef, CFDictionaryRef);
    CFStringRef (*copyDebugDesc)(CFTypeRef);
    void (*reclaim)(CFTypeRef);
    uint32_t (*refcount)(intptr_t, CFTypeRef);
    uintptr_t requiredAlignment;
} FinchCFRuntimeClass;
extern CFTypeID _CFRuntimeRegisterClass(const FinchCFRuntimeClass *cls);
extern CFTypeRef _CFRuntimeCreateInstance(CFAllocatorRef allocator, CFTypeID typeID, CFIndex extraBytes, unsigned char *category);

/* A query's expression; nil where the string isn't one. */
@interface FinchMDExpression : NSObject
+ (FinchMDExpression *)expressionWithString:(NSString *)string;
+ (FinchMDExpression *)expression:(FinchMDExpression *)a and:(FinchMDExpression *)b;
- (BOOL)matchesItem:(MDItemRef)item;
/* anything with named values */
- (BOOL)matches:(id (^)(NSString *name))value named:(NSArray *(^)(void))names;
@end
