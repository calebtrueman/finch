// SPDX-License-Identifier: Apache-2.0
/*
 * NSPrintOperation without a printer: which pages are asked for and drawn, on which
 * thread, and what the operation says of itself meanwhile. The jobs are saved as PDF in
 * a temporary folder; no panel is shown. Apple's AppKit and Finch's print the same.
 */
#import <AppKit/AppKit.h>

static dispatch_semaphore_t returned;

@interface Pages : NSView
@end
@implementation Pages
- (BOOL)knowsPageRange:(NSRangePointer)range
{
    /* (a job on a thread of its own must let the call that started it return first) */
    if (![NSThread isMainThread] && dispatch_semaphore_wait(returned, dispatch_time(DISPATCH_TIME_NOW, 20 * NSEC_PER_SEC)))
        printf("  the call never returned\n");
    NSPrintOperation *o = [NSPrintOperation currentOperation];
    printf("  how many pages: main thread %d, current operation %d, separate thread allowed %d\n", [NSThread isMainThread], o != nil, o.canSpawnSeparateThread);
    *range = NSMakeRange(1, 5);
    return YES;
}
- (NSRect)rectForPage:(NSInteger)page
{
    printf("  where page %ld is: main thread %d\n", (long)page, [NSThread isMainThread]);
    return NSMakeRect(0, (page - 1) * 100, 100, 100);
}
- (void)beginDocument
{
    printf("  begin\n");
    [super beginDocument];
}
- (void)endDocument
{
    printf("  end\n");
    [super endDocument];
}
- (void)drawRect:(NSRect)rect
{
    NSPrintOperation *o = [NSPrintOperation currentOperation];
    printf("  draw %s: page %ld of %s, main thread %d, to the screen %d\n", NSStringFromRect(rect).UTF8String, (long)o.currentPage,
           NSStringFromRange(o.pageRange).UTF8String, [NSThread isMainThread], [NSGraphicsContext currentContextDrawingToScreen]);
}
- (void)printed:(NSPrintOperation *)o ok:(BOOL)ok info:(void *)info
{
    printf("  printed %d, main thread %d\n", ok, [NSThread isMainThread]);
    *(BOOL *)info = YES;
}
@end

static void
job(const char *name, BOOL separate, NSDictionary *more)
{
    printf("%s\n", name);
    NSURL *url = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingFormat:@"print-operation-test-%d.pdf", getpid()]];
    NSMutableDictionary *settings = [@{NSPrintJobDisposition : NSPrintSaveJob, NSPrintJobSavingURL : url} mutableCopy];
    [settings addEntriesFromDictionary:more];
    Pages *view = [[Pages alloc] initWithFrame:NSMakeRect(0, 0, 100, 500)];
    NSWindow *window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 100, 100) styleMask:NSWindowStyleMaskBorderless
                                                     backing:NSBackingStoreBuffered defer:YES];
    window.releasedWhenClosed = NO;
    NSPrintOperation *o = [NSPrintOperation printOperationWithView:view printInfo:[[NSPrintInfo alloc] initWithDictionary:settings]];
    printf("  separate thread allowed %d\n", o.canSpawnSeparateThread);
    o.showsPrintPanel = o.showsProgressPanel = NO;
    o.canSpawnSeparateThread = separate;
    returned = dispatch_semaphore_create(0);
    static BOOL done;
    done = NO;
    [o runOperationModalForWindow:window delegate:view didRunSelector:@selector(printed:ok:info:) contextInfo:&done];
    printf("  returned: done %d, current operation %d\n", done, [NSPrintOperation currentOperation] != nil);
    dispatch_semaphore_signal(returned);
    NSDate *end = [NSDate dateWithTimeIntervalSinceNow:30];
    while (!done && end.timeIntervalSinceNow > 0)
        CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.05, false);
    CGPDFDocumentRef pdf = CGPDFDocumentCreateWithURL((__bridge CFURLRef)url);
    printf("  the file has %zu pages\n", pdf ? CGPDFDocumentGetNumberOfPages(pdf) : 0);
    CGPDFDocumentRelease(pdf);
    [[NSFileManager defaultManager] removeItemAtURL:url error:NULL];
}

int
main(void)
{
    @autoreleasepool {
        setvbuf(stdout, NULL, _IOLBF, 0);
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyProhibited];
        NSPrintInfo *info = [NSPrintInfo new];
        for (NSString *key in @[ NSPrintFirstPage, NSPrintLastPage, NSPrintAllPages, NSPrintCopies ])
            printf("%s %s\n", key.UTF8String, [info.dictionary[key] description].UTF8String);
        job("on this thread", NO, @{});
        job("on its own thread", YES, @{});
        job("pages two and three", YES, @{NSPrintAllPages : @NO, NSPrintFirstPage : @2, NSPrintLastPage : @3});
        job("all pages, with a selection left over", NO, @{NSPrintAllPages : @YES, NSPrintFirstPage : @4, NSPrintLastPage : @9});
        printf("done\n");
    }
    return 0;
}
