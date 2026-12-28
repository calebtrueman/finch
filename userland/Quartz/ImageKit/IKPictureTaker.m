/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * IKPictureTaker: the panel to choose a picture of oneself, and to place and scale it in a square.
 *
 * Pictures come from a file (Choose, or dropped or pasted) and from those used before, which it keeps in
 * ~/Library/Images/Recent Pictures. The keys of the header are set with setValue:forKey:, with macOS's defaults. The
 * answer goes to the delegate's didEndSelector (picker, return code, context), and outputImage is the square made of
 * what is in view, no bigger than IKPictureTakerOutputImageMaxSizeKey; it is the input image as long as nobody chose.
 *
 * Open: taking a picture with the camera (Finch has no camera yet, so there is no button for it, whatever
 * IKPictureTakerAllowsVideoCaptureKey says), the Contacts picture (IKPictureTakerShowAddressBookPictureKey) and
 * IKPictureTakerImageTransformsKey.
 */
#import "ImageKit_Finch.h"
#import <CoreImage/CoreImage.h>
#import <objc/message.h>

static const CGFloat kSide = 300;
static const NSUInteger kRecents = 20;

/* The square, with the picture behind it. */
@interface IKFinchCropView : NSView <NSDraggingDestination> {
@public
    NSImage *_picture;
    CGFloat _scale;  /* 1 fills the square */
    NSPoint _middle; /* of the square, in the picture, from 0 to 1 */
    NSString *_hint;
    BOOL _edits, _mirrors;
    void (^_changed)(void);
}
- (void)take:(NSImage *)picture;
- (void)drawIn:(NSRect)square;
@end

@implementation IKFinchCropView

- (void)dealloc
{
    [_picture release];
    [_hint release];
    [_changed release];
    [super dealloc];
}

- (void)take:(NSImage *)picture
{
    if (picture && (!(picture.size.width > 0) || !(picture.size.height > 0)))
        picture = nil;
    [picture retain];
    [_picture release];
    _picture = picture;
    _scale = 1;
    _middle = NSMakePoint(0.5, 0.5);
    self.needsDisplay = YES;
}

/* The picture's frame when `square` shows the part chosen. */
- (NSRect)frameIn:(NSRect)square
{
    NSSize size = _picture.size;
    CGFloat fill = _scale * MAX(square.size.width / size.width, square.size.height / size.height);
    size.width *= fill;
    size.height *= fill;
    CGFloat x = square.size.width / 2 / size.width, y = square.size.height / 2 / size.height;
    _middle.x = MAX(x, MIN(1 - x, _middle.x));
    _middle.y = MAX(y, MIN(1 - y, _middle.y));
    return NSMakeRect(NSMidX(square) - _middle.x * size.width, NSMidY(square) - _middle.y * size.height, size.width, size.height);
}

- (void)drawIn:(NSRect)square
{
    if (!_picture)
        return;
    [NSGraphicsContext saveGraphicsState];
    NSRectClip(square);
    if (_mirrors) {
        NSAffineTransform *turn = [NSAffineTransform transform];
        [turn translateXBy:2 * NSMidX(square) yBy:0];
        [turn scaleXBy:-1 yBy:1];
        [turn concat];
    }
    [_picture drawInRect:[self frameIn:square] fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1];
    [NSGraphicsContext restoreGraphicsState];
}

- (void)drawRect:(NSRect)dirty
{
    [[NSColor colorWithCalibratedWhite:0.85 alpha:1] set];
    NSRectFill(self.bounds);
    if (_picture) {
        [self drawIn:self.bounds];
    } else if (_hint) {
        NSMutableParagraphStyle *middle = [[NSMutableParagraphStyle new] autorelease];
        middle.alignment = NSTextAlignmentCenter;
        NSDictionary *look = @{
            NSFontAttributeName : [NSFont systemFontOfSize:18],
            NSForegroundColorAttributeName : NSColor.grayColor,
            NSParagraphStyleAttributeName : middle
        };
        NSRect room = NSInsetRect(self.bounds, 20, 20);
        CGFloat height = [_hint boundingRectWithSize:room.size options:NSStringDrawingUsesLineFragmentOrigin attributes:look].size.height;
        [_hint drawInRect:NSMakeRect(room.origin.x, NSMidY(room) - height / 2, room.size.width, height) withAttributes:look];
    }
    [NSColor.grayColor set];
    NSFrameRect(self.bounds);
}

- (void)mouseDown:(NSEvent *)event
{
    if (!_picture || !_edits)
        return;
    NSPoint from = event.locationInWindow, middle = _middle;
    NSSize size = [self frameIn:self.bounds].size;
    while ((event = [self.window nextEventMatchingMask:NSEventMaskLeftMouseDragged | NSEventMaskLeftMouseUp]).type ==
           NSEventTypeLeftMouseDragged) {
        NSPoint to = event.locationInWindow;
        CGFloat x = (_mirrors ? from.x - to.x : to.x - from.x) / size.width;
        _middle = NSMakePoint(middle.x - x, middle.y - (to.y - from.y) / size.height);
        [self frameIn:self.bounds];
        self.needsDisplay = YES;
        if (_changed)
            _changed();
    }
}

- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)info
{
    return [NSImage canInitWithPasteboard:info.draggingPasteboard] ? NSDragOperationCopy : NSDragOperationNone;
}

- (BOOL)performDragOperation:(id<NSDraggingInfo>)info
{
    NSImage *picture = [[[NSImage alloc] initWithPasteboard:info.draggingPasteboard] autorelease];
    if (!picture)
        return NO;
    [self take:picture];
    if (_changed)
        _changed();
    return YES;
}

@end

@interface IKPictureTaker () <NSWindowDelegate>
@end

@implementation IKPictureTaker {
    NSMutableDictionary *_keys;
    NSImage *_input, *_output;
    BOOL _mirrored, _touched, _running;
    IKFinchCropView *_crop;
    NSSlider *_size;
    NSButton *_choose, *_set;
    NSPopUpButton *_recent, *_effect;
    id _whom;
    SEL _then;
    void *_with;
}

+ (IKPictureTaker *)pictureTaker
{
    static IKPictureTaker *shared;
    if (!shared)
        shared = [[IKPictureTaker alloc] initWithContentRect:NSMakeRect(300, 200, 450, 450)
                                                   styleMask:NSWindowStyleMaskClosable
                                                     backing:NSBackingStoreBuffered
                                                       defer:YES];
    return shared;
}

- (instancetype)initWithContentRect:(NSRect)rect styleMask:(NSWindowStyleMask)mask backing:(NSBackingStoreType)backing defer:(BOOL)flag
{
    if ((self = [super initWithContentRect:rect styleMask:mask backing:backing defer:flag])) {
        self.title = @"Edit Picture";
        self.releasedWhenClosed = NO;
        _keys = [@{
            IKPictureTakerAllowsVideoCaptureKey : @YES,
            IKPictureTakerAllowsFileChoosingKey : @YES,
            IKPictureTakerShowRecentPictureKey : @YES,
            IKPictureTakerUpdateRecentPictureKey : @YES,
            IKPictureTakerAllowsEditingKey : @YES,
            IKPictureTakerInformationalTextKey : @"Drag Image Here",
        } mutableCopy];
    }
    return self;
}

- (void)dealloc
{
    [_keys release];
    [_input release];
    [_output release];
    [super dealloc];
}

- (BOOL)canBecomeKeyWindow { return YES; }
- (id)valueForUndefinedKey:(NSString *)key { return _keys[key]; }
- (void)setValue:(id)value forUndefinedKey:(NSString *)key
{
    if (value)
        _keys[key] = value;
    else
        [_keys removeObjectForKey:key];
    [self updateControls];
}

- (NSImage *)inputImage { return _input; }
- (void)setInputImage:(NSImage *)image
{
    [image retain];
    [_input release];
    _input = image;
    [_output release];
    _output = nil;
    _touched = NO;
    [_crop take:image];
    [self updateControls];
}

- (NSImage *)outputImage { return _output ?: _input; }
- (BOOL)mirroring { return _mirrored; }
- (void)setMirroring:(BOOL)flag
{
    if (_mirrored != flag)
        _touched = YES;
    _mirrored = flag;
    if (_crop) {
        _crop->_mirrors = flag;
        _crop.needsDisplay = YES;
    }
}

#pragma mark The panel

static NSString *const kEffects[][2] = {
    {@"No Effect", nil},          {@"Black & White", @"CIPhotoEffectMono"}, {@"Noir", @"CIPhotoEffectNoir"},
    {@"Sepia", @"CISepiaTone"},   {@"Fade", @"CIPhotoEffectFade"},          {@"Chrome", @"CIPhotoEffectChrome"},
    {@"Comic", @"CIComicEffect"}, {@"Invert", @"CIColorInvert"},
};

- (void)build
{
    if (_crop)
        return;
    NSView *content = self.contentView;
    NSSize size = content.bounds.size;
    const CGFloat left = (size.width - kSide) / 2;
    _crop = [[[IKFinchCropView alloc] initWithFrame:NSMakeRect(left, size.height - kSide - 12, kSide, kSide)] autorelease];
    [_crop registerForDraggedTypes:[@[ NSPasteboardTypeFileURL ] arrayByAddingObjectsFromArray:NSImage.imageTypes]];
    _crop->_mirrors = _mirrored;
    [_crop take:_input];
    __block IKPictureTaker *me = self;
    _crop->_changed = [^{ [me touched]; } copy];
    [content addSubview:_crop];

    CGFloat y = size.height - kSide - 42;
    _size = [NSSlider sliderWithValue:1 minValue:1 maxValue:4 target:self action:@selector(resized:)];
    _size.frame = NSMakeRect(left, y, kSide, 22);
    [content addSubview:_size];

    y -= 32;
    _recent = [[[NSPopUpButton alloc] initWithFrame:NSMakeRect(left, y, 145, 26) pullsDown:YES] autorelease];
    _effect = [[[NSPopUpButton alloc] initWithFrame:NSMakeRect(left + kSide - 145, y, 145, 26) pullsDown:NO] autorelease];
    for (size_t i = 0; i < sizeof kEffects / sizeof *kEffects; i++)
        [_effect addItemWithTitle:kEffects[i][0]];
    _effect.target = self;
    _effect.action = @selector(touched);
    [content addSubview:_recent];
    [content addSubview:_effect];

    _choose = [NSButton buttonWithTitle:@"Choose…" target:self action:@selector(choose:)];
    _choose.frame = NSMakeRect(20, 14, 100, 32);
    NSButton *cancel = [NSButton buttonWithTitle:@"Cancel" target:self action:@selector(cancel:)];
    cancel.frame = NSMakeRect(size.width - 210, 14, 95, 32);
    cancel.keyEquivalent = @"\033";
    _set = [NSButton buttonWithTitle:@"Set" target:self action:@selector(accept:)];
    _set.frame = NSMakeRect(size.width - 115, 14, 95, 32);
    _set.keyEquivalent = @"\r";
    for (NSButton *button in @[ _choose, cancel, _set ])
        [content addSubview:button];
    self.delegate = self;
}

- (BOOL)says:(NSString *)key { return [_keys[key] boolValue]; }

- (void)updateControls
{
    if (!_crop)
        return;
    BOOL edits = [self says:IKPictureTakerAllowsEditingKey];
    id hint = _keys[IKPictureTakerInformationalTextKey];
    [_crop->_hint release];
    _crop->_hint = [([hint isKindOfClass:NSAttributedString.class] ? [(NSAttributedString *)hint string] : hint) copy];
    _crop->_edits = edits;
    _size.hidden = !edits;
    _size.enabled = _set.enabled = _crop->_picture != nil;
    _size.doubleValue = _crop->_scale;
    _choose.hidden = ![self says:IKPictureTakerAllowsFileChoosingKey];
    _effect.hidden = ![self says:IKPictureTakerShowEffectsKey];
    _recent.hidden = ![self says:IKPictureTakerShowRecentPictureKey];
    _crop.needsDisplay = YES;
    if (!_recent.hidden) {
        _recent.menu = [self recentMenuWithTitle:@"Recent Pictures" action:@selector(recentChosen:)];
        _recent.enabled = _recent.numberOfItems > 1;
    }
}

- (void)touched
{
    _touched = YES;
    _size.doubleValue = _crop->_scale;
    _size.enabled = _set.enabled = _crop->_picture != nil;
}

- (void)resized:(id)sender
{
    _crop->_scale = _size.doubleValue;
    _crop.needsDisplay = YES;
    _touched = YES;
}

- (void)choose:(id)sender
{
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    panel.allowedFileTypes = NSImage.imageTypes;
    if ([panel runModal] != NSModalResponseOK)
        return;
    NSImage *picture = [[[NSImage alloc] initWithContentsOfURL:panel.URL] autorelease];
    if (!picture)
        return;
    [_crop take:picture];
    [self touched];
}

- (void)paste:(id)sender
{
    NSImage *picture = [[[NSImage alloc] initWithPasteboard:NSPasteboard.generalPasteboard] autorelease];
    if (!picture)
        return;
    [_crop take:picture];
    [self touched];
}

- (void)copy:(id)sender
{
    NSImage *picture = [self made];
    if (!picture)
        return;
    [NSPasteboard.generalPasteboard clearContents];
    [NSPasteboard.generalPasteboard writeObjects:@[ picture ]];
}

/* What is in the square, with the effect, at the picture's own resolution or the most asked for. */
- (NSImage *)made
{
    NSImage *picture = _crop->_picture;
    if (!picture)
        return nil;
    CGFloat side = MIN(picture.size.width, picture.size.height) / _crop->_scale;
    id most = _keys[IKPictureTakerOutputImageMaxSizeKey];
    if ([most isKindOfClass:NSValue.class] && !strcmp([most objCType], @encode(NSSize)))
        side = MIN(side, MIN([most sizeValue].width, [most sizeValue].height));
    side = MAX(1, round(side));
    NSBitmapImageRep *bits = [[[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL
                                                                     pixelsWide:side
                                                                     pixelsHigh:side
                                                                  bitsPerSample:8
                                                                samplesPerPixel:4
                                                                       hasAlpha:YES
                                                                       isPlanar:NO
                                                                 colorSpaceName:NSCalibratedRGBColorSpace
                                                                    bytesPerRow:0
                                                                   bitsPerPixel:0] autorelease];
    [NSGraphicsContext saveGraphicsState];
    NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithBitmapImageRep:bits];
    NSGraphicsContext.currentContext.imageInterpolation = NSImageInterpolationHigh;
    [_crop drawIn:NSMakeRect(0, 0, side, side)];
    [NSGraphicsContext restoreGraphicsState];
    NSInteger effect = _effect.hidden ? 0 : _effect.indexOfSelectedItem;
    if (effect > 0) {
        CIImage *input = [CIImage imageWithCGImage:bits.CGImage];
        CIFilter *filter = [CIFilter filterWithName:kEffects[effect][1]];
        [filter setDefaults];
        [filter setValue:input forKey:kCIInputImageKey];
        CIImage *output = filter.outputImage;
        CGImageRef done = output ? [[CIContext contextWithOptions:nil] createCGImage:output fromRect:input.extent] : NULL;
        if (done)
            bits = [[[NSBitmapImageRep alloc] initWithCGImage:done] autorelease];
        CGImageRelease(done);
    }
    NSImage *image = [[[NSImage alloc] initWithSize:NSMakeSize(side, side)] autorelease];
    [image addRepresentation:bits];
    return image;
}

- (void)accept:(id)sender
{
    if (_touched || !_input) {
        NSImage *made = [[self made] retain];
        [_output release];
        _output = made;
        if (made && [self says:IKPictureTakerUpdateRecentPictureKey])
            [self remember:made];
    }
    [self end:NSModalResponseOK];
}

- (void)cancel:(id)sender { [self end:NSModalResponseCancel]; }

- (BOOL)windowShouldClose:(NSWindow *)window
{
    [self cancel:nil];
    return NO;
}

- (void)end:(NSModalResponse)answer
{
    if (_running) {
        [NSApp stopModalWithCode:answer];
    } else if (answer == NSModalResponseOK && [self says:IKPictureTakerRemainOpenAfterValidateKey]) {
        [self tell:answer keep:YES];
    } else if (self.sheetParent) {
        [self.sheetParent endSheet:self returnCode:answer];
    } else {
        [self orderOut:nil];
        [self tell:answer keep:NO];
    }
}

- (void)tell:(NSModalResponse)answer keep:(BOOL)keep
{
    id whom = _whom;
    SEL then = _then;
    void *with = _with;
    if (!keep) {
        _whom = nil;
        _then = NULL;
        _with = NULL;
    }
    if (whom && then)
        ((void (*)(id, SEL, id, NSInteger, void *))objc_msgSend)(whom, then, self, answer, with);
}

- (void)readyFor:(id)delegate then:(SEL)selector with:(void *)context
{
    _whom = delegate;
    _then = selector;
    _with = context;
    [self build];
    [_crop take:_input];
    _touched = _mirrored;
    [_effect selectItemAtIndex:0];
    [self updateControls];
}

- (NSInteger)runModal
{
    [self readyFor:nil then:NULL with:NULL];
    [self center];
    _running = YES;
    NSInteger answer = [NSApp runModalForWindow:self];
    _running = NO;
    [self orderOut:nil];
    return answer;
}

- (void)beginPictureTakerWithDelegate:(id)delegate didEndSelector:(SEL)selector contextInfo:(void *)context
{
    [self readyFor:delegate then:selector with:context];
    [self makeKeyAndOrderFront:nil];
}

- (void)beginPictureTakerSheetForWindow:(NSWindow *)window withDelegate:(id)delegate didEndSelector:(SEL)selector contextInfo:(void *)context
{
    [self readyFor:delegate then:selector with:context];
    [window beginSheet:self completionHandler:^(NSModalResponse answer) { [self tell:answer keep:NO]; }];
}

#pragma mark Pictures used before

static NSURL *recentFolder(void)
{
    NSURL *library = [NSFileManager.defaultManager URLsForDirectory:NSLibraryDirectory inDomains:NSUserDomainMask].firstObject;
    return [library URLByAppendingPathComponent:@"Images/Recent Pictures" isDirectory:YES];
}

/* The latest first. */
static NSArray *recentFiles(void)
{
    NSArray *files = [NSFileManager.defaultManager contentsOfDirectoryAtURL:recentFolder()
                                                includingPropertiesForKeys:nil
                                                                   options:NSDirectoryEnumerationSkipsHiddenFiles
                                                                     error:NULL];
    return [files sortedArrayUsingComparator:^(NSURL *a, NSURL *b) {
        return [b.lastPathComponent compare:a.lastPathComponent options:NSNumericSearch];
    }] ?: @[];
}

- (void)remember:(NSImage *)picture
{
    NSBitmapImageRep *bits = (NSBitmapImageRep *)picture.representations.firstObject;
    NSData *data = [bits representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
    NSURL *folder = recentFolder();
    if (!data || ![NSFileManager.defaultManager createDirectoryAtURL:folder withIntermediateDirectories:YES attributes:nil error:NULL])
        return;
    NSString *name = [NSString stringWithFormat:@"%.0f.png", NSDate.timeIntervalSinceReferenceDate * 1000];
    [data writeToURL:[folder URLByAppendingPathComponent:name] atomically:YES];
    NSArray *files = recentFiles();
    for (NSUInteger i = kRecents; i < files.count; i++)
        [NSFileManager.defaultManager removeItemAtURL:files[i] error:NULL];
}

- (NSMenu *)recentMenuWithTitle:(NSString *)title action:(SEL)action
{
    NSMenu *menu = [[[NSMenu alloc] initWithTitle:@""] autorelease];
    if (title)
        [menu addItemWithTitle:title action:NULL keyEquivalent:@""];
    for (NSURL *file in recentFiles()) {
        NSImage *picture = [[[NSImage alloc] initWithContentsOfURL:file] autorelease];
        if (!picture)
            continue;
        NSImage *small = [[picture copy] autorelease];
        small.size = NSMakeSize(48, 48);
        NSMenuItem *item = [menu addItemWithTitle:@"" action:action keyEquivalent:@""];
        item.image = small;
        item.target = self;
        item.representedObject = picture;
    }
    return menu;
}

- (void)recentChosen:(NSMenuItem *)item
{
    [_crop take:item.representedObject];
    [self touched];
}

- (void)popUpRecentsMenuForView:(NSView *)view withDelegate:(id)delegate didEndSelector:(SEL)selector contextInfo:(void *)context
{
    _whom = delegate;
    _then = selector;
    _with = context;
    NSMenu *menu = [self recentMenuWithTitle:nil action:@selector(menuPicture:)];
    BOOL some = menu.numberOfItems > 0;
    if (some)
        [menu addItem:[NSMenuItem separatorItem]];
    [menu addItemWithTitle:@"Edit Picture…" action:@selector(menuEdit:) keyEquivalent:@""].target = self;
    if ([self says:IKPictureTakerShowEmptyPictureKey])
        [menu addItemWithTitle:@"No Picture" action:@selector(menuNone:) keyEquivalent:@""].target = self;
    if (some)
        [menu addItemWithTitle:@"Clear Recent Pictures" action:@selector(menuClear:) keyEquivalent:@""].target = self;
    if (![menu popUpMenuPositioningItem:nil atLocation:NSMakePoint(0, view.isFlipped ? NSMaxY(view.bounds) : 0) inView:view])
        [self tell:NSModalResponseCancel keep:NO];
}

- (void)menuPicture:(NSMenuItem *)item
{
    NSImage *chosen = [item.representedObject retain];
    [_output release];
    _output = chosen;
    [self tell:NSModalResponseOK keep:NO];
}

- (void)menuNone:(NSMenuItem *)item
{
    self.inputImage = nil;
    [self tell:NSModalResponseOK keep:NO];
}

- (void)menuEdit:(NSMenuItem *)item { [self beginPictureTakerWithDelegate:_whom didEndSelector:_then contextInfo:_with]; }

- (void)menuClear:(NSMenuItem *)item
{
    for (NSURL *file in recentFiles())
        [NSFileManager.defaultManager removeItemAtURL:file error:NULL];
    [self tell:NSModalResponseCancel keep:NO];
}

@end
