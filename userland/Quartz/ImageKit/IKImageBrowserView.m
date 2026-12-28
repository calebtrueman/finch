/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * IKImageBrowserView and IKImageBrowserCell: a grid of pictures from a data source.
 *
 * The grid, as macOS 26's (y grows upwards; the first row is at the top of the view):
 * - Cells are cellSize, and 20 points higher for a title and for a subtitle each (more if their font needs it).
 *   zoomValue z makes them 44 + (M - 44) z*z points, M being the most that fits in what is seen less 20.
 * - There are as many columns as fit in the width less 30, or one row of all with NSViewWidthSizable in the content
 *   resizing mask. Unless there is but one row, what is left of the width less 20 goes evenly around the columns, and
 *   intercellSpacing says how much that is.
 * - A disclosure group has a 30 point header over its rows and 20 points after them; a bezel group goes on in the same
 *   row if it fits there, with cells 8 points smaller on each side, and is one cell when collapsed.
 * - A cell's image is centred in the square or rectangle over the titles, at whole points; the selection is the square
 *   around it, 4 points out (5 with outlines).
 *
 * Cells belong to the item's imageUID: they and the selection stay with it over reloadData. Pictures that are in
 * memory are taken at once, files are read as thumbnails in the background, again for a new imageVersion or when the
 * cells have grown.
 *
 * Mouse and keys as macOS has them: a click in the selection keeps it, Command toggles, Shift adds the range from the
 * first selected, a drag on the background selects what it touches; arrows, Shift with arrows, Delete (the data source
 * removes), Space (Quick Look, if canControlQuickLookPanel).
 *
 * Different: columnIndexesInRect: answers for rectangles inside one column too (macOS's needs the next one as well);
 * cellSize set after zoomValue always counts; the layers of cells, groups, background and foreground are drawn into the
 * view, so that animations in them don't run. Movies and Quartz compositions show a placeholder.
 */
#import "ImageKit_Finch.h"
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

static const CGFloat kLeast = 44, kMargin = 10, kTitle = 20, kHeader = 30, kTail = 20, kBezel = 8;
static NSString *const kReorderType = @"org.finch.imagekit.browser.items";

@interface IKImageBrowserView () <NSDraggingSource>
- (NSDictionary *)titleAttributesSelected:(BOOL)selected;
- (NSDictionary *)subtitleAttributes;
- (CGFloat)infoHeight;
- (CGFloat)titleHeight;
- (NSRect)shownFrameOfCell:(IKImageBrowserCell *)cell;
- (void)reloadWithSelection:(BOOL)keep;
@end

@interface IKImageBrowserCell () {
@public
    IKImageBrowserView *_browser; /* not retained */
    id _item;
    NSString *_uid;
    NSUInteger _index, _version;
    CGImageRef _picture;
    NSSize _full;   /* of the picture, before any thumbnail */
    CGFloat _asked; /* the most pixels a side was asked for */
    IKImageBrowserCellState _pictureState;
    BOOL _chosen;
    NSRect _from; /* where an animation began */
}
- (void)drawCell;
- (BOOL)isAt:(NSPoint)point;
- (NSString *)titleText;
@end

#pragma mark - Cells

@implementation IKImageBrowserCell

- (void)dealloc
{
    [_item release];
    [_uid release];
    CGImageRelease(_picture);
    [super dealloc];
}

- (IKImageBrowserView *)imageBrowserView { return _browser; }
- (id)representedItem { return _item; }
- (NSUInteger)indexOfRepresentedItem { return _index; }
- (BOOL)isSelected { return _chosen; }
- (IKImageBrowserCellState)cellState { return _pictureState; }
- (CGFloat)opacity { return 1; }
- (NSImageAlignment)imageAlignment { return NSImageAlignCenter; }
- (CALayer *)layerForType:(NSString *)type { return nil; }

- (NSRect)frame { return _browser ? [_browser shownFrameOfCell:self] : NSZeroRect; }

- (NSRect)imageContainerFrame
{
    NSRect frame = [self frame];
    CGFloat info = [_browser infoHeight];
    frame.origin.y += info;
    frame.size.height = MAX(0, frame.size.height - info);
    return frame;
}

/* The image's size in the container, before it goes to whole points. */
- (NSSize)drawnSize
{
    NSSize room = [self imageContainerFrame].size;
    NSSize full = _full.width > 0 && _full.height > 0 ? _full : NSMakeSize(1, 1);
    CGFloat scale = MIN(room.width / full.width, room.height / full.height);
    if (_browser.constrainsToOriginalSize && _full.width > 0 && scale > 1)
        scale = 1;
    return NSMakeSize(full.width * scale, full.height * scale);
}

- (NSRect)imageFrame
{
    NSRect room = [self imageContainerFrame];
    NSSize size = [self drawnSize];
    return NSMakeRect(floor(room.origin.x + (room.size.width - size.width) / 2), floor(room.origin.y + (room.size.height - size.height) / 2),
                      ceil(size.width - 1e-6), ceil(size.height - 1e-6));
}

- (NSRect)selectionFrame
{
    NSRect room = [self imageContainerFrame];
    NSSize size = [self drawnSize];
    CGFloat side = MAX(size.width, size.height), out = _browser.cellsStyleMask & IKCellsStyleOutlined ? 5 : 4;
    return NSMakeRect(floor(room.origin.x + (room.size.width - side) / 2) - out, floor(room.origin.y + (room.size.height - side) / 2) - out,
                      ceil(side - 1e-6) + 2 * out, ceil(side - 1e-6) + 2 * out);
}

- (NSString *)titleText
{
    NSString *title = [_item respondsToSelector:@selector(imageTitle)] ? [_item imageTitle] : nil;
    return title ? [title componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet].firstObject : nil;
}

- (NSRect)titleFrame
{
    NSString *title = [self titleText];
    NSRect selection = [self selectionFrame];
    CGFloat width = 0, height = 0;
    if (title) {
        NSSize size = [title sizeWithAttributes:[_browser titleAttributesSelected:NO]];
        width = MIN(ceil(size.width), [self imageContainerFrame].size.width);
        height = ceil(size.height);
    }
    return NSMakeRect(selection.origin.x + trunc((selection.size.width - width) / 2), selection.origin.y - 1 - height, width, height);
}

- (NSRect)subtitleFrame
{
    NSRect room = [self imageContainerFrame];
    CGFloat y = NSMinY([self selectionFrame]) - kTitle;
    if (_browser.cellsStyleMask & IKCellsStyleTitled)
        y -= [_browser titleHeight] - 3;
    return NSMakeRect(room.origin.x, y, room.size.width, kTitle);
}

static void drawLayer(CALayer *layer, NSRect frame)
{
    if (!layer)
        return;
    CGContextRef c = NSGraphicsContext.currentContext.CGContext;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    layer.frame = NSMakeRect(0, 0, frame.size.width, frame.size.height);
    [layer layoutIfNeeded];
    [layer displayIfNeeded];
    [CATransaction commit];
    CGContextSaveGState(c);
    CGContextTranslateCTM(c, frame.origin.x, frame.origin.y);
    [layer renderInContext:c];
    CGContextRestoreGState(c);
}

/* On its image or a text, not between them. */
- (BOOL)isAt:(NSPoint)point
{
    NSUInteger style = _browser.cellsStyleMask;
    return NSPointInRect(point, [self imageFrame]) || (style & IKCellsStyleTitled && NSPointInRect(point, [self titleFrame])) ||
           (style & IKCellsStyleSubtitled && NSPointInRect(point, [self subtitleFrame]));
}

- (void)drawCell
{
    NSUInteger style = _browser.cellsStyleMask;
    NSRect image = [self imageFrame], frame = [self frame];
    drawLayer([self layerForType:IKImageBrowserCellBackgroundLayer], frame);
    if (_chosen) {
        CALayer *own = [self layerForType:IKImageBrowserCellSelectionLayer];
        NSRect selection = [self selectionFrame];
        if (own) {
            drawLayer(own, selection);
        } else {
            NSColor *color = [_browser valueForKey:IKImageBrowserSelectionColorKey];
            BOOL active = _browser.window.isKeyWindow && _browser.window.firstResponder == _browser;
            [(active ? color : NSColor.lightGrayColor) set];
            [[NSBezierPath bezierPathWithRoundedRect:selection xRadius:6 yRadius:6] fill];
        }
    }
    CGContextRef c = NSGraphicsContext.currentContext.CGContext;
    if (_picture) {
        CGContextSaveGState(c);
        if (style & IKCellsStyleShadowed) {
            CGColorRef dark = CGColorCreateGenericGray(0, 0.5);
            CGContextSetShadowWithColor(c, CGSizeMake(0, -2), 4, dark);
            CGColorRelease(dark);
        }
        CGContextSetInterpolationQuality(c, kCGInterpolationHigh);
        CGContextSetAlpha(c, [self opacity]);
        CGContextDrawImage(c, image, _picture);
        CGContextRestoreGState(c);
    } else {
        CALayer *own = [self layerForType:IKImageBrowserCellPlaceHolderLayer];
        if (own) {
            drawLayer(own, image);
        } else {
            [[NSColor colorWithCalibratedWhite:0.5 alpha:0.4] set];
            NSBezierPath *box = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(image, 3, 3) xRadius:8 yRadius:8];
            CGFloat dashes[2] = {6, 4};
            [box setLineDash:dashes count:2 phase:0];
            box.lineWidth = 2;
            [box stroke];
        }
    }
    if (style & IKCellsStyleOutlined) {
        [(NSColor *)[_browser valueForKey:IKImageBrowserCellsOutlineColorKey] set];
        NSFrameRectWithWidth(NSInsetRect(image, -1, -1), 1);
    }
    if (style & IKCellsStyleTitled) {
        NSRect title = [self titleFrame];
        NSString *text = [self titleText];
        if (text.length) {
            if (_chosen) {
                [(NSColor *)[_browser valueForKey:IKImageBrowserSelectionColorKey] set];
                NSRect box = NSInsetRect(title, -5, 0);
                [[NSBezierPath bezierPathWithRoundedRect:box xRadius:box.size.height / 2 yRadius:box.size.height / 2] fill];
            }
            [text drawInRect:title withAttributes:[_browser titleAttributesSelected:_chosen]];
        }
    }
    if (style & IKCellsStyleSubtitled && [_item respondsToSelector:@selector(imageSubtitle)])
        [[_item imageSubtitle] drawInRect:[self subtitleFrame] withAttributes:[_browser subtitleAttributes]];
    drawLayer([self layerForType:IKImageBrowserCellForegroundLayer], frame);
}

@end

#pragma mark - Pictures

/* The type and the thing: at once if it is in memory (then *full is its size). */
static CGImageRef newPictureInMemory(NSString *type, id thing, NSSize *full)
{
    CGImageRef image = NULL;
    if ([type isEqual:IKImageBrowserCGImageRepresentationType]) {
        image = CGImageRetain((CGImageRef)thing);
    } else if ([type isEqual:IKImageBrowserNSBitmapImageRepresentationType]) {
        image = CGImageRetain([(NSBitmapImageRep *)thing CGImage]);
    } else if ([type isEqual:IKImageBrowserNSImageRepresentationType] || [type isEqual:IKImageBrowserIconRefPathRepresentationType] ||
               [type isEqual:IKImageBrowserIconRefRepresentationType]) {
        NSImage *picture = thing;
        if ([type isEqual:IKImageBrowserIconRefPathRepresentationType])
            picture = [NSWorkspace.sharedWorkspace iconForFile:[thing isKindOfClass:NSURL.class] ? [thing path] : thing];
        if (![picture isKindOfClass:NSImage.class] || !(picture.size.width > 0) || !(picture.size.height > 0))
            return NULL;
        *full = picture.size;
        NSRect asked = NSMakeRect(0, 0, picture.size.width, picture.size.height);
        if ([type isEqual:IKImageBrowserIconRefPathRepresentationType])
            asked.size = NSMakeSize(512, 512);
        return CGImageRetain([picture CGImageForProposedRect:&asked context:nil hints:nil]);
    } else if ([type isEqual:IKImageBrowserPDFPageRepresentationType] && [thing isKindOfClass:PDFPage.class]) {
        NSRect box = [thing boundsForBox:kPDFDisplayBoxCropBox];
        CGFloat scale = 512 / MAX(1, MAX(box.size.width, box.size.height));
        NSImage *picture = [thing thumbnailOfSize:NSMakeSize(box.size.width * scale, box.size.height * scale) forBox:kPDFDisplayBoxCropBox];
        *full = picture.size;
        return CGImageRetain([picture CGImageForProposedRect:NULL context:nil hints:nil]);
    }
    if (image)
        *full = NSMakeSize(CGImageGetWidth(image), CGImageGetHeight(image));
    return image;
}

/* An image source for what has to be read, or NULL. */
static CGImageSourceRef newSource(NSString *type, id thing)
{
    if ([type isEqual:IKImageBrowserCGImageSourceRepresentationType])
        return thing ? (CGImageSourceRef)CFRetain((CFTypeRef)thing) : NULL;
    if ([type isEqual:IKImageBrowserNSDataRepresentationType] && [thing isKindOfClass:NSData.class])
        return CGImageSourceCreateWithData((CFDataRef)thing, NULL);
    if ([type isEqual:IKImageBrowserPathRepresentationType] || [type isEqual:IKImageBrowserNSURLRepresentationType] ||
        [type isEqual:IKImageBrowserQuickLookPathRepresentationType]) {
        NSURL *url = [thing isKindOfClass:NSString.class] ? [NSURL fileURLWithPath:thing] : [thing isKindOfClass:NSURL.class] ? thing : nil;
        return url ? CGImageSourceCreateWithURL((CFURLRef)url, NULL) : NULL;
    }
    return NULL;
}

static CGImageRef newThumbnail(CGImageSourceRef source, CGFloat side, NSSize *full)
{
    if (!CGImageSourceGetCount(source))
        return NULL;
    NSDictionary *about = [(NSDictionary *)CGImageSourceCopyPropertiesAtIndex(source, 0, NULL) autorelease];
    CGFloat w = [about[(id)kCGImagePropertyPixelWidth] doubleValue], h = [about[(id)kCGImagePropertyPixelHeight] doubleValue];
    *full = [about[(id)kCGImagePropertyOrientation] intValue] > 4 ? NSMakeSize(h, w) : NSMakeSize(w, h);
    return CGImageSourceCreateThumbnailAtIndex(source, 0, (CFDictionaryRef) @{
        (id)kCGImageSourceCreateThumbnailFromImageAlways : @YES,
        (id)kCGImageSourceCreateThumbnailWithTransform : @YES,
        (id)kCGImageSourceThumbnailMaxPixelSize : @(side),
    });
}

#pragma mark - The browser

typedef struct {
    NSRange range;
    NSInteger style;
    BOOL collapsed;
    NSRect header; /* or the bezel */
} Group;

typedef struct {
    CGFloat top, bottom; /* from the top of the content */
    BOOL hidden;
} Row;

@implementation IKImageBrowserView {
    id _source, _browserDelegate, _dropDelegate;
    NSArray *_content;                /* of the binding */
    NSMutableArray *_browserCells;    /* one for each item */
    NSMutableDictionary *_options;    /* for the keys of the header */
    NSMutableIndexSet *_selected;
    NSRect *_frames; /* y from the top of the content, downwards */
    BOOL *_hidden;
    NSUInteger _count, _rowCount, _columns;
    Row *_rows;
    Group *_groups;
    NSUInteger _groupCount;
    NSMutableArray *_groupInfo; /* what the data source said of each */
    CGFloat _contentHeight, _contentWidth, _gap;
    NSUInteger _style, _resizing;
    NSSize _cell, _spacing;
    CGFloat _zoom; /* NAN when the size was set */
    BOOL _original, _multiple, _empty, _reorders, _animate, _dropOn, _quickLook, _laying, _loaded, _reading;
    CALayer *_back, *_front;
    NSInteger _dropIndex;
    IKImageBrowserDropOperation _dropOperation;
    BOOL _dropping;
    NSRect _band;
    NSClipView *_clip;
    NSTimer *_timer;
    CGFloat _progress;
    NSMutableString *_typed;
    NSTimeInterval _typedAt;
    dispatch_queue_t _reader;
}

#pragma mark Making

- (void)commonInit
{
    _options = [NSMutableDictionary new];
    _browserCells = [NSMutableArray new];
    _groupInfo = [NSMutableArray new];
    _selected = [NSMutableIndexSet new];
    _resizing = NSViewHeightSizable;
    _cell = NSMakeSize(100, 100);
    _spacing = NSMakeSize(20, 20);
    _zoom = NAN;
    _multiple = _empty = YES;
    _progress = 1;
    _reader = dispatch_queue_create("org.finch.imagekit.browser", DISPATCH_QUEUE_SERIAL);
    NSMutableParagraphStyle *middle = [[NSParagraphStyle.defaultParagraphStyle mutableCopy] autorelease];
    middle.alignment = NSTextAlignmentCenter;
    middle.lineBreakMode = NSLineBreakByTruncatingTail;
    NSFont *font = [NSFont systemFontOfSize:12];
    _options[IKImageBrowserBackgroundColorKey] = [NSColor colorWithGenericGamma22White:1 alpha:1];
    _options[IKImageBrowserSelectionColorKey] = [NSColor colorWithDeviceRed:0 green:100 / 255. blue:225 / 255. alpha:1];
    _options[IKImageBrowserCellsOutlineColorKey] = [NSColor colorWithDeviceRed:0.4 green:0.4 blue:0.4 alpha:1];
    _options[IKImageBrowserCellsTitleAttributesKey] = @{
        NSFontAttributeName : font,
        NSParagraphStyleAttributeName : middle,
        NSForegroundColorAttributeName : [NSColor colorWithDeviceRed:0 green:0 blue:0 alpha:1]
    };
    _options[IKImageBrowserCellsHighlightedTitleAttributesKey] = @{
        NSFontAttributeName : font,
        NSParagraphStyleAttributeName : middle,
        NSForegroundColorAttributeName : [NSColor colorWithDeviceRed:1 green:1 blue:1 alpha:1]
    };
    _options[IKImageBrowserCellsSubtitleAttributesKey] = @{
        NSFontAttributeName : [NSFont systemFontOfSize:10],
        NSParagraphStyleAttributeName : middle,
        NSForegroundColorAttributeName : [NSColor colorWithDeviceRed:0.5 green:0.5 blue:0.5 alpha:1]
    };
    [self registerForDraggedTypes:[@[ NSPasteboardTypeFileURL, NSFilenamesPboardType, kReorderType ]
                                      arrayByAddingObjectsFromArray:NSImage.imageTypes]];
}

- (id)initWithFrame:(NSRect)frame
{
    if ((self = [super initWithFrame:frame]))
        [self commonInit];
    return self;
}

- (instancetype)initWithCoder:(NSCoder *)coder
{
    if (!(self = [super initWithCoder:coder]))
        return nil;
    [self commonInit];
    if (![coder allowsKeyedCoding])
        return self;
    if ([coder containsValueForKey:@"cellWidth"] && [coder containsValueForKey:@"cellHeight"])
        _cell = NSMakeSize([coder decodeFloatForKey:@"cellWidth"], [coder decodeFloatForKey:@"cellHeight"]);
    _multiple = ![coder containsValueForKey:@"allowsMultipleSelection"] || [coder decodeBoolForKey:@"allowsMultipleSelection"];
    _empty = ![coder containsValueForKey:@"allowsEmptySelection"] || [coder decodeBoolForKey:@"allowsEmptySelection"];
    _reorders = [coder decodeBoolForKey:@"allowsReordering"];
    _animate = [coder decodeBoolForKey:@"animates"];
    _original = [coder decodeBoolForKey:@"constrainsToOriginalSize"];
    _style = ([coder decodeBoolForKey:@"shadowsCells"] ? IKCellsStyleShadowed : 0) |
             ([coder decodeBoolForKey:@"outlinesCells"] ? IKCellsStyleOutlined : 0) |
             ([coder decodeBoolForKey:@"cellsHaveTitle"] ? IKCellsStyleTitled : 0) |
             ([coder decodeBoolForKey:@"cellsHaveSubtitle"] ? IKCellsStyleSubtitled : 0);
    return self;
}

- (void)encodeWithCoder:(NSCoder *)coder
{
    [super encodeWithCoder:coder];
    if (![coder allowsKeyedCoding])
        return;
    NSSize size = self.cellSize;
    [coder encodeFloat:size.width forKey:@"cellWidth"];
    [coder encodeFloat:size.height forKey:@"cellHeight"];
    [coder encodeBool:_multiple forKey:@"allowsMultipleSelection"];
    [coder encodeBool:_empty forKey:@"allowsEmptySelection"];
    [coder encodeBool:_reorders forKey:@"allowsReordering"];
    [coder encodeBool:_animate forKey:@"animates"];
    [coder encodeBool:_original forKey:@"constrainsToOriginalSize"];
    [coder encodeBool:(_style & IKCellsStyleShadowed) != 0 forKey:@"shadowsCells"];
    [coder encodeBool:(_style & IKCellsStyleOutlined) != 0 forKey:@"outlinesCells"];
    [coder encodeBool:(_style & IKCellsStyleTitled) != 0 forKey:@"cellsHaveTitle"];
    [coder encodeBool:(_style & IKCellsStyleSubtitled) != 0 forKey:@"cellsHaveSubtitle"];
}

- (void)dealloc
{
    [NSNotificationCenter.defaultCenter removeObserver:self];
    [_timer invalidate];
    for (IKImageBrowserCell *cell in _browserCells)
        cell->_browser = nil;
    [_browserCells release];
    [_options release];
    [_groupInfo release];
    [_selected release];
    [_content release];
    [_back release];
    [_front release];
    [_typed release];
    dispatch_release(_reader);
    free(_frames);
    free(_hidden);
    free(_rows);
    free(_groups);
    [super dealloc];
}

#pragma mark Its colours and texts

- (id)valueForUndefinedKey:(NSString *)key { return _options[key]; }

- (void)setValue:(id)value forUndefinedKey:(NSString *)key
{
    if (value)
        _options[key] = value;
    else
        [_options removeObjectForKey:key];
    [self relayout];
}

- (NSDictionary *)titleAttributesSelected:(BOOL)selected
{
    return _options[selected ? IKImageBrowserCellsHighlightedTitleAttributesKey : IKImageBrowserCellsTitleAttributesKey];
}
- (NSDictionary *)subtitleAttributes { return _options[IKImageBrowserCellsSubtitleAttributesKey]; }

static CGFloat lineHeight(NSDictionary *attributes)
{
    NSFont *font = attributes[NSFontAttributeName] ?: [NSFont systemFontOfSize:12];
    return MAX(kTitle, ceil(font.ascender - font.descender + font.leading));
}

- (CGFloat)titleHeight { return lineHeight([self titleAttributesSelected:NO]); }

- (CGFloat)infoHeight
{
    return (_style & IKCellsStyleTitled ? [self titleHeight] : 0) + (_style & IKCellsStyleSubtitled ? lineHeight([self subtitleAttributes]) : 0);
}

- (NSUInteger)cellsStyleMask { return _style; }
- (void)setCellsStyleMask:(NSUInteger)mask
{
    _style = mask;
    [self relayout];
}
- (BOOL)constrainsToOriginalSize { return _original; }
- (void)setConstrainsToOriginalSize:(BOOL)flag
{
    _original = flag;
    self.needsDisplay = YES;
}

- (CALayer *)backgroundLayer { return _back; }
- (void)setBackgroundLayer:(CALayer *)layer
{
    [layer retain];
    [_back release];
    _back = layer;
    self.needsDisplay = YES;
}
- (CALayer *)foregroundLayer { return _front; }
- (void)setForegroundLayer:(CALayer *)layer
{
    [layer retain];
    [_front release];
    _front = layer;
    self.needsDisplay = YES;
}

#pragma mark Its behaviour

- (id)dataSource { return _source; }
- (void)setDataSource:(id)source { _source = source; }
- (id)delegate { return _browserDelegate; }
- (void)setDelegate:(id)delegate { _browserDelegate = delegate; }
- (id)draggingDestinationDelegate { return _dropDelegate; }
- (void)setDraggingDestinationDelegate:(id)delegate { _dropDelegate = delegate; }
- (BOOL)allowsMultipleSelection { return _multiple; }
- (void)setAllowsMultipleSelection:(BOOL)flag { _multiple = flag; }
- (BOOL)allowsEmptySelection { return _empty; }
- (void)setAllowsEmptySelection:(BOOL)flag { _empty = flag; }
- (BOOL)allowsReordering { return _reorders; }
- (void)setAllowsReordering:(BOOL)flag { _reorders = flag; }
- (BOOL)animates { return _animate; }
- (void)setAnimates:(BOOL)flag { _animate = flag; }
- (BOOL)allowsDroppingOnItems { return _dropOn; }
- (void)setAllowsDroppingOnItems:(BOOL)flag { _dropOn = flag; }
- (BOOL)canControlQuickLookPanel { return _quickLook; }
- (void)setCanControlQuickLookPanel:(BOOL)flag { _quickLook = flag; }

- (BOOL)isOpaque { return YES; }
- (BOOL)isFlipped { return NO; }
- (BOOL)acceptsFirstResponder { return YES; }
- (BOOL)becomeFirstResponder
{
    self.needsDisplay = YES;
    return YES;
}
- (BOOL)resignFirstResponder
{
    self.needsDisplay = YES;
    return YES;
}

#pragma mark Bindings

- (NSArray *)exposedBindings
{
    return @[
        NSContentBinding, NSSelectionIndexesBinding, @"zoomValue", @"cellsHaveTitles", @"cellsHaveSubtitles", @"shadowsCells", @"outlinesCells"
    ];
}

- (Class)valueClassForBinding:(NSString *)binding
{
    if ([binding isEqual:NSContentBinding])
        return NSArray.class;
    if ([binding isEqual:NSSelectionIndexesBinding])
        return NSIndexSet.class;
    if ([@[ @"zoomValue", @"cellsHaveTitles", @"cellsHaveSubtitles", @"shadowsCells", @"outlinesCells" ] containsObject:binding])
        return NSNumber.class;
    return [super valueClassForBinding:binding];
}

- (NSArray *)content { return _content; }
- (void)setContent:(NSArray *)content
{
    NSArray *old = _content;
    _content = [content copy];
    [old release];
    [self reloadData];
}
- (void)setSelectionIndexes:(NSIndexSet *)indexes { [self setSelectionIndexes:indexes ?: [NSIndexSet indexSet] byExtendingSelection:NO]; }

- (void)setStyle:(NSUInteger)bit on:(BOOL)flag { self.cellsStyleMask = flag ? _style | bit : _style & ~bit; }
- (BOOL)cellsHaveTitles { return (_style & IKCellsStyleTitled) != 0; }
- (void)setCellsHaveTitles:(BOOL)flag { [self setStyle:IKCellsStyleTitled on:flag]; }
- (BOOL)cellsHaveSubtitles { return (_style & IKCellsStyleSubtitled) != 0; }
- (void)setCellsHaveSubtitles:(BOOL)flag { [self setStyle:IKCellsStyleSubtitled on:flag]; }
- (BOOL)shadowsCells { return (_style & IKCellsStyleShadowed) != 0; }
- (void)setShadowsCells:(BOOL)flag { [self setStyle:IKCellsStyleShadowed on:flag]; }
- (BOOL)outlinesCells { return (_style & IKCellsStyleOutlined) != 0; }
- (void)setOutlinesCells:(BOOL)flag { [self setStyle:IKCellsStyleOutlined on:flag]; }

#pragma mark Data

- (NSUInteger)itemCount { return _source ? [_source numberOfItemsInImageBrowser:self] : _content.count; }
- (id)itemAt:(NSUInteger)i { return _source ? [_source imageBrowser:self itemAtIndex:i] : _content[i]; }

- (IKImageBrowserCell *)newCellForRepresentedItem:(id)item { return [IKImageBrowserCell new]; }

- (void)reloadData { [self reloadWithSelection:YES]; }

- (void)reloadWithSelection:(BOOL)keep
{
    NSMutableDictionary *known = [NSMutableDictionary dictionary];
    NSMutableSet *chosen = [NSMutableSet set];
    for (IKImageBrowserCell *cell in _browserCells) {
        if (cell->_uid)
            known[cell->_uid] = cell;
        if (cell->_chosen && cell->_uid)
            [chosen addObject:cell->_uid];
        cell->_from = [self shownFrameOfCell:cell];
    }
    NSArray *old = [_browserCells autorelease];
    _browserCells = [NSMutableArray new];
    NSMutableIndexSet *selected = [NSMutableIndexSet indexSet];
    NSUInteger count = [self itemCount];
    for (NSUInteger i = 0; i < count; i++) {
        id item = [self itemAt:i];
        NSString *uid = [item respondsToSelector:@selector(imageUID)] ? [item imageUID] : nil;
        NSUInteger version = [item respondsToSelector:@selector(imageVersion)] ? [item imageVersion] : 0;
        IKImageBrowserCell *cell = uid ? [known[uid] retain] : nil;
        if (cell) {
            [known removeObjectForKey:uid];
        } else {
            cell = [self newCellForRepresentedItem:item];
            cell->_browser = self;
            cell->_uid = [uid copy];
            cell->_version = version;
            cell->_from = NSZeroRect;
        }
        if (cell->_item != item) {
            [cell->_item release];
            cell->_item = [item retain];
        }
        if (cell->_version != version) {
            cell->_version = version;
            cell->_asked = 0;
            cell->_pictureState = IKImageStateNoImage;
        }
        cell->_index = i;
        cell->_chosen = uid && [chosen containsObject:uid];
        if (cell->_chosen)
            [selected addIndex:i];
        [_browserCells addObject:cell];
        [cell release];
    }
    for (IKImageBrowserCell *cell in old)
        if (![_browserCells containsObject:cell])
            cell->_browser = nil;
    _loaded = YES;
    [self readGroups];
    [self layoutGrid];
    [self animateFromBefore];
    if (![selected isEqualToIndexSet:_selected])
        [self select:selected];
}

- (void)readGroups
{
    NSMutableDictionary *collapsed = [NSMutableDictionary dictionary];
    for (NSUInteger i = 0; i < _groupCount; i++)
        if (_groups[i].collapsed)
            collapsed[@(_groups[i].range.location)] = @YES;
    free(_groups);
    _groups = NULL;
    _groupCount = 0;
    [_groupInfo removeAllObjects];
    if (![_source respondsToSelector:@selector(numberOfGroupsInImageBrowser:)] ||
        ![_source respondsToSelector:@selector(imageBrowser:groupAtIndex:)])
        return;
    NSUInteger count = [_source numberOfGroupsInImageBrowser:self], total = _browserCells.count;
    _groups = calloc(MAX(1, count), sizeof *_groups);
    for (NSUInteger i = 0; i < count; i++) {
        NSDictionary *info = [_source imageBrowser:self groupAtIndex:i] ?: @{};
        NSRange range = [info[IKImageBrowserGroupRangeKey] rangeValue];
        range = NSIntersectionRange(range, NSMakeRange(0, total));
        Group group = {.range = range, .style = [info[IKImageBrowserGroupStyleKey] integerValue]};
        group.collapsed = collapsed[@(range.location)] != nil;
        [_groupInfo addObject:info];
        _groups[_groupCount++] = group;
    }
}

#pragma mark The grid

- (NSSize)seen
{
    return _clip ? _clip.bounds.size : self.bounds.size;
}

- (CGFloat)mostCell
{
    NSSize seen = [self seen];
    return MIN(seen.width, seen.height) - 20 - [self infoHeight];
}

- (NSSize)cellSize
{
    if (isnan(_zoom))
        return _cell;
    CGFloat side = trunc(kLeast + (MAX(kLeast, [self mostCell]) - kLeast) * _zoom * _zoom + 1e-6);
    return NSMakeSize(side, side);
}

- (void)setCellSize:(NSSize)size
{
    [self willChangeValueForKey:@"zoomValue"];
    _cell = size;
    _zoom = NAN;
    [self didChangeValueForKey:@"zoomValue"];
    [self relayout];
}

- (float)zoomValue
{
    if (!_loaded && isnan(_zoom))
        return 0;
    if (!isnan(_zoom))
        return _zoom;
    CGFloat most = [self mostCell] - kLeast;
    return most > 0 ? sqrt(MAX(0, MAX(_cell.width, _cell.height) - kLeast) / most) : 0;
}

- (void)setZoomValue:(float)value
{
    _zoom = fabs(value);
    [self relayout];
}

- (NSUInteger)contentResizingMask { return _resizing; }
- (void)setContentResizingMask:(NSUInteger)mask
{
    _resizing = mask;
    [self relayout];
}

- (NSSize)intercellSpacing { return NSMakeSize(_loaded ? _gap : _spacing.width, _spacing.height); }
- (void)setIntercellSpacing:(NSSize)size
{
    _spacing = size;
    [self relayout];
}

- (void)relayout
{
    self.needsDisplay = YES;
    if (!_loaded)
        return;
    [self layoutGrid];
}

- (Group *)groupBeginningAt:(NSUInteger)i
{
    for (NSUInteger g = 0; g < _groupCount; g++)
        if (_groups[g].range.length && _groups[g].range.location == i)
            return &_groups[g];
    return NULL;
}

static CGFloat layerHeight(NSDictionary *info, NSString *key, CGFloat other)
{
    CALayer *layer = info[key];
    return layer && layer.bounds.size.height > 0 ? layer.bounds.size.height : other;
}

- (void)layoutGrid
{
    if (_laying)
        return;
    _laying = YES;
    _count = _browserCells.count;
    _frames = reallocf(_frames, MAX(1, _count) * sizeof *_frames);
    _hidden = reallocf(_hidden, MAX(1, _count) * sizeof *_hidden);
    _rows = reallocf(_rows, MAX(1, _count) * sizeof *_rows);
    memset(_hidden, 0, MAX(1, _count) * sizeof *_hidden);
    _rowCount = 0;

    NSSize seen = [self seen], size = self.cellSize;
    CGFloat width = MAX(1, size.width), height = size.height + [self infoHeight], gapY = _spacing.height;
    BOOL oneRow = (_resizing & NSViewWidthSizable) && !(_resizing & NSViewHeightSizable);
    NSInteger fit = (NSInteger)floor((seen.width - 30) / (width + _spacing.width));
    _columns = oneRow ? MAX(1, _count) : (NSUInteger)MAX(1, fit);
    _gap = _spacing.width;
    CGFloat left = kMargin;
    if (_count > _columns) {
        CGFloat even = (seen.width - 20 - _columns * width) / (_columns + 1);
        _gap = even;
        left += even;
    }

    CGFloat y = kMargin, bottom = kMargin;
    NSUInteger column = 0;
#define NEW_ROW() (y = bottom + gapY, column = 0)
#define PLACE(i, inset)                                                                                                                     \
    do {                                                                                                                                    \
        if (column == _columns)                                                                                                             \
            NEW_ROW();                                                                                                                      \
        if (column == 0) {                                                                                                                  \
            bottom = y + height;                                                                                                            \
            _rows[_rowCount++] = (Row){y, bottom, NO};                                                                                      \
        }                                                                                                                                   \
        _frames[i] = NSInsetRect(NSMakeRect(left + column * (width + _gap), y, width, height), inset, inset);                               \
        column++;                                                                                                                           \
    } while (0)

    for (NSUInteger i = 0; i < _count;) {
        Group *group = [self groupBeginningAt:i];
        if (!group) {
            PLACE(i, 0);
            i++;
            continue;
        }
        NSUInteger end = NSMaxRange(group->range);
        NSDictionary *info = _groupInfo[group - _groups];
        if (group->style == IKGroupDisclosureStyle) {
            if (column)
                NEW_ROW();
            CGFloat header = layerHeight(info, IKImageBrowserGroupHeaderLayer, kHeader);
            CGFloat footer = layerHeight(info, IKImageBrowserGroupFooterLayer, 0);
            group->header = NSMakeRect(0, y, seen.width, header);
            y += header;
            CGFloat after = y;
            NSUInteger first = _rowCount;
            for (; i < end; i++) {
                PLACE(i, 0);
                _hidden[i] = group->collapsed;
            }
            if (group->collapsed) {
                for (NSUInteger r = first; r < _rowCount; r++)
                    _rows[r].hidden = YES;
                bottom = y = after;
            } else {
                bottom += footer;
                y = bottom + kTail;
            }
            column = 0;
            continue;
        }
        NSUInteger room = group->collapsed ? 1 : group->range.length;
        if (column && room > _columns - column)
            NEW_ROW();
        NSUInteger from = i;
        if (group->collapsed) {
            PLACE(i, 0);
            for (i++; i < end; i++) {
                _frames[i] = _frames[from];
                _hidden[i] = YES;
            }
        } else {
            for (; i < end; i++)
                PLACE(i, kBezel);
        }
        NSRect box = _frames[from];
        for (NSUInteger k = from; k < end; k++)
            box = NSUnionRect(box, _frames[k]);
        group->header = group->collapsed ? box : NSInsetRect(box, -kBezel, -kBezel);
    }
#undef PLACE
#undef NEW_ROW

    _contentHeight = _count || _groupCount ? bottom + kMargin : 0;
    _contentWidth = oneRow ? kMargin + _count * (width + _gap) : seen.width;
    if (_clip) {
        NSSize whole = NSMakeSize(MAX(seen.width, _contentWidth), MAX(seen.height, _contentHeight));
        if (!NSEqualSizes(whole, self.frame.size)) {
            CGFloat top = self.frame.size.height - NSMaxY(_clip.bounds); /* what is above what is seen stays above */
            [super setFrameSize:whole];
            [_clip scrollToPoint:NSMakePoint(_clip.bounds.origin.x, MAX(0, whole.height - seen.height - top))];
            [self.enclosingScrollView reflectScrolledClipView:_clip];
        }
    }
    _laying = NO;
    [self readSoon];
    self.needsDisplay = YES;
}

- (void)setFrameSize:(NSSize)size
{
    [super setFrameSize:size];
    if (!_laying && _loaded)
        [self layoutGrid];
}

- (void)roomChanged:(NSNotification *)note
{
    if (_loaded)
        [self layoutGrid];
}

- (void)scrolled:(NSNotification *)note
{
    [self readSoon];
    self.needsDisplay = YES;
}

- (void)viewWillMoveToSuperview:(NSView *)view
{
    if (_clip) {
        [NSNotificationCenter.defaultCenter removeObserver:self name:NSViewFrameDidChangeNotification object:_clip];
        [NSNotificationCenter.defaultCenter removeObserver:self name:NSViewBoundsDidChangeNotification object:_clip];
        _clip = nil;
    }
    [super viewWillMoveToSuperview:view];
}

- (void)viewDidMoveToSuperview
{
    [super viewDidMoveToSuperview];
    if (![self.superview isKindOfClass:NSClipView.class])
        return;
    _clip = (NSClipView *)self.superview;
    _clip.postsFrameChangedNotifications = _clip.postsBoundsChangedNotifications = YES;
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    [center addObserver:self selector:@selector(roomChanged:) name:NSViewFrameDidChangeNotification object:_clip];
    [center addObserver:self selector:@selector(scrolled:) name:NSViewBoundsDidChangeNotification object:_clip];
    if (_loaded)
        [self layoutGrid];
}

- (NSRect)up:(NSRect)rect
{
    rect.origin.y = self.bounds.size.height - NSMaxY(rect);
    return rect;
}

- (NSRect)itemFrameAtIndex:(NSInteger)index
{
    if (index >= 0 && (NSUInteger)index < _count)
        return [self up:_frames[index]];
    CGFloat top = self.bounds.size.height;
    if (index < 0 || !_count)
        return NSMakeRect(0, top, 0, 0);
    /* Where it would be. */
    NSSize size = self.cellSize;
    CGFloat height = size.height + [self infoHeight], left = _frames[0].origin.x;
    return [self up:NSMakeRect(left + (index % _columns) * (size.width + _gap), kMargin + (index / _columns) * (height + _spacing.height),
                               size.width, height)];
}

/* A cell's own, on its way there when the grid is animated. */
- (NSRect)shownFrameOfCell:(IKImageBrowserCell *)cell
{
    if (cell->_index >= _count)
        return NSZeroRect;
    NSRect to = [self itemFrameAtIndex:cell->_index];
    if (_progress >= 1 || NSIsEmptyRect(cell->_from))
        return to;
    CGFloat t = _progress * _progress * (3 - 2 * _progress);
#define BETWEEN(f) to.f = cell->_from.f + (to.f - cell->_from.f) * t
    BETWEEN(origin.x);
    BETWEEN(origin.y);
    BETWEEN(size.width);
    BETWEEN(size.height);
#undef BETWEEN
    return to;
}

- (void)animateFromBefore
{
    if (!_animate || !self.window.isVisible)
        return;
    _progress = 0;
    if (!_timer)
        _timer = [NSTimer scheduledTimerWithTimeInterval:1. / 60 target:self selector:@selector(step:) userInfo:nil repeats:YES];
}

- (void)step:(NSTimer *)timer
{
    _progress += 1. / 60 / 0.25;
    if (_progress >= 1) {
        _progress = 1;
        [_timer invalidate];
        _timer = nil;
    }
    self.needsDisplay = YES;
}

- (void)viewDidMoveToWindow
{
    [super viewDidMoveToWindow];
    if (_loaded)
        [self readSoon];
}

- (void)viewWillMoveToWindow:(NSWindow *)window
{
    if (!window) {
        [_timer invalidate];
        _timer = nil;
        _progress = 1;
    }
    [super viewWillMoveToWindow:window];
}

- (NSUInteger)numberOfRows { return _rowCount; }
- (NSUInteger)numberOfColumns { return _columns; }

- (NSRect)rectOfRow:(NSUInteger)index
{
    CGFloat width = MAX(_contentWidth, [self seen].width) - 30, height = self.cellSize.height + [self infoHeight];
    CGFloat top = kMargin + index * (height + _spacing.height);
    NSUInteger at = 0;
    for (NSUInteger r = 0; r < _rowCount; r++) {
        if (_rows[r].hidden)
            continue;
        if (at++ == index)
            top = _rows[r].top;
    }
    return [self up:NSMakeRect(kMargin, top, width, height)];
}

- (NSRect)rectOfColumn:(NSUInteger)index
{
    CGFloat width = self.cellSize.width, bottom = 0, top = self.bounds.size.height;
    for (NSUInteger r = 0; r < _rowCount; r++)
        if (!_rows[r].hidden)
            bottom = MAX(bottom, _rows[r].bottom);
    if (!_rowCount)
        bottom = -kMargin;
    CGFloat left = kMargin + (_count > _columns ? _gap : 0), low = top - bottom + kMargin;
    return NSMakeRect(left + index * (width + _gap), low, width, top - kMargin - low);
}

- (NSIndexSet *)rowIndexesInRect:(NSRect)rect
{
    NSMutableIndexSet *found = [NSMutableIndexSet indexSet];
    CGFloat height = self.bounds.size.height, top = height - NSMaxY(rect), bottom = height - NSMinY(rect);
    NSUInteger at = 0;
    for (NSUInteger r = 0; r < _rowCount; r++) {
        if (_rows[r].hidden)
            continue;
        if (bottom > (at ? _rows[r].top : 0) && top < _rows[r].bottom + _spacing.height)
            [found addIndex:at];
        at++;
    }
    return found;
}

- (NSIndexSet *)columnIndexesInRect:(NSRect)rect
{
    NSMutableIndexSet *found = [NSMutableIndexSet indexSet];
    for (NSUInteger c = 0; c < _columns; c++) {
        NSRect column = [self rectOfColumn:c];
        if (NSMaxX(rect) > column.origin.x && rect.origin.x < NSMaxX(column))
            [found addIndex:c];
    }
    return found;
}

- (NSInteger)indexOfItemAtPoint:(NSPoint)point
{
    for (NSUInteger i = 0; i < _count; i++)
        if (!_hidden[i] && NSPointInRect(point, NSInsetRect([self itemFrameAtIndex:i], -5, -5)) && [_browserCells[i] isAt:point])
            return i;
    return NSNotFound;
}

- (NSIndexSet *)itemsIn:(NSRect)rect
{
    NSMutableIndexSet *found = [NSMutableIndexSet indexSet];
    for (NSUInteger i = 0; i < _count; i++)
        if (!_hidden[i] && NSIntersectsRect(rect, [self itemFrameAtIndex:i]))
            [found addIndex:i];
    return found;
}

- (NSIndexSet *)visibleItemIndexes { return [self itemsIn:_clip ? [self convertRect:_clip.bounds fromView:_clip] : self.bounds]; }

- (IKImageBrowserCell *)cellForItemAtIndex:(NSUInteger)index
{
    return [_browserCells objectAtIndex:index]; /* raises beyond the last, as macOS's */
}

- (void)scrollIndexToVisible:(NSInteger)index
{
    if (index < 0 || (NSUInteger)index >= _count)
        return;
    NSRect frame = NSInsetRect([self itemFrameAtIndex:index], -8, -8);
    if (_rowCount && _frames[index].origin.y <= _rows[0].top + kBezel) /* all of the margin at the ends */
        frame.size.height = self.bounds.size.height - frame.origin.y;
    if (_rowCount && NSMaxY(_frames[index]) >= _rows[_rowCount - 1].bottom - kBezel) {
        frame.size.height += frame.origin.y;
        frame.origin.y = 0;
    }
    [self scrollRectToVisible:NSIntersectionRect(frame, self.bounds)];
}

#pragma mark Groups

- (void)setGroup:(NSUInteger)index collapsed:(BOOL)flag
{
    if (index >= _groupCount || _groups[index].collapsed == flag)
        return;
    for (IKImageBrowserCell *cell in _browserCells)
        cell->_from = [self shownFrameOfCell:cell];
    _groups[index].collapsed = flag;
    [self layoutGrid];
    [self animateFromBefore];
}

- (void)expandGroupAtIndex:(NSUInteger)index { [self setGroup:index collapsed:NO]; }
- (void)collapseGroupAtIndex:(NSUInteger)index { [self setGroup:index collapsed:YES]; }
- (BOOL)isGroupExpandedAtIndex:(NSUInteger)index { return index < _groupCount && !_groups[index].collapsed; }

#pragma mark Selection

- (NSIndexSet *)selectionIndexes { return [[_selected copy] autorelease]; }

- (void)select:(NSIndexSet *)indexes
{
    if ([indexes isEqualToIndexSet:_selected])
        return;
    [self willChangeValueForKey:@"selectionIndexes"];
    NSMutableIndexSet *old = _selected;
    _selected = [indexes mutableCopy];
    [old release];
    for (IKImageBrowserCell *cell in _browserCells)
        cell->_chosen = [_selected containsIndex:cell->_index];
    [self didChangeValueForKey:@"selectionIndexes"];
    self.needsDisplay = YES;
    if ([_browserDelegate respondsToSelector:@selector(imageBrowserSelectionDidChange:)])
        [_browserDelegate imageBrowserSelectionDidChange:self];
    NSDictionary *bound = [self infoForBinding:NSSelectionIndexesBinding];
    if (bound)
        [bound[NSObservedObjectKey] setValue:self.selectionIndexes forKeyPath:bound[NSObservedKeyPathKey]];
    if (_quickLook && QLPreviewPanel.sharedPreviewPanelExists && QLPreviewPanel.sharedPreviewPanel.dataSource == (id)self)
        [QLPreviewPanel.sharedPreviewPanel reloadData];
}

- (void)setSelectionIndexes:(NSIndexSet *)indexes byExtendingSelection:(BOOL)extend
{
    NSMutableIndexSet *all = [[indexes mutableCopy] autorelease];
    [all removeIndexesInRange:NSMakeRange(_count, NSNotFound - 1 - _count)];
    if (extend)
        [all addIndexes:_selected];
    [self select:all];
}

- (void)selectAll:(id)sender
{
    if (_multiple)
        [self select:[NSIndexSet indexSetWithIndexesInRange:NSMakeRange(0, _count)]];
}

- (BOOL)validateMenuItem:(NSMenuItem *)item
{
    if (item.action == @selector(selectAll:))
        return _multiple && _count;
    if (item.action == @selector(copy:))
        return _selected.count && [_source respondsToSelector:@selector(imageBrowser:writeItemsAtIndexes:toPasteboard:)];
    if (item.action == @selector(delete:) || item.action == @selector(cut:))
        return _selected.count && [_source respondsToSelector:@selector(imageBrowser:removeItemsAtIndexes:)];
    return YES;
}

- (void)copy:(id)sender
{
    if (!_selected.count || ![_source respondsToSelector:@selector(imageBrowser:writeItemsAtIndexes:toPasteboard:)])
        return;
    [NSPasteboard.generalPasteboard clearContents];
    [_source imageBrowser:self writeItemsAtIndexes:self.selectionIndexes toPasteboard:NSPasteboard.generalPasteboard];
}

- (void)delete:(id)sender
{
    if (_selected.count && [_source respondsToSelector:@selector(imageBrowser:removeItemsAtIndexes:)])
        [_source imageBrowser:self removeItemsAtIndexes:self.selectionIndexes];
}

- (void)cut:(id)sender
{
    [self copy:sender];
    [self delete:sender];
}

#pragma mark Keys

- (void)moveBy:(NSInteger)step extending:(BOOL)extend
{
    if (!_count)
        return;
    NSInteger to;
    if (!_selected.count) {
        to = step > 0 ? 0 : _count - 1;
    } else {
        NSInteger from = step > 0 ? _selected.lastIndex : _selected.firstIndex;
        if (!extend)
            from = _selected.count > 1 ? (NSInteger)_selected.lastIndex : from;
        to = MAX(0, MIN((NSInteger)_count - 1, from + step));
        while (_hidden[to] && to > 0 && to < (NSInteger)_count - 1)
            to += step > 0 ? 1 : -1;
        if (_hidden[to])
            return;
        if (extend && _multiple) {
            NSMutableIndexSet *more = [[_selected mutableCopy] autorelease];
            [more addIndexesInRange:NSMakeRange(MIN(from, to), labs(from - to) + 1)];
            [self select:more];
            [self scrollIndexToVisible:to];
            return;
        }
    }
    [self select:[NSIndexSet indexSetWithIndex:to]];
    [self scrollIndexToVisible:to];
}

- (BOOL)typeSelect:(NSEvent *)event
{
    NSString *text = event.characters;
    if (!text.length || event.modifierFlags & (NSEventModifierFlagCommand | NSEventModifierFlagControl) ||
        ![NSCharacterSet.alphanumericCharacterSet characterIsMember:[text characterAtIndex:0]])
        return NO;
    if (!_typed)
        _typed = [NSMutableString new];
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    if (now - _typedAt > 1)
        _typed.string = @"";
    _typedAt = now;
    [_typed appendString:text];
    for (IKImageBrowserCell *cell in _browserCells) {
        NSString *title = [cell titleText];
        if (_hidden[cell->_index] || !title ||
            [title rangeOfString:_typed options:NSCaseInsensitiveSearch | NSAnchoredSearch].location == NSNotFound)
            continue;
        [self select:[NSIndexSet indexSetWithIndex:cell->_index]];
        [self scrollIndexToVisible:cell->_index];
        break;
    }
    return YES;
}

- (void)keyDown:(NSEvent *)event
{
    NSString *keys = event.charactersIgnoringModifiers;
    unichar key = keys.length ? [keys characterAtIndex:0] : 0;
    BOOL extend = (event.modifierFlags & NSEventModifierFlagShift) != 0;
    switch (key) {
    case NSLeftArrowFunctionKey:
        [self moveBy:-1 extending:extend];
        break;
    case NSRightArrowFunctionKey:
        [self moveBy:1 extending:extend];
        break;
    case NSUpArrowFunctionKey:
        [self moveBy:-(NSInteger)_columns extending:extend];
        break;
    case NSDownArrowFunctionKey:
        [self moveBy:_columns extending:extend];
        break;
    case 0x7f:
    case NSDeleteFunctionKey:
        [self delete:nil];
        break;
    case ' ':
        if (_quickLook)
            [self toggleQuickLook];
        break;
    case NSHomeFunctionKey:
        [self scrollPoint:NSMakePoint(0, self.bounds.size.height)];
        break;
    case NSEndFunctionKey:
        [self scrollPoint:NSZeroPoint];
        break;
    default:
        if (![self typeSelect:event])
            [super keyDown:event];
    }
}

#pragma mark The mouse

- (NSInteger)groupHeaderAt:(NSPoint)point
{
    for (NSUInteger g = 0; g < _groupCount; g++)
        if (_groups[g].range.length && _groups[g].style == IKGroupDisclosureStyle && NSPointInRect(point, [self up:_groups[g].header]))
            return g;
    return -1;
}

- (void)mouseDown:(NSEvent *)event
{
    [self.window makeFirstResponder:self];
    NSPoint point = [self convertPoint:event.locationInWindow fromView:nil];
    NSInteger index = [self indexOfItemAtPoint:point];
    BOOL command = (event.modifierFlags & NSEventModifierFlagCommand) != 0, shift = (event.modifierFlags & NSEventModifierFlagShift) != 0;
    if (index == NSNotFound) {
        NSInteger header = [self groupHeaderAt:point];
        if (header >= 0) {
            [self setGroup:header collapsed:!_groups[header].collapsed];
            return;
        }
        [self bandFrom:event extending:command || shift];
        return;
    }
    NSMutableIndexSet *now = [[_selected mutableCopy] autorelease];
    if (command) {
        if ([now containsIndex:index]) {
            if (_empty || now.count > 1)
                [now removeIndex:index];
        } else {
            if (!_multiple)
                [now removeAllIndexes];
            [now addIndex:index];
        }
    } else if (shift && _multiple && _selected.count) {
        NSUInteger first = MIN(_selected.firstIndex, (NSUInteger)index), last = MAX((NSUInteger)index, _selected.firstIndex);
        [now addIndexesInRange:NSMakeRange(first, last - first + 1)];
    } else if (![now containsIndex:index] || (!_multiple && !_empty)) {
        [now removeAllIndexes];
        [now addIndex:index];
    }
    [self select:now];
    if (event.clickCount == 2) {
        if ([_browserDelegate respondsToSelector:@selector(imageBrowser:cellWasDoubleClickedAtIndex:)])
            [_browserDelegate imageBrowser:self cellWasDoubleClickedAtIndex:index];
        return;
    }
    if (![_selected containsIndex:index])
        return;
    NSEvent *next;
    while ((next = [self.window nextEventMatchingMask:NSEventMaskLeftMouseDragged | NSEventMaskLeftMouseUp]).type ==
           NSEventTypeLeftMouseDragged) {
        NSPoint to = next.locationInWindow, from = event.locationInWindow;
        if (hypot(to.x - from.x, to.y - from.y) < 4)
            continue;
        [self dragFrom:event index:index];
        return;
    }
}

/* A rubber band from the background. */
- (void)bandFrom:(NSEvent *)event extending:(BOOL)extend
{
    NSPoint from = [self convertPoint:event.locationInWindow fromView:nil];
    NSIndexSet *before = extend ? self.selectionIndexes : [NSIndexSet indexSet];
    if (!extend && _empty)
        [self select:before];
    if (!_multiple)
        return;
    while ((event = [self.window nextEventMatchingMask:NSEventMaskLeftMouseDragged | NSEventMaskLeftMouseUp]).type ==
           NSEventTypeLeftMouseDragged) {
        [self autoscroll:event];
        NSPoint to = [self convertPoint:event.locationInWindow fromView:nil];
        _band = NSMakeRect(MIN(from.x, to.x), MIN(from.y, to.y), MAX(1, fabs(to.x - from.x)), MAX(1, fabs(to.y - from.y)));
        NSMutableIndexSet *now = [[before mutableCopy] autorelease];
        [now addIndexes:[self itemsIn:_band]];
        if (now.count || _empty)
            [self select:now];
        self.needsDisplay = YES;
    }
    _band = NSZeroRect;
    self.needsDisplay = YES;
}

- (void)rightMouseDown:(NSEvent *)event
{
    NSInteger index = [self indexOfItemAtPoint:[self convertPoint:event.locationInWindow fromView:nil]];
    if (index != NSNotFound) {
        if ([_browserDelegate respondsToSelector:@selector(imageBrowser:cellWasRightClickedAtIndex:withEvent:)])
            [_browserDelegate imageBrowser:self cellWasRightClickedAtIndex:index withEvent:event];
    } else if ([_browserDelegate respondsToSelector:@selector(imageBrowser:backgroundWasRightClickedWithEvent:)]) {
        [_browserDelegate imageBrowser:self backgroundWasRightClickedWithEvent:event];
    }
}

- (void)magnifyWithEvent:(NSEvent *)event
{
    [self willChangeValueForKey:@"zoomValue"];
    self.zoomValue = MIN(1, MAX(0, self.zoomValue + event.magnification / 2));
    [self didChangeValueForKey:@"zoomValue"];
}

#pragma mark Dragging out

- (void)dragFrom:(NSEvent *)event index:(NSUInteger)index
{
    NSIndexSet *indexes = self.selectionIndexes;
    NSPasteboard *board = [NSPasteboard pasteboardWithName:NSPasteboardNameDrag];
    [board clearContents];
    NSUInteger written = 0;
    if ([_source respondsToSelector:@selector(imageBrowser:writeItemsAtIndexes:toPasteboard:)])
        written = [_source imageBrowser:self writeItemsAtIndexes:indexes toPasteboard:board];
    if (!written && !_reorders)
        return;
    if (_reorders) {
        [board addTypes:@[ kReorderType ] owner:nil];
        [board setData:[NSKeyedArchiver archivedDataWithRootObject:indexes requiringSecureCoding:YES error:NULL] forType:kReorderType];
    }
    IKImageBrowserCell *cell = _browserCells[index];
    NSRect frame = [cell imageFrame];
    if (NSIsEmptyRect(frame))
        return;
    NSImage *image = [[[NSImage alloc] initWithSize:frame.size] autorelease];
    [image lockFocus];
    if (cell->_picture) {
        CGContextRef c = NSGraphicsContext.currentContext.CGContext;
        CGContextSetAlpha(c, 0.7);
        CGContextDrawImage(c, CGRectMake(0, 0, frame.size.width, frame.size.height), cell->_picture);
    }
    if (indexes.count > 1) {
        NSString *count = [NSString stringWithFormat:@"%lu", (unsigned long)indexes.count];
        NSDictionary *look = @{NSFontAttributeName : [NSFont boldSystemFontOfSize:11], NSForegroundColorAttributeName : NSColor.whiteColor};
        NSSize size = [count sizeWithAttributes:look];
        NSRect badge = NSMakeRect(0, 0, MAX(18, size.width + 10), 18);
        [NSColor.redColor set];
        [[NSBezierPath bezierPathWithRoundedRect:badge xRadius:9 yRadius:9] fill];
        [count drawAtPoint:NSMakePoint((badge.size.width - size.width) / 2, (18 - size.height) / 2) withAttributes:look];
    }
    [image unlockFocus];
    [self dragImage:image at:frame.origin offset:NSZeroSize event:event pasteboard:board source:self slideBack:YES];
}

- (NSDragOperation)draggingSession:(NSDraggingSession *)session sourceOperationMaskForDraggingContext:(NSDraggingContext)context
{
    return context == NSDraggingContextWithinApplication ? NSDragOperationCopy | NSDragOperationMove | NSDragOperationGeneric
                                                         : NSDragOperationCopy | NSDragOperationGeneric;
}

#pragma mark Dropping

- (NSUInteger)indexAtLocationOfDroppedItem { return _dropIndex; }
- (IKImageBrowserDropOperation)dropOperation { return _dropOperation; }
- (void)setDropIndex:(NSInteger)index dropOperation:(IKImageBrowserDropOperation)operation
{
    _dropIndex = index;
    _dropOperation = operation;
    self.needsDisplay = YES;
}

- (void)findDrop:(id<NSDraggingInfo>)info
{
    NSPoint point = [self convertPoint:info.draggingLocation fromView:nil];
    NSInteger index = [self indexOfItemAtPoint:point];
    if (index != NSNotFound) {
        NSRect frame = [self itemFrameAtIndex:index];
        CGFloat x = (point.x - frame.origin.x) / frame.size.width;
        if (_dropOn && x > 0.25 && x < 0.75)
            [self setDropIndex:index dropOperation:IKImageBrowserDropOn];
        else
            [self setDropIndex:x < 0.5 ? index : index + 1 dropOperation:IKImageBrowserDropBefore];
        return;
    }
    /* Between the cells of a row, or after the last above. */
    NSInteger before = _count;
    for (NSUInteger i = 0; i < _count; i++) {
        NSRect frame = NSInsetRect([self itemFrameAtIndex:i], 0, -_spacing.height / 2);
        if (_hidden[i] || point.y < NSMinY(frame))
            continue;
        if (point.y > NSMaxY(frame) || point.x < NSMidX(frame)) {
            before = i;
            break;
        }
    }
    [self setDropIndex:before dropOperation:IKImageBrowserDropBefore];
}

- (BOOL)isReordering:(id<NSDraggingInfo>)info { return _reorders && info.draggingSource == self; }

- (NSDragOperation)dragged:(id<NSDraggingInfo>)info entering:(BOOL)entering
{
    [self findDrop:info];
    NSDragOperation operation = NSDragOperationNone;
    if ([self isReordering:info])
        operation = _dropOperation == IKImageBrowserDropBefore ? NSDragOperationMove : NSDragOperationNone;
    if (!operation && _dropDelegate) {
        SEL first = @selector(draggingEntered:), later = @selector(draggingUpdated:);
        if (!entering && [_dropDelegate respondsToSelector:later])
            operation = [_dropDelegate draggingUpdated:info];
        else if ([_dropDelegate respondsToSelector:first])
            operation = [_dropDelegate draggingEntered:info];
    }
    _dropping = operation != NSDragOperationNone;
    self.needsDisplay = YES;
    return operation;
}

- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)info { return [self dragged:info entering:YES]; }
- (NSDragOperation)draggingUpdated:(id<NSDraggingInfo>)info { return [self dragged:info entering:NO]; }

- (void)draggingExited:(id<NSDraggingInfo>)info
{
    _dropping = NO;
    self.needsDisplay = YES;
    if ([_dropDelegate respondsToSelector:_cmd])
        [_dropDelegate draggingExited:info];
}

- (BOOL)prepareForDragOperation:(id<NSDraggingInfo>)info
{
    if ([self isReordering:info] || ![_dropDelegate respondsToSelector:_cmd])
        return YES;
    return [_dropDelegate prepareForDragOperation:info];
}

- (BOOL)performDragOperation:(id<NSDraggingInfo>)info
{
    _dropping = NO;
    self.needsDisplay = YES;
    if ([self isReordering:info] && _dropOperation == IKImageBrowserDropBefore) {
        NSData *data = [info.draggingPasteboard dataForType:kReorderType];
        NSIndexSet *indexes = data ? [NSKeyedUnarchiver unarchivedObjectOfClass:NSIndexSet.class fromData:data error:NULL] : nil;
        if (!indexes || ![_source respondsToSelector:@selector(imageBrowser:moveItemsAtIndexes:toIndex:)])
            return NO;
        if (![_source imageBrowser:self moveItemsAtIndexes:indexes toIndex:_dropIndex])
            return NO;
        [self reloadData];
        return YES;
    }
    return [_dropDelegate respondsToSelector:_cmd] && [_dropDelegate performDragOperation:info];
}

- (void)concludeDragOperation:(id<NSDraggingInfo>)info
{
    if ([_dropDelegate respondsToSelector:_cmd])
        [_dropDelegate concludeDragOperation:info];
}

#pragma mark Quick Look

- (void)toggleQuickLook
{
    if (QLPreviewPanel.sharedPreviewPanelExists && QLPreviewPanel.sharedPreviewPanel.isVisible)
        [QLPreviewPanel.sharedPreviewPanel orderOut:nil];
    else if (_selected.count)
        [QLPreviewPanel.sharedPreviewPanel makeKeyAndOrderFront:nil];
}

- (BOOL)acceptsPreviewPanelControl:(QLPreviewPanel *)panel { return _quickLook; }
- (void)beginPreviewPanelControl:(QLPreviewPanel *)panel { panel.dataSource = (id)self; }
- (void)endPreviewPanelControl:(QLPreviewPanel *)panel { panel.dataSource = nil; }

/* Those that are files. */
- (NSArray *)previewItems
{
    NSMutableArray *items = [NSMutableArray array];
    [_selected enumerateIndexesUsingBlock:^(NSUInteger i, BOOL *stop) {
        id item = ((IKImageBrowserCell *)self->_browserCells[i])->_item, thing = [item imageRepresentation];
        if ([item conformsToProtocol:@protocol(QLPreviewItem)])
            [items addObject:item];
        else if ([thing isKindOfClass:NSURL.class])
            [items addObject:thing];
        else if ([thing isKindOfClass:NSString.class])
            [items addObject:[NSURL fileURLWithPath:thing]];
    }];
    return items;
}

- (NSInteger)numberOfPreviewItemsInPreviewPanel:(QLPreviewPanel *)panel { return [self previewItems].count; }
- (id<QLPreviewItem>)previewPanel:(QLPreviewPanel *)panel previewItemAtIndex:(NSInteger)index
{
    NSArray *items = [self previewItems];
    return index >= 0 && (NSUInteger)index < items.count ? items[index] : nil;
}

#pragma mark Pictures

/* The pictures of what is seen, once the grid has settled. */
- (void)readSoon
{
    if (_reading || !self.window)
        return;
    _reading = YES;
    dispatch_async(dispatch_get_main_queue(), ^{
        self->_reading = NO;
        [self.visibleItemIndexes enumerateIndexesUsingBlock:^(NSUInteger i, BOOL *stop) {
            [self readPictureOf:self->_browserCells[i]];
        }];
    });
}

- (void)readPictureOf:(IKImageBrowserCell *)cell
{
    NSSize size = [cell imageContainerFrame].size;
    CGFloat side = MAX(1, ceil(MAX(size.width, size.height) * (self.window.backingScaleFactor ?: 1)));
    if (side <= cell->_asked || cell->_pictureState == IKImageStateInvalid)
        return;
    id item = cell->_item;
    if (![item respondsToSelector:@selector(imageRepresentation)] || ![item respondsToSelector:@selector(imageRepresentationType)])
        return;
    NSString *type = [item imageRepresentationType];
    id thing = [item imageRepresentation];
    if (!thing)
        return;
    NSSize full = NSZeroSize;
    CGImageRef now = newPictureInMemory(type, thing, &full);
    if (now) {
        [self give:cell picture:now full:full];
        CGImageRelease(now);
        cell->_asked = CGFLOAT_MAX;
        return;
    }
    side = MIN(4096, MAX(256, side * 1.5));
    cell->_asked = side;
    NSUInteger version = cell->_version;
    dispatch_async(_reader, ^{
        @autoreleasepool {
            NSSize whole = NSZeroSize;
            CGImageSourceRef source = newSource(type, thing);
            CGImageRef made = source ? newThumbnail(source, side, &whole) : NULL;
            if (source)
                CFRelease(source);
            dispatch_async(dispatch_get_main_queue(), ^{
                if (cell->_browser == self && cell->_version == version) {
                    if (made)
                        [self give:cell picture:made full:whole];
                    else if (!cell->_picture)
                        cell->_pictureState = IKImageStateInvalid;
                }
                CGImageRelease(made);
            });
        }
    });
}

- (void)give:(IKImageBrowserCell *)cell picture:(CGImageRef)picture full:(NSSize)full
{
    CGImageRetain(picture);
    CGImageRelease(cell->_picture);
    cell->_picture = picture;
    cell->_full = full;
    cell->_pictureState = IKImageStateReady;
    [self setNeedsDisplayInRect:NSInsetRect([cell frame], -12, -12)];
}

#pragma mark Drawing

- (void)drawGroups:(NSRect)dirty
{
    for (NSUInteger g = 0; g < _groupCount; g++) {
        Group *group = &_groups[g];
        NSDictionary *info = _groupInfo[g];
        NSRect box = [self up:group->header];
        if (!group->range.length)
            continue;
        NSColor *color = info[IKImageBrowserGroupBackgroundColorKey];
        if (group->style != IKGroupDisclosureStyle) {
            [(color ?: [NSColor colorWithCalibratedWhite:0.5 alpha:0.25]) set];
            [[NSBezierPath bezierPathWithRoundedRect:box xRadius:kBezel yRadius:kBezel] fill];
            continue;
        }
        if (!NSIntersectsRect(box, dirty))
            continue;
        CALayer *own = info[IKImageBrowserGroupHeaderLayer];
        if (own) {
            drawLayer(own, box);
            continue;
        }
        [(color ?: [NSColor colorWithCalibratedWhite:0.92 alpha:1]) set];
        NSRectFill(box);
        CGFloat x = box.origin.x + 16, y = NSMidY(box);
        NSBezierPath *triangle = [NSBezierPath bezierPath];
        if (group->collapsed) {
            [triangle moveToPoint:NSMakePoint(x - 3, y - 5)];
            [triangle lineToPoint:NSMakePoint(x + 5, y)];
            [triangle lineToPoint:NSMakePoint(x - 3, y + 5)];
        } else {
            [triangle moveToPoint:NSMakePoint(x - 5, y + 3)];
            [triangle lineToPoint:NSMakePoint(x + 5, y + 3)];
            [triangle lineToPoint:NSMakePoint(x, y - 5)];
        }
        [[NSColor colorWithCalibratedWhite:0.4 alpha:1] set];
        [triangle fill];
        id title = info[IKImageBrowserGroupTitleKey];
        NSDictionary *look = @{NSFontAttributeName : [NSFont boldSystemFontOfSize:13], NSForegroundColorAttributeName : NSColor.blackColor};
        if ([title isKindOfClass:NSString.class])
            title = [[[NSAttributedString alloc] initWithString:title attributes:look] autorelease];
        NSSize size = [title size];
        [(NSAttributedString *)title drawAtPoint:NSMakePoint(x + 12, y - size.height / 2)];
    }
    for (NSUInteger g = 0; g < _groupCount; g++) {
        CALayer *own = _groupInfo[g][IKImageBrowserGroupFooterLayer];
        if (!own || !_groups[g].range.length || _groups[g].collapsed || _groups[g].style != IKGroupDisclosureStyle)
            continue;
        CGFloat bottom = NSMaxY(_frames[NSMaxRange(_groups[g].range) - 1]);
        drawLayer(own, [self up:NSMakeRect(0, bottom, _contentWidth, own.bounds.size.height)]);
    }
}

- (void)drawRect:(NSRect)dirty
{
    NSRect seen = _clip ? self.visibleRect : self.bounds;
    [(NSColor *)_options[IKImageBrowserBackgroundColorKey] set];
    NSRectFill(dirty);
    if (_back)
        drawLayer(_back, seen);
    [self drawGroups:dirty];
    for (IKImageBrowserCell *cell in _browserCells) {
        if (cell->_index >= _count || _hidden[cell->_index])
            continue;
        if (!NSIntersectsRect(NSInsetRect([cell frame], -12, -12), dirty))
            continue;
        [self readPictureOf:cell];
        [cell drawCell];
    }
    if (_dropping && _count) {
        [(NSColor *)_options[IKImageBrowserSelectionColorKey] set];
        if (_dropOperation == IKImageBrowserDropOn) {
            NSBezierPath *ring = [NSBezierPath bezierPathWithRoundedRect:[self itemFrameAtIndex:_dropIndex] xRadius:6 yRadius:6];
            ring.lineWidth = 3;
            [ring stroke];
        } else {
            BOOL end = (NSUInteger)_dropIndex >= _count;
            NSRect frame = [self itemFrameAtIndex:end ? _count - 1 : _dropIndex];
            CGFloat x = end ? NSMaxX(frame) + MIN(_gap, 20) / 2 : NSMinX(frame) - MIN(_gap, 20) / 2;
            NSRectFill(NSMakeRect(x - 1, frame.origin.y, 2, frame.size.height));
        }
    }
    if (!NSIsEmptyRect(_band)) {
        [[NSColor colorWithCalibratedWhite:0.5 alpha:0.25] set];
        NSRectFillUsingOperation(_band, NSCompositingOperationSourceOver);
        [[NSColor colorWithCalibratedWhite:0.4 alpha:0.8] set];
        NSFrameRectWithWidthUsingOperation(_band, 1, NSCompositingOperationSourceOver);
    }
    if (_front)
        drawLayer(_front, seen);
}

#pragma mark Accessibility

- (BOOL)isAccessibilityElement { return YES; }
- (NSAccessibilityRole)accessibilityRole { return NSAccessibilityListRole; }

- (NSArray *)elementsAt:(NSIndexSet *)indexes
{
    NSMutableArray *elements = [NSMutableArray array];
    [indexes enumerateIndexesUsingBlock:^(NSUInteger i, BOOL *stop) {
        IKImageBrowserCell *cell = self->_browserCells[i];
        NSRect frame = [self.window convertRectToScreen:[self convertRect:[cell frame] toView:nil]];
        NSAccessibilityElement *element = [NSAccessibilityElement accessibilityElementWithRole:NSAccessibilityImageRole
                                                                                         frame:frame
                                                                                         label:[cell titleText]
                                                                                        parent:self];
        element.accessibilitySelected = cell->_chosen;
        [elements addObject:element];
    }];
    return elements;
}

- (NSArray *)accessibilityChildren { return [self elementsAt:[NSIndexSet indexSetWithIndexesInRange:NSMakeRange(0, _count)]]; }
- (NSArray *)accessibilityVisibleChildren { return [self elementsAt:self.visibleItemIndexes]; }
- (NSArray *)accessibilitySelectedChildren { return [self elementsAt:_selected]; }

@end
