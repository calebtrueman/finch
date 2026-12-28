/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * IKFilterBrowserPanel and IKFilterBrowserView: choosing one of Core Image's filters, by category, with a search
 * field, what the filter is for and a preview of it on the default input image.
 *
 * The panel is made without its view; filterBrowserViewWithOptions: or one of the begin and run methods makes it for
 * the options. Selecting and double-clicking a filter post their notifications with the filter's name, and the view
 * asks before a preview (IKFilterBrowserWillPreviewFilterNotification has the filter as its object, for its inputs to
 * be set). OK and Cancel are only there when the panel runs for an answer.
 *
 * Left out: macOS's own collections of filters (its + and - buttons), which are not part of the API.
 */
#import "ImageKit_Finch.h"
#import <CoreImage/CoreImage.h>
#import <objc/message.h>

@interface IKFilterBrowserView () <NSBrowserDelegate>
- (void)setOptions:(NSDictionary *)options modal:(BOOL)modal target:(id)target;
@end

@interface NSObject (IKFinchFinish)
- (void)finish:(id)sender;
@end

@implementation IKFilterBrowserView {
    NSMutableArray *_kinds;    /* [title, category] */
    NSMutableArray *_names;    /* of the filters in the second column */
    NSSet *_leftOutKinds, *_leftOut;
    BOOL _byKind;
    CIImage *_input;
    NSBrowser *_list;
    NSSearchField *_find;
    NSTextField *_about;
    NSImageView *_shown;
    NSButton *_showsIt, *_yes, *_no;
}

- (instancetype)initWithFrame:(NSRect)frame
{
    if ((self = [super initWithFrame:frame])) {
        _kinds = [NSMutableArray new];
        _names = [NSMutableArray new];
        [self build];
    }
    return self;
}

- (void)dealloc
{
    _list.delegate = nil;
    [_kinds release];
    [_names release];
    [_leftOutKinds release];
    [_leftOut release];
    [_input release];
    [super dealloc];
}

- (void)build
{
    NSSize size = self.bounds.size;
    const CGFloat side = 143;
    _find = [[[NSSearchField alloc] initWithFrame:NSMakeRect(20, size.height - 37, size.width - 191, 22)] autorelease];
    _find.autoresizingMask = NSViewWidthSizable | NSViewMinYMargin;
    _find.target = self;
    _find.action = @selector(search:);
    _find.sendsSearchStringImmediately = YES;
    [self addSubview:_find];

    _list = [[[NSBrowser alloc] initWithFrame:NSMakeRect(20, 59, size.width - 191, size.height - 104)] autorelease];
    _list.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    _list.titled = NO;
    _list.maxVisibleColumns = 2;
    _list.allowsMultipleSelection = NO;
    _list.delegate = self;
    _list.target = self;
    _list.action = @selector(clicked:);
    _list.doubleAction = @selector(doubleClicked:);
    [self addSubview:_list];

    _shown = [[[NSImageView alloc] initWithFrame:NSMakeRect(size.width - 20 - side, size.height - 45 - side, side, side)] autorelease];
    _shown.autoresizingMask = NSViewMinXMargin | NSViewMinYMargin;
    _shown.imageFrameStyle = NSImageFrameGrayBezel;
    _shown.imageScaling = NSImageScaleProportionallyUpOrDown;
    [self addSubview:_shown];
    _about = [NSTextField wrappingLabelWithString:@""];
    _about.frame = NSMakeRect(size.width - 20 - side, 59, side, size.height - 112 - side);
    _about.autoresizingMask = NSViewMinXMargin | NSViewHeightSizable;
    _about.font = [NSFont systemFontOfSize:NSFont.smallSystemFontSize];
    [self addSubview:_about];

    _showsIt = [NSButton checkboxWithTitle:@"Preview" target:self action:@selector(togglePreview:)];
    _showsIt.frame = NSMakeRect(20, 20, 90, 18);
    _showsIt.state = NSControlStateValueOn;
    [self addSubview:_showsIt];
    _yes = [NSButton buttonWithTitle:@"OK" target:nil action:@selector(finish:)];
    _yes.frame = NSMakeRect(size.width - 101, 12, 88, 32);
    _yes.keyEquivalent = @"\r";
    _yes.tag = NSModalResponseOK;
    _no = [NSButton buttonWithTitle:@"Cancel" target:nil action:@selector(finish:)];
    _no.frame = NSMakeRect(size.width - 187, 12, 88, 32);
    _no.keyEquivalent = @"\033";
    _no.tag = NSModalResponseCancel;
    for (NSButton *button in @[ _yes, _no ]) {
        button.autoresizingMask = NSViewMinXMargin;
        [self addSubview:button];
    }
    _yes.enabled = NO;
}

- (void)setOptions:(NSDictionary *)options modal:(BOOL)modal target:(id)target
{
    [_leftOutKinds release];
    [_leftOut release];
    _leftOutKinds = [[NSSet alloc] initWithArray:options[IKFilterBrowserExcludeCategories] ?: @[]];
    _leftOut = [[NSSet alloc] initWithArray:options[IKFilterBrowserExcludeFilters] ?: @[]];
    id kinds = options[IKFilterBrowserShowCategories], preview = options[IKFilterBrowserShowPreview];
    _byKind = !kinds || [kinds boolValue];
    CIImage *input = options[IKFilterBrowserDefaultInputImage];
    [input retain];
    [_input release];
    _input = input;
    _yes.hidden = _no.hidden = !modal;
    _yes.target = _no.target = target;
    if (preview && ![preview boolValue]) { /* the list has all the width */
        _showsIt.hidden = _about.hidden = YES;
        for (NSView *each in @[ _find, _list ])
            [each setFrameSize:NSMakeSize(self.bounds.size.width - 40, each.frame.size.height)];
        [self setPreviewState:NO];
    }
    [self readKinds];
    [_list loadColumnZero];
    [self chose];
}

- (void)readKinds
{
    [_kinds removeAllObjects];
    [_kinds addObject:@[ @"All", NSNull.null ]];
    for (NSString *kind in @[
             kCICategoryDistortionEffect, kCICategoryGeometryAdjustment, kCICategoryCompositeOperation, kCICategoryHalftoneEffect,
             kCICategoryColorAdjustment, kCICategoryColorEffect, kCICategoryTransition, kCICategoryTileEffect, kCICategoryGenerator,
             kCICategoryReduction, kCICategoryGradient, kCICategoryStylize, kCICategorySharpen, kCICategoryBlur
         ])
        if (![_leftOutKinds containsObject:kind])
            [_kinds addObject:@[ [CIFilter localizedNameForCategory:kind] ?: kind, kind ]];
}

- (NSArray *)filtersIn:(id)kind
{
    NSMutableSet *out = [NSMutableSet setWithSet:_leftOut];
    for (NSString *left in _leftOutKinds)
        [out addObjectsFromArray:[CIFilter filterNamesInCategory:left]];
    NSString *find = _find.stringValue;
    NSMutableArray *found = [NSMutableArray array];
    for (NSString *name in [CIFilter filterNamesInCategory:kind == NSNull.null ? nil : kind]) {
        if ([out containsObject:name])
            continue;
        if (find.length && [name rangeOfString:find options:NSCaseInsensitiveSearch].location == NSNotFound &&
            [[self titleOf:name] rangeOfString:find options:NSCaseInsensitiveSearch].location == NSNotFound)
            continue;
        [found addObject:name];
    }
    [found sortUsingComparator:^(NSString *a, NSString *b) {
        return [[self titleOf:a] localizedStandardCompare:[self titleOf:b]];
    }];
    return found;
}

- (NSString *)titleOf:(NSString *)name { return [CIFilter localizedNameForFilterName:name] ?: name; }

#pragma mark The browser

- (NSInteger)filterColumn { return _byKind ? 1 : 0; }

- (NSInteger)browser:(NSBrowser *)browser numberOfRowsInColumn:(NSInteger)column
{
    if (column < [self filterColumn])
        return _kinds.count;
    if (column > [self filterColumn])
        return 0;
    NSInteger row = _byKind ? [browser selectedRowInColumn:0] : 0;
    [_names setArray:row >= 0 && row < (NSInteger)_kinds.count ? [self filtersIn:_kinds[row][1]] : @[]];
    return _names.count;
}

- (void)browser:(NSBrowser *)browser willDisplayCell:(NSBrowserCell *)cell atRow:(NSInteger)row column:(NSInteger)column
{
    BOOL filter = column == [self filterColumn];
    cell.leaf = filter;
    if (row >= 0 && row < (NSInteger)(filter ? _names : _kinds).count)
        cell.stringValue = filter ? [self titleOf:_names[row]] : _kinds[row][0];
}

- (NSString *)filterName
{
    if (_list.lastColumn < [self filterColumn])
        return nil;
    NSInteger row = [_list selectedRowInColumn:[self filterColumn]];
    return row >= 0 && row < (NSInteger)_names.count ? [[_names[row] retain] autorelease] : nil;
}

- (void)search:(id)sender
{
    if (_byKind && [_list selectedRowInColumn:0] < 0)
        [_list selectRow:0 inColumn:0];
    if (_byKind)
        [_list reloadColumn:1];
    else
        [_list loadColumnZero];
    [self chose];
}

/* Shows what is selected. */
- (void)chose
{
    NSString *name = self.filterName;
    _yes.enabled = name != nil;
    _about.stringValue = name ? [CIFilter localizedDescriptionForFilterName:name] ?: @"" : @"";
    _shown.image = nil;
    if (!name || _shown.hidden || !_input)
        return;
    CIFilter *filter = [CIFilter filterWithName:name];
    [filter setDefaults];
    if ([filter.inputKeys containsObject:kCIInputImageKey])
        [filter setValue:_input forKey:kCIInputImageKey];
    [NSNotificationCenter.defaultCenter postNotificationName:IKFilterBrowserWillPreviewFilterNotification object:filter];
    CIImage *made = filter.outputImage;
    if (made && !CGRectIsInfinite(_input.extent))
        made = [made imageByCroppingToRect:_input.extent];
    if (!made || CGRectIsEmpty(made.extent) || CGRectIsInfinite(made.extent))
        return;
    CGImageRef image = [[CIContext contextWithOptions:nil] createCGImage:made fromRect:made.extent];
    if (image)
        _shown.image = [[[NSImage alloc] initWithCGImage:image size:NSZeroSize] autorelease];
    CGImageRelease(image);
}

- (void)clicked:(id)sender
{
    [self chose];
    NSString *name = self.filterName;
    if (name)
        [NSNotificationCenter.defaultCenter postNotificationName:IKFilterBrowserFilterSelectedNotification object:name];
}

- (void)doubleClicked:(id)sender
{
    NSString *name = self.filterName;
    if (!name)
        return;
    [NSNotificationCenter.defaultCenter postNotificationName:IKFilterBrowserFilterDoubleClickNotification object:name];
    if (!_yes.hidden)
        [_yes performClick:nil];
}

- (void)setPreviewState:(BOOL)state
{
    _showsIt.state = state ? NSControlStateValueOn : NSControlStateValueOff;
    _shown.hidden = !state;
    [self chose];
}

- (void)togglePreview:(id)sender { [self setPreviewState:_showsIt.state == NSControlStateValueOn]; }

@end

@implementation IKFilterBrowserPanel {
    IKFilterBrowserView *_view;
    id _whom;
    SEL _then;
    void *_with;
    BOOL _running;
}

+ (id)filterBrowserPanelWithStyleMask:(unsigned int)mask
{
    return [[[self alloc] initWithContentRect:NSMakeRect(100, 100, 100, 100)
                                    styleMask:mask | NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable
                                      backing:NSBackingStoreBuffered
                                        defer:YES] autorelease];
}

- (instancetype)initWithContentRect:(NSRect)rect styleMask:(NSWindowStyleMask)mask backing:(NSBackingStoreType)backing defer:(BOOL)flag
{
    if ((self = [super initWithContentRect:rect styleMask:mask backing:backing defer:flag]))
        self.releasedWhenClosed = NO;
    return self;
}

- (void)dealloc
{
    [_view release];
    [super dealloc];
}

- (NSString *)filterName { return _view.filterName; }

- (IKFilterBrowserView *)viewFor:(NSDictionary *)options modal:(BOOL)modal
{
    id preview = options[IKFilterBrowserShowPreview];
    [_view autorelease];
    _view = [[IKFilterBrowserView alloc] initWithFrame:NSMakeRect(0, 0, !preview || [preview boolValue] ? 526 : 335, 398)];
    [_view setOptions:options modal:modal target:self];
    return _view;
}

- (IKFilterBrowserView *)filterBrowserViewWithOptions:(NSDictionary *)options { return [self viewFor:options modal:NO]; }

- (void)fillFor:(NSDictionary *)options modal:(BOOL)modal
{
    IKFilterBrowserView *view = [self viewFor:options modal:modal];
    [self setContentSize:view.frame.size];
    self.contentView = view;
}

- (void)rememberWhom:(id)whom then:(SEL)then with:(void *)with
{
    _whom = whom;
    _then = then;
    _with = with;
}

- (void)beginWithOptions:(NSDictionary *)options modelessDelegate:(id)delegate didEndSelector:(SEL)selector contextInfo:(void *)context
{
    [self fillFor:options modal:NO];
    [self rememberWhom:delegate then:selector with:context];
    [self makeKeyAndOrderFront:nil];
}

- (void)beginSheetWithOptions:(NSDictionary *)options
               modalForWindow:(NSWindow *)window
                modalDelegate:(id)delegate
               didEndSelector:(SEL)selector
                  contextInfo:(void *)context
{
    [self fillFor:options modal:YES];
    [self rememberWhom:delegate then:selector with:context];
    [window beginSheet:self completionHandler:^(NSModalResponse answer) { [self tell:answer]; }];
}

- (int)runModalWithOptions:(NSDictionary *)options
{
    [self fillFor:options modal:YES];
    [self center];
    _running = YES;
    NSModalResponse answer = [NSApp runModalForWindow:self];
    _running = NO;
    [self orderOut:nil];
    return (int)answer;
}

- (void)tell:(NSModalResponse)answer
{
    id whom = _whom;
    SEL then = _then;
    void *with = _with;
    [self rememberWhom:nil then:NULL with:NULL];
    if (whom && then)
        ((void (*)(id, SEL, id, NSInteger, void *))objc_msgSend)(whom, then, self, answer, with);
}

- (void)finish:(id)sender
{
    NSModalResponse answer = [sender respondsToSelector:@selector(tag)] ? [sender tag] : NSModalResponseCancel;
    if (_running)
        [NSApp stopModalWithCode:answer];
    else if (self.sheetParent)
        [self.sheetParent endSheet:self returnCode:answer];
    else
        [self close];
}

- (void)close
{
    BOOL alone = !_running && !self.sheetParent;
    if (_running)
        [NSApp stopModalWithCode:NSModalResponseCancel];
    [super close];
    if (alone)
        [self tell:self.filterName ? NSModalResponseOK : NSModalResponseCancel];
}

@end
