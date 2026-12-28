/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * What is on the desktop: the window below all others that a Browser without a frame shows ~/Desktop
 * in, and where each item stands there. The desktop is a grid of cells, filled from the top right down.
 * An item keeps the cell it has, or is dragged to, by its name.
 */
#import "Files.h"

enum { CELL = 120, ITEM = 116 };

#pragma mark - The window

@interface DesktopWindow : NSWindow
@end

@implementation DesktopWindow
- (BOOL)canBecomeKeyWindow { return YES; }
- (BOOL)canBecomeMainWindow { return YES; }
- (NSRect)constrainFrameRect:(NSRect)r toScreen:(NSScreen *)s { return r; }
/* (a click that brings it forward chooses too: there is no frame to click on first) */
- (void)sendEvent:(NSEvent *)e
{
    if (e.type == NSEventTypeLeftMouseDown && !self.isKeyWindow)
        [self makeKeyWindow];
    [super sendEvent:e];
}
- (void)performClose:(id)sender { NSBeep(); }
@end

/* A window's upper edge says that it's the active one; so does the desktop's. */
@interface DesktopView : NSView
@end

@implementation DesktopView
- (void)viewDidMoveToWindow
{
    [NSNotificationCenter.defaultCenter removeObserver:self];
    for (NSNotificationName n in @[ NSWindowDidBecomeKeyNotification, NSWindowDidResignKeyNotification ])
        if (self.window)
            [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(keyChanged:) name:n object:self.window];
}
- (void)keyChanged:(NSNotification *)n
{
    self.needsDisplay = YES;
    for (NSView *v in self.subviews)
        v.needsDisplay = YES;
}
- (void)drawRect:(NSRect)dirty
{
    if (!self.window.isKeyWindow)
        return;
    [NSColor.controlAccentColor setFill];
    NSRectFill(NSMakeRect(0, NSMaxY(self.bounds) - 2, NSWidth(self.bounds), 2));
}
@end

NSWindow *
desktop_window(void)
{
    NSRect r = NSScreen.mainScreen.visibleFrame;
    NSWindow *w = [[DesktopWindow alloc] initWithContentRect:r styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO];
    w.level = CGWindowLevelForKey(kCGDesktopIconWindowLevelKey);
    w.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces | NSWindowCollectionBehaviorStationary | NSWindowCollectionBehaviorIgnoresCycle |
                           NSWindowCollectionBehaviorFullScreenNone;
    w.opaque = NO;
    w.backgroundColor = NSColor.clearColor;
    w.hasShadow = NO;
    w.excludedFromWindowsMenu = YES;
    w.tabbingMode = NSWindowTabbingModeDisallowed;
    w.hidesOnDeactivate = NO;
    w.canHide = NO;
    w.animationBehavior = NSWindowAnimationBehaviorNone;
    DesktopView *v = [[DesktopView alloc] initWithFrame:NSMakeRect(0, 0, NSWidth(r), NSHeight(r))];
    w.contentView = v;
    return w;
}

#pragma mark - Where things stand

@implementation DesktopLayout {
    NSMutableDictionary<NSString *, NSArray<NSNumber *> *> *_kept; /* column from the right, row from the top */
    NSMutableArray<NSArray<NSNumber *> *> *_cells;                 /* by index, as shown now */
}

- (instancetype)init
{
    if ((self = [super init])) {
        _kept = [NSMutableDictionary dictionary];
        NSDictionary *d = [NSUserDefaults.standardUserDefaults dictionaryForKey:@"DesktopPlaces"];
        for (NSString *name in d) {
            NSArray *c = d[name];
            if ([c isKindOfClass:NSArray.class] && c.count == 2 && [c[0] isKindOfClass:NSNumber.class] && [c[1] isKindOfClass:NSNumber.class] &&
                [c[0] integerValue] >= 0 && [c[1] integerValue] >= 0)
                _kept[name] = @[ @([c[0] integerValue]), @([c[1] integerValue]) ];
        }
        _cells = [NSMutableArray array];
        _names = @[];
    }
    return self;
}

- (void)keep
{
    if (_kept.count > 1000) /* (those that are gone keep theirs, in case they come back; but not for ever) */
        [_kept removeObjectsForKeys:[_kept.allKeys filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"NOT SELF IN %@", _names]]];
    [NSUserDefaults.standardUserDefaults setObject:_kept forKey:@"DesktopPlaces"];
}

- (NSInteger)rows { return MAX(1, (NSInteger)((NSHeight(self.collectionView.bounds) - 8) / CELL)); }
- (NSInteger)columns { return MAX(1, (NSInteger)((NSWidth(self.collectionView.bounds) - 8) / CELL)); }

- (void)setNames:(NSArray<NSString *> *)names
{
    _names = [names copy];
    [self invalidateLayout];
}

- (void)prepareLayout
{
    [super prepareLayout];
    NSInteger rows = self.rows, columns = self.columns;
    NSMutableSet *taken = [NSMutableSet set];
    NSMutableArray *cells = [NSMutableArray array];
    for (NSString *n in _names) {
        NSArray<NSNumber *> *c = _kept[n];
        if (c && (c[0].integerValue >= columns || c[1].integerValue >= rows || [taken containsObject:c]))
            c = nil; /* (it doesn't fit just now) */
        if (c)
            [taken addObject:c];
        [cells addObject:c ?: (id)NSNull.null];
    }
    BOOL new = NO;
    NSInteger next = 0;
    for (NSUInteger i = 0; i < _names.count; i++) {
        if (cells[i] != NSNull.null)
            continue;
        NSArray *c;
        do {
            c = @[ @(next / rows), @(next % rows) ];
            next++;
        } while ([taken containsObject:c]);
        [taken addObject:c];
        cells[i] = c;
        if (!_kept[_names[i]]) {
            _kept[_names[i]] = c;
            new = YES;
        }
    }
    _cells = cells;
    if (new)
        [self keep];
}

- (NSSize)collectionViewContentSize { return self.collectionView.bounds.size; }
- (BOOL)shouldInvalidateLayoutForBoundsChange:(NSRect)r { return YES; }

- (NSCollectionViewLayoutAttributes *)layoutAttributesForItemAtIndexPath:(NSIndexPath *)p
{
    if (p.item >= (NSInteger)_cells.count)
        return nil;
    NSCollectionViewLayoutAttributes *a = [NSCollectionViewLayoutAttributes layoutAttributesForItemWithIndexPath:p];
    NSArray<NSNumber *> *c = _cells[(NSUInteger)p.item];
    a.frame = NSMakeRect(NSWidth(self.collectionView.bounds) - 4 - CELL * (c[0].doubleValue + 1), 6 + CELL * c[1].doubleValue, ITEM, ITEM);
    return a;
}

- (NSArray *)layoutAttributesForElementsInRect:(NSRect)r
{
    NSMutableArray *all = [NSMutableArray array];
    for (NSUInteger i = 0; i < _cells.count; i++) {
        NSCollectionViewLayoutAttributes *a = [self layoutAttributesForItemAtIndexPath:[NSIndexPath indexPathForItem:(NSInteger)i inSection:0]];
        if (NSIntersectsRect(a.frame, r))
            [all addObject:a];
    }
    return all;
}

/* The items dragged go as far as the one that was taken hold of; where something is already, the next free cell. */
- (void)move:(NSIndexSet *)items held:(NSInteger)held to:(NSPoint)p
{
    if (!items.count || items.lastIndex >= _cells.count)
        return;
    if (held < 0 || ![items containsIndex:(NSUInteger)held])
        held = (NSInteger)items.firstIndex;
    NSInteger rows = self.rows, columns = self.columns;
    NSInteger column = (NSInteger)floor((NSWidth(self.collectionView.bounds) - 4 - p.x) / CELL), row = (NSInteger)floor((p.y - 6) / CELL);
    NSInteger right = column - _cells[(NSUInteger)held][0].integerValue, down = row - _cells[(NSUInteger)held][1].integerValue;
    NSMutableSet *taken = [NSMutableSet set];
    [_cells enumerateObjectsUsingBlock:^(NSArray *c, NSUInteger i, BOOL *stop) {
        if (![items containsIndex:i])
            [taken addObject:c];
    }];
    [items enumerateIndexesUsingBlock:^(NSUInteger i, BOOL *stop) {
        NSInteger x = MIN(MAX(self->_cells[i][0].integerValue + right, 0), columns - 1), y = MIN(MAX(self->_cells[i][1].integerValue + down, 0), rows - 1);
        NSArray *c = @[ @(x), @(y) ];
        for (NSInteger n = x * rows + y, tries = 0; [taken containsObject:c] && tries < rows * columns; tries++) {
            n = (n + 1) % (rows * columns);
            c = @[ @(n / rows), @(n % rows) ];
        }
        [taken addObject:c];
        self->_kept[self->_names[i]] = c;
    }];
    [self keep];
    [self invalidateLayout];
}

- (void)renamed:(NSString *)from to:(NSString *)to
{
    NSArray *c = _kept[from];
    if (!c)
        return;
    [_kept removeObjectForKey:from];
    _kept[to] = c;
    [self keep];
}

- (void)arrange
{
    [_kept removeAllObjects];
    [self keep];
    [self invalidateLayout];
}

@end
