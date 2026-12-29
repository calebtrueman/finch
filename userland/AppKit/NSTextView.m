/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * NSTextView: editing and showing an NSTextStorage laid out in an
 * NSTextContainer by UIFoundation's TextKit 2 (an NSTextLayoutManager over an
 * NSTextContentStorage) or TextKit 1 (an NSLayoutManager).
 *
 * TextKit, as on macOS 26: -initWithFrame:, nibs, archives and the field
 * editor use TextKit 2; +textViewUsingTextLayoutManager:NO and
 * -initWithFrame:textContainer: with a TextKit 1 container use TextKit 1.
 * Asking a TextKit 2 view (or its container) for its layoutManager switches
 * it to TextKit 1 for good: NSTextViewWillSwitchToNSLayoutManagerNotification,
 * a new NSLayoutManager over the same text storage and container (the text
 * layout manager and content storage go), then
 * NSTextViewDidSwitchToNSLayoutManagerNotification. Both systems share one
 * layout (an NSTextLayoutManager answers TextKit 1's geometry questions
 * through its layout engine, which the view keeps in _lm), so a view lays
 * out, edits and moves alike either way; a TextKit 2 view draws its text
 * through its layout fragments, laid out by its viewport controller.
 *
 * Behaviour is as measured against macOS 26.4's AppKit:
 * - Editing goes -shouldChangeTextInRange:replacementString: (which begins
 *   editing: textShouldBeginEditing:, NSTextDidBeginEditingNotification),
 *   the change, the new selection, then -didChangeText
 *   (NSTextDidChangeNotification). A text view that isn't its window's
 *   first responder ends editing again right after each change.
 * - The selection: setting it asks the delegate, updates the typing
 *   attributes when it moves, and posts NSTextViewDidChangeSelection-
 *   Notification with the old range; while still selecting (a drag) none of
 *   that happens until the end.
 * - Movement: vertical moves keep a goal x; a caret at the end of a wrapped
 *   line belongs to that line (upstream affinity). Extending a selection
 *   moves one end: the end it last moved, else the end in the direction of
 *   travel; word and paragraph moves stop at the anchor rather than cross
 *   it; moves to a line, paragraph or document boundary extend the start
 *   (beginning moves) or the end (end moves).
 * - Kills (the delete-to-... actions) gather consecutive deletions into the
 *   kill buffer that -yank: inserts.
 * - Undo restores the replaced text and selects it; redo puts the caret
 *   after the text it puts back. Typing coalesces while editing goes on.
 * - The field editor ends editing on Return, Tab and Backtab with the
 *   matching NSTextMovement.
 *
 * Also here: -[NSWindow fieldEditor:forObject:] and -endEditingFor:, and
 * NSTextViewSharedData, which nibs archive a text view's settings in.
 */
#import "AppKit_Finch.h"
#import "FinchPointer.h"
#import "FinchToolTips.h"

@interface FinchSecureTextView : NSTextView /* NSSecureTextField.m */
@end
#import "NSView_Finch.h"
#import <objc/runtime.h>

extern const char FinchTextFinderKey;   /* NSTextFinder.m */

@interface NSTextViewSharedData : NSObject <NSCoding>
@end

@interface NSTextView (FinchRulerFonts)
- (void)_finchConvertFonts:(NSFont * (^)(NSFont *font))convert;  /* NSTextViewMore.m */
@end

@implementation NSTextViewSharedData {
@public
    uint32_t _flags, _moreFlags;
    NSColor *_background, *_insertion;
    NSDictionary *_selected, *_marked, *_link;
    NSParagraphStyle *_paragraphStyle;
}

- (instancetype)initWithCoder:(NSCoder *)coder
{
    if ((self = [super init])) {
        _flags = (uint32_t)[coder decodeIntForKey:@"NSFlags"];
        _moreFlags = (uint32_t)[coder decodeIntForKey:@"NSMoreFlags"];
        _background = [[coder decodeObjectForKey:@"NSBackgroundColor"] retain];
        _insertion = [[coder decodeObjectForKey:@"NSInsertionColor"] retain];
        _selected = [[coder decodeObjectForKey:@"NSSelectedAttributes"] retain];
        /* NSMarkedAttributes and NSLinkAttributes (which holds an NSCursor) are left to the defaults. */
        _paragraphStyle = [[coder decodeObjectForKey:@"NSDefaultParagraphStyle"] retain];
    }
    return self;
}

- (void)encodeWithCoder:(NSCoder *)coder
{
    [coder encodeInt:(int)_flags forKey:@"NSFlags"];
    [coder encodeInt:(int)_moreFlags forKey:@"NSMoreFlags"];
    if (_background)
        [coder encodeObject:_background forKey:@"NSBackgroundColor"];
    if (_insertion)
        [coder encodeObject:_insertion forKey:@"NSInsertionColor"];
    if (_selected)
        [coder encodeObject:_selected forKey:@"NSSelectedAttributes"];
    if (_marked)
        [coder encodeObject:_marked forKey:@"NSMarkedAttributes"];
    if (_link)
        [coder encodeObject:_link forKey:@"NSLinkAttributes"];
    if (_paragraphStyle)
        [coder encodeObject:_paragraphStyle forKey:@"NSDefaultParagraphStyle"];
}

- (void)dealloc
{
    [_background release];
    [_insertion release];
    [_selected release];
    [_marked release];
    [_link release];
    [_paragraphStyle release];
    [super dealloc];
}

@end

/* NSTextViewSharedData's NSFlags, as ibtool writes them. */
enum {
    TF_SELECTABLE = 1 << 0,
    TF_EDITABLE = 1 << 1,
    TF_RICH = 1 << 2,
    TF_IMPORTS_GRAPHICS = 1 << 3,
    TF_FIELD_EDITOR = 1 << 4,
    TF_RULER_VISIBLE = 1 << 5,
    TF_USES_RULER = 1 << 6,
    TF_CONTINUOUS_SPELLING = 1 << 7,
    TF_DRAWS_BACKGROUND = 1 << 8,
    TF_SMART_INSERT = 1 << 9,
    TF_ALLOWS_UNDO = 1 << 10,
    TF_USES_FONT_PANEL = 1 << 11,
    TF_USES_FIND_PANEL = 1 << 13,
    TF_DOCUMENT_BACKGROUND = 1 << 14,
    TF_GRAMMAR = 1 << 15,
    TF_IMAGE_EDITING = 1 << 16,
    TF_QUOTES = 1 << 17,
    TF_LINKS = 1 << 18,
    TF_DATA_DETECTION = 3 << 22,
    TF_DASHES = 1 << 24,
    TF_REPLACEMENT = 1 << 25,
    TF_SPELLING_CORRECTION = 1 << 26,
    TF_INCREMENTAL_SEARCH = 1 << 30,
    TF_INSPECTOR_BAR = 1u << 31,
};

/* NSTVFlags */
enum { TV_HORIZONTALLY_RESIZABLE = 1 << 0, TV_VERTICALLY_RESIZABLE = 1 << 1 };

/* An undoable replacement: the text now in `range` was `old`. */
@interface FinchTextUndo : NSObject {
@public
    NSRange _range;
    NSAttributedString *_old;
    BOOL _redo;  /* putting back what an undo took out: the caret goes after it */
}
@end

@implementation FinchTextUndo
- (void)dealloc
{
    [_old release];
    [super dealloc];
}
@end

/* Paragraphs and composed characters, by hand. */
static BOOL
is_paragraph_separator(unichar c)
{
    return c == '\n' || c == '\r' || c == 0x2029;
}

/* The paragraph (with its separator) holding a range. */
static NSRange
paragraph_range(NSString *s, NSRange r)
{
    NSUInteger n = [s length];
    NSUInteger a = MIN(r.location, n);
    while (a > 0 && !is_paragraph_separator([s characterAtIndex:a - 1]))
        a--;
    NSUInteger b = r.length ? NSMaxRange(r) - 1 : r.location;
    b = MIN(b, n);
    while (b < n && !is_paragraph_separator([s characterAtIndex:b]))
        b++;
    if (b < n) {
        if ([s characterAtIndex:b] == '\r' && b + 1 < n && [s characterAtIndex:b + 1] == '\n')
            b++;
        b++;
    }
    return NSMakeRange(a, b - a);
}

/* The end of i's paragraph, before its separator. */
static NSUInteger
paragraph_contents_end(NSString *s, NSUInteger i)
{
    NSUInteger n = [s length];
    i = MIN(i, n);
    while (i < n && !is_paragraph_separator([s characterAtIndex:i]))
        i++;
    return i;
}

/* A user-perceived character: a surrogate pair, and any combining marks after it. */
static NSRange
composed_range(NSString *s, NSUInteger i)
{
    NSUInteger n = [s length];
    if (i >= n)
        return NSMakeRange(n, 0);
    NSUInteger a = i;
    while (a > 0 && (CFStringIsSurrogateLowCharacter([s characterAtIndex:a]) ||
                     [[NSCharacterSet nonBaseCharacterSet] characterIsMember:[s characterAtIndex:a]]))
        a--;
    NSUInteger b = a + 1;
    if (b < n && CFStringIsSurrogateHighCharacter([s characterAtIndex:a]) && CFStringIsSurrogateLowCharacter([s characterAtIndex:b]))
        b++;
    while (b < n && [[NSCharacterSet nonBaseCharacterSet] characterIsMember:[s characterAtIndex:b]])
        b++;
    return NSMakeRange(a, b - a);
}

/* The kill ring (NSKillRing.m), and which view last added to it. */
extern void _NSNewKillRingSequence(void);
extern void _NSAppendToKillRing(NSString *text);
extern void _NSPrependToKillRing(NSString *text);
extern void _NSResetKillRingOperationFlag(void);
extern NSString *_NSYankFromKillRing(void);
static id kill_view;
static NSUInteger kill_generation;

enum { SIDE_UNKNOWN, SIDE_START, SIDE_END };

@interface NSTextView ()
- (void)_finchTextStorageEdited:(NSTextStorageEditActions)mask range:(NSRange)range changeInLength:(NSInteger)delta;
- (void)_finchSwitchToTextKit1;
@end

/* UIFoundation's TextKit 2 layout engine (UIFTextKit2.h). */
@interface NSTextLayoutManager (FinchLayoutEngine)
- (NSLayoutManager *)_uifLayoutEngine;
@end

@interface NSTextView (FinchViewport) <NSTextViewportLayoutControllerDelegate>
@end

@implementation NSTextView {
    NSTextStorage *_storage;
    NSLayoutManager *_lm; /* TextKit 1's, or (TextKit 2) the text layout manager's layout engine */
    NSTextContainer *_container;
    NSTextLayoutManager *_tlm;  /* TextKit 2 */
    NSTextContentStorage *_tcs; /* TextKit 2 */
    id _delegate; /* not retained */
    NSRange _sel, _selBeforeDrag, _marked, _dragUnit;
    NSSelectionAffinity _affinity;
    NSSelectionGranularity _granularity;
    int _movingSide;
    CGFloat _goalX;
    NSDictionary *_typing;
    NSColor *_background, *_insertionColor;
    NSDictionary *_selectedAttributes, *_markedAttributes, *_linkAttributes;
    NSParagraphStyle *_defaultParagraphStyle;
    NSSize _minSize, _maxSize, _inset;
    NSTimer *_blink;
    FinchTextUndo *_typingUndo;
    NSUInteger _generation; /* bumped by every change of text or selection */
    NSUInteger _mark;
    struct {
        unsigned editable : 1, selectable : 1, rich : 1, imports : 1, fieldEditor : 1, ending : 1, drawsBackground : 1;
        unsigned allowsUndo : 1, usesFontPanel : 1, usesRuler : 1, rulerVisible : 1, hResizable : 1, vResizable : 1;
        unsigned smartInsert : 1, continuousSpelling : 1, grammar : 1, quotes : 1, dashes : 1, links : 1, data : 1;
        unsigned replacement : 1, spellingCorrection : 1, completion : 1, findBar : 1, incremental : 1;
        unsigned documentBackground : 1, imageEditing : 1, inspectorBar : 1, findPanel : 1;
        unsigned editing : 1, caretOn : 1, noLinkTips : 1, stillSelecting : 1, hasGoal : 1, selfEdit : 1, dragging : 1;
        unsigned smartCopyPaste : 1, writingTools : 1;
    } _t;
}

#pragma mark - Creating

static NSDictionary *
default_typing_attributes(void)
{
    return @{
        NSFontAttributeName : [NSFont fontWithName:@"Helvetica" size:12] ?: [NSFont userFontOfSize:12],
        NSForegroundColorAttributeName : [NSColor textColor]
    };
}

static void
tv_defaults(NSTextView *self)
{
    self->_t.editable = self->_t.selectable = self->_t.rich = YES;
    self->_t.drawsBackground = self->_t.usesFontPanel = self->_t.usesRuler = self->_t.smartInsert = YES;
    self->_t.completion = self->_t.smartCopyPaste = YES;
    /* As Apple's: the user's Text Input choices (smart quotes and dashes, spelling
       correction, grammar), on unless turned off; text replacement on. */
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    BOOL (^pref)(NSString *) = ^BOOL(NSString *key) {
        id v = [ud objectForKey:key];
        return v ? [v boolValue] : YES;
    };
    self->_t.quotes = pref(@"NSAutomaticQuoteSubstitutionEnabled");
    self->_t.dashes = pref(@"NSAutomaticDashSubstitutionEnabled");
    self->_t.spellingCorrection = pref(@"NSAutomaticSpellingCorrectionEnabled");
    self->_t.grammar = pref(@"NSGrammarCheckingEnabled");
    self->_t.replacement = YES;
    [self updateDragTypeRegistration];
    self->_goalX = 0;
    self->_mark = NSNotFound;
    self->_marked = NSMakeRange(NSNotFound, 0);
    if (!self->_typing)
        self->_typing = [default_typing_attributes() retain];
}

#define SWAP_RETAINED(field, value) \
    do {                              \
        id _v = [(id)(value) retain]; \
        [field release];              \
        field = _v;                   \
    } while (0)

/* Take a text container and the text system it is part of: its NSTextLayoutManager
 * and content storage (TextKit 2) or its NSLayoutManager (TextKit 1), and the text storage. */
static void
adopt(NSTextView *self, NSTextContainer *container)
{
    [container retain];
    [self->_container setTextView:nil];
    [self->_container release];
    self->_container = container;
    [container setTextView:self];
    NSTextLayoutManager *tlm = [container textLayoutManager];
    if (self->_tlm.textViewportLayoutController.delegate == (id)self && self->_tlm != tlm)
        self->_tlm.textViewportLayoutController.delegate = nil;
    if (tlm) {
        NSTextContentManager *tcm = tlm.textContentManager;
        NSTextContentStorage *tcs = [tcm isKindOfClass:[NSTextContentStorage class]] ? (NSTextContentStorage *)tcm : nil;
        SWAP_RETAINED(self->_tlm, tlm);
        SWAP_RETAINED(self->_tcs, tcs);
        SWAP_RETAINED(self->_lm, [tlm _uifLayoutEngine]);
        SWAP_RETAINED(self->_storage, tcs.textStorage);
        tlm.textViewportLayoutController.delegate = self;
    } else {
        NSLayoutManager *lm = [container layoutManager];
        SWAP_RETAINED(self->_tlm, nil);
        SWAP_RETAINED(self->_tcs, nil);
        SWAP_RETAINED(self->_lm, lm);
        SWAP_RETAINED(self->_storage, [lm textStorage]);
    }
}

/* A TextKit 2 network: a content storage (returned retained: the view that
 * adopts the container keeps it), its text layout manager, and a container. */
static NSTextContainer *
new_text_kit_2_container(NSSize size, NSTextContentStorage **storage)
{
    NSTextContentStorage *tcs = [[NSTextContentStorage alloc] init];
    NSTextLayoutManager *tlm = [[NSTextLayoutManager alloc] init];
    [tcs addTextLayoutManager:tlm];
    NSTextContainer *tc = [[NSTextContainer alloc] initWithSize:size];
    [tlm setTextContainer:tc];
    [tlm release];
    *storage = tcs;
    return tc;
}

- (instancetype)initWithFrame:(NSRect)frame textContainer:(NSTextContainer *)container
{
    if ((self = [super initWithFrame:frame])) {
        tv_defaults(self);
        _minSize = frame.size;
        _maxSize = frame.size;
        adopt(self, container);
    }
    return self;
}

- (instancetype)_finchInitWithFrame:(NSRect)frame textKit2:(BOOL)textKit2
{
    NSTextContainer *tc;
    NSTextStorage *ts = nil;
    NSLayoutManager *lm = nil;
    NSTextContentStorage *tcs = nil;
    if (textKit2) {
        tc = new_text_kit_2_container(NSMakeSize(frame.size.width, 10000000), &tcs);
    } else {
        ts = [[NSTextStorage alloc] init];
        lm = [[NSLayoutManager alloc] init];
        [ts addLayoutManager:lm];
        tc = [[NSTextContainer alloc] initWithSize:NSMakeSize(frame.size.width, 10000000)];
        [lm addTextContainer:tc];
    }
    [tc setWidthTracksTextView:YES];
    self = [self initWithFrame:frame textContainer:tc];
    if (self) {
        _t.vResizable = YES;
        _maxSize = NSMakeSize(frame.size.width, 10000000);
    }
    [tc release];
    [tcs release];
    [lm release];
    [ts release];
    return self;
}

- (instancetype)initWithFrame:(NSRect)frame { return [self _finchInitWithFrame:frame textKit2:YES]; }

- (instancetype)initUsingTextLayoutManager:(BOOL)usingTextLayoutManager
{
    return [self _finchInitWithFrame:NSZeroRect textKit2:usingTextLayoutManager];
}

+ (instancetype)textViewUsingTextLayoutManager:(BOOL)usingTextLayoutManager
{
    return [[[self alloc] initUsingTextLayoutManager:usingTextLayoutManager] autorelease];
}

/* A text view in a scroll view, as Apple's: no frame yet, a vertical scroller,
 * the view tracking the scroll view's width. */
+ (NSScrollView *)_finchScrollableTextView:(BOOL)rich
{
    NSScrollView *sv = [[[NSScrollView alloc] initWithFrame:NSZeroRect] autorelease];
    [sv setHasVerticalScroller:YES];
    [sv setBorderType:NSNoBorder];
    NSSize size = [sv contentSize];
    NSTextView *tv = [[self alloc] initWithFrame:NSMakeRect(0, 0, size.width, size.height)];
    [tv setMinSize:NSMakeSize(0, size.height)];
    [tv setVerticallyResizable:YES];
    [tv setHorizontallyResizable:NO];
    [tv setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
    [[tv textContainer] setWidthTracksTextView:YES];
    if (!rich)
        [tv setRichText:NO];
    [sv setDocumentView:tv];
    [tv release];
    return sv;
}

+ (NSScrollView *)scrollableTextView { return [self _finchScrollableTextView:YES]; }
+ (NSScrollView *)scrollableDocumentContentTextView { return [self _finchScrollableTextView:YES]; }
+ (NSScrollView *)scrollablePlainDocumentContentTextView { return [self _finchScrollableTextView:NO]; }

- (void)dealloc
{
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    if (_delegate)
        [self setDelegate:nil];
    [_blink invalidate];
    [_blink release];
    if (kill_view == self)
        kill_view = nil;
    if (_tlm.textViewportLayoutController.delegate == (id)self)
        _tlm.textViewportLayoutController.delegate = nil;
    [_container setTextView:nil];
    [_container release];
    [_tlm release];
    [_tcs release];
    [_lm release];
    [_storage release];
    [_typing release];
    [_background release];
    [_insertionColor release];
    [_selectedAttributes release];
    [_markedAttributes release];
    [_linkAttributes release];
    [_defaultParagraphStyle release];
    [_typingUndo release];
    [super dealloc];
}

#pragma mark - The text system

static BOOL
has_text_blocks(NSTextStorage *storage)
{
    __block BOOL found = NO;
    [storage enumerateAttribute:NSParagraphStyleAttributeName inRange:NSMakeRange(0, [storage length]) options:0
                     usingBlock:^(NSParagraphStyle *ps, NSRange r, BOOL *stop) {
                       if ([[ps textBlocks] count])
                           found = *stop = YES;
                     }];
    return found;
}

- (NSTextContainer *)textContainer { return _container; }
- (void)setTextContainer:(NSTextContainer *)container { adopt(self, container); }
- (void)replaceTextContainer:(NSTextContainer *)container
{
    if (_tlm) {
        NSTextLayoutManager *tlm = [[_tlm retain] autorelease];
        [tlm setTextContainer:container];
    } else {
        [_container replaceLayoutManager:[container layoutManager] ?: _lm];
    }
    adopt(self, container);
}

- (NSLayoutManager *)layoutManager
{
    if (_tlm)
        [self _finchSwitchToTextKit1];
    return _lm;
}

- (NSTextStorage *)textStorage { return _storage; }

/* (TextKit 1) the layout manager has another text storage */
- (void)_finchTextStorageDidChange
{
    if (_tlm || !_lm || !_lm.textStorage || _lm.textStorage == _storage)
        return;
    SWAP_RETAINED(self->_storage, _lm.textStorage);
    NSUInteger n = _storage.length;
    NSRange sel = self.selectedRange;
    if (NSMaxRange(sel) > n)
        [self setSelectedRange:NSMakeRange(n, 0)];
    [self sizeToFit];
    [self setNeedsDisplay:YES];
}
- (NSTextLayoutManager *)textLayoutManager { return _tlm; }
- (NSTextContentStorage *)textContentStorage { return _tcs; }

/* TextKit 1 from here on: an NSLayoutManager over the same text storage and container. */
- (void)_finchSwitchToTextKit1
{
    if (!_tlm)
        return;
    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    [nc postNotificationName:NSTextViewWillSwitchToNSLayoutManagerNotification object:self];
    NSTextLayoutManager *tlm = [_tlm autorelease];
    NSTextContentStorage *tcs = [_tcs autorelease];
    _tlm = nil;
    _tcs = nil;
    if (tlm.textViewportLayoutController.delegate == (id)self)
        tlm.textViewportLayoutController.delegate = nil;
    [tlm setTextContainer:nil];
    [tcs removeTextLayoutManager:tlm];
    if (_storage.textStorageObserver == (id)tcs)
        _storage.textStorageObserver = nil;
    NSLayoutManager *lm = [[NSLayoutManager alloc] init];
    [_storage addLayoutManager:lm];
    [lm addTextContainer:_container];
    [_lm release];
    _lm = lm;
    [self setNeedsDisplay:YES];
    [nc postNotificationName:NSTextViewDidSwitchToNSLayoutManagerNotification object:self];
}

- (NSSize)textContainerInset { return _inset; }
- (void)setTextContainerInset:(NSSize)inset
{
    _inset = inset;
    [self setConstrainedFrameSize:[self frame].size];
    [self setNeedsDisplay:YES];
}
- (NSPoint)textContainerOrigin { return NSMakePoint(_inset.width, _inset.height); }
- (void)invalidateTextContainerOrigin {}

- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return _t.drawsBackground && [[self backgroundColor] alphaComponent] >= 1; }

#pragma mark - Settings

- (id<NSTextViewDelegate>)delegate { return _delegate; }

static void
observe(NSNotificationCenter *nc, id d, SEL sel, NSString *name, id object)
{
    if ([d respondsToSelector:sel])
        [nc addObserver:d selector:sel name:name object:object];
}

- (void)setDelegate:(id<NSTextViewDelegate>)delegate
{
    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    if (_delegate) {
        [nc removeObserver:_delegate name:NSTextDidBeginEditingNotification object:self];
        [nc removeObserver:_delegate name:NSTextDidEndEditingNotification object:self];
        [nc removeObserver:_delegate name:NSTextDidChangeNotification object:self];
        [nc removeObserver:_delegate name:NSTextViewDidChangeSelectionNotification object:self];
        [nc removeObserver:_delegate name:NSTextViewDidChangeTypingAttributesNotification object:self];
    }
    _delegate = delegate;
    if (delegate) {
        observe(nc, delegate, @selector(textDidBeginEditing:), NSTextDidBeginEditingNotification, self);
        observe(nc, delegate, @selector(textDidEndEditing:), NSTextDidEndEditingNotification, self);
        observe(nc, delegate, @selector(textDidChange:), NSTextDidChangeNotification, self);
        observe(nc, delegate, @selector(textViewDidChangeSelection:), NSTextViewDidChangeSelectionNotification, self);
        observe(nc, delegate, @selector(textViewDidChangeTypingAttributes:),
                NSTextViewDidChangeTypingAttributesNotification, self);
    }
}

#define FLAG(get, set, field)                 \
    -(BOOL)get { return _t.field; }           \
    -(void)set:(BOOL)flag { _t.field = flag; }

FLAG(importsGraphics, setImportsGraphics, imports)
FLAG(allowsUndo, setAllowsUndo, allowsUndo)
FLAG(usesFontPanel, setUsesFontPanel, usesFontPanel)
FLAG(usesRuler, setUsesRuler, usesRuler)
FLAG(smartInsertDeleteEnabled, setSmartInsertDeleteEnabled, smartInsert)
FLAG(isContinuousSpellCheckingEnabled, setContinuousSpellCheckingEnabled, continuousSpelling)
FLAG(isGrammarCheckingEnabled, setGrammarCheckingEnabled, grammar)
FLAG(isAutomaticQuoteSubstitutionEnabled, setAutomaticQuoteSubstitutionEnabled, quotes)
FLAG(isAutomaticDashSubstitutionEnabled, setAutomaticDashSubstitutionEnabled, dashes)
FLAG(isAutomaticLinkDetectionEnabled, setAutomaticLinkDetectionEnabled, links)
FLAG(isAutomaticDataDetectionEnabled, setAutomaticDataDetectionEnabled, data)
FLAG(isAutomaticTextReplacementEnabled, setAutomaticTextReplacementEnabled, replacement)
FLAG(isAutomaticSpellingCorrectionEnabled, setAutomaticSpellingCorrectionEnabled, spellingCorrection)
FLAG(isAutomaticTextCompletionEnabled, setAutomaticTextCompletionEnabled, completion)
FLAG(usesFindBar, setUsesFindBar, findBar)
FLAG(usesFindPanel, setUsesFindPanel, findPanel)
FLAG(isIncrementalSearchingEnabled, setIncrementalSearchingEnabled, incremental)
FLAG(allowsDocumentBackgroundColorChange, setAllowsDocumentBackgroundColorChange, documentBackground)
FLAG(allowsImageEditing, setAllowsImageEditing, imageEditing)
FLAG(usesInspectorBar, setUsesInspectorBar, inspectorBar)
FLAG(smartCopyPasteEnabled, setSmartCopyPasteEnabled, smartCopyPaste)
#undef FLAG

- (BOOL)isEditable { return _t.editable; }
- (void)setEditable:(BOOL)flag
{
    _t.editable = flag;
    if (flag)
        _t.selectable = YES;
    [self updateDragTypeRegistration];
    [self setNeedsDisplay:YES];
}
- (BOOL)isSelectable { return _t.selectable; }
- (void)setSelectable:(BOOL)flag
{
    _t.selectable = flag;
    if (!flag)
        _t.editable = NO;
    [self setNeedsDisplay:YES];
}
- (BOOL)isRichText { return _t.rich; }
- (void)setRichText:(BOOL)flag
{
    _t.rich = flag;
    if (!flag)
        _t.imports = NO;
}
- (BOOL)isFieldEditor { return _t.fieldEditor; }
- (void)setFieldEditor:(BOOL)flag { _t.fieldEditor = flag; }
- (BOOL)drawsBackground { return _t.drawsBackground; }
- (void)setDrawsBackground:(BOOL)flag
{
    _t.drawsBackground = flag;
    [self setNeedsDisplay:YES];
}
- (NSColor *)backgroundColor { return _background ?: [NSColor textBackgroundColor]; }
- (void)setBackgroundColor:(NSColor *)color
{
    [_background autorelease];
    _background = [color retain];
    [self setNeedsDisplay:YES];
}
- (NSColor *)insertionPointColor { return _insertionColor ?: [NSColor textInsertionPointColor]; }
- (void)setInsertionPointColor:(NSColor *)color
{
    [_insertionColor autorelease];
    _insertionColor = [color retain];
}
- (NSDictionary *)selectedTextAttributes
{
    return _selectedAttributes ?: @{NSBackgroundColorAttributeName : [NSColor selectedTextBackgroundColor]};
}
- (void)setSelectedTextAttributes:(NSDictionary *)attrs
{
    [_selectedAttributes autorelease];
    _selectedAttributes = [attrs copy];
}
- (NSDictionary *)markedTextAttributes
{
    return _markedAttributes ?: @{NSUnderlineStyleAttributeName : @(NSUnderlineStyleSingle)};
}
- (void)setMarkedTextAttributes:(NSDictionary *)attrs
{
    [_markedAttributes autorelease];
    _markedAttributes = [attrs copy];
}
- (NSDictionary *)linkTextAttributes { return _linkAttributes; }
- (void)setLinkTextAttributes:(NSDictionary *)attrs
{
    [_linkAttributes autorelease];
    _linkAttributes = [attrs copy];
}
- (NSParagraphStyle *)defaultParagraphStyle { return _defaultParagraphStyle; }
- (void)setDefaultParagraphStyle:(NSParagraphStyle *)style
{
    [_defaultParagraphStyle autorelease];
    _defaultParagraphStyle = [style copy];
}
- (BOOL)isCoalescingUndo { return _typingUndo != nil; }
- (void)breakUndoCoalescing
{
    [_typingUndo release];
    _typingUndo = nil;
}
/* (the whole text's: the first paragraph's direction, set on every paragraph) */
- (NSWritingDirection)baseWritingDirection
{
    NSParagraphStyle *ps = [_storage length] ? [_storage attribute:NSParagraphStyleAttributeName atIndex:0 effectiveRange:NULL]
                                             : _typing[NSParagraphStyleAttributeName];
    return ps ? [ps baseWritingDirection] : NSWritingDirectionNatural;
}
- (void)setBaseWritingDirection:(NSWritingDirection)direction
{
    [self setBaseWritingDirection:direction range:NSMakeRange(0, [_storage length])];
}
- (BOOL)displaysLinkToolTips { return !_t.noLinkTips; }
- (void)setDisplaysLinkToolTips:(BOOL)flag { _t.noLinkTips = !flag; }
- (BOOL)acceptsGlyphInfo { return NO; }
- (void)setAcceptsGlyphInfo:(BOOL)flag {}
- (NSTextCheckingTypes)enabledTextCheckingTypes { return 0; }
- (void)setEnabledTextCheckingTypes:(NSTextCheckingTypes)types {}
- (NSInteger)spellCheckerDocumentTag { return 0; }
- (BOOL)allowsCharacterPickerTouchBarItem { return YES; }
- (void)setAllowsCharacterPickerTouchBarItem:(BOOL)flag {}
- (NSWritingToolsBehavior)writingToolsBehavior { return NSWritingToolsBehaviorNone; }
- (void)setWritingToolsBehavior:(NSWritingToolsBehavior)behavior {}
- (BOOL)isWritingToolsActive { return NO; }
- (NSTextFinder *)textFinder { return nil; }
- (NSArray<NSString *> *)allowedInputSourceLocales { return nil; }
- (void)setAllowedInputSourceLocales:(NSArray<NSString *> *)locales {}

#pragma mark - Typing attributes and the whole text's font, colour, alignment

- (NSDictionary *)typingAttributes { return _typing; }

- (void)setTypingAttributes:(NSDictionary *)attrs
{
    attrs = attrs ?: @{};
    if ([attrs isEqualToDictionary:_typing])
        return;
    [_typing autorelease];
    _typing = [attrs copy];
    [[NSNotificationCenter defaultCenter] postNotificationName:NSTextViewDidChangeTypingAttributesNotification
                                                        object:self];
}

static void
set_typing_value(NSTextView *self, NSString *key, id value)
{
    NSMutableDictionary *t = [[self->_typing mutableCopy] autorelease];
    if (value)
        t[key] = value;
    else
        [t removeObjectForKey:key];
    [self->_typing autorelease];
    self->_typing = [t copy];
}

/* Set or remove an attribute over a range of the storage, without undo or the delegate. */
static void
set_attribute(NSTextView *self, NSString *key, id value, NSRange range)
{
    if (!range.length)
        return;
    self->_t.selfEdit = YES;
    if (value)
        [self->_storage addAttribute:key value:value range:range];
    else
        [self->_storage removeAttribute:key range:range];
    self->_t.selfEdit = NO;
}

- (NSFont *)font
{
    if ([_storage length])
        return [_storage attribute:NSFontAttributeName atIndex:0 effectiveRange:NULL] ?: _typing[NSFontAttributeName];
    return _typing[NSFontAttributeName];
}

- (void)setFont:(NSFont *)font
{
    if (!font)
        return;
    set_attribute(self, NSFontAttributeName, font, NSMakeRange(0, [_storage length]));
    set_typing_value(self, NSFontAttributeName, font);
    [self _finchResize];
}

- (void)setFont:(NSFont *)font range:(NSRange)range
{
    if (!font)
        return;
    set_attribute(self, NSFontAttributeName, font, range);
    if (NSMaxRange(range) >= [_storage length] || ![_storage length])
        set_typing_value(self, NSFontAttributeName, font);
    [self _finchResize];
}

- (NSColor *)textColor
{
    if ([_storage length])
        return [_storage attribute:NSForegroundColorAttributeName atIndex:0 effectiveRange:NULL];
    return _typing[NSForegroundColorAttributeName];
}

- (void)setTextColor:(NSColor *)color
{
    set_attribute(self, NSForegroundColorAttributeName, color, NSMakeRange(0, [_storage length]));
    set_typing_value(self, NSForegroundColorAttributeName, color);
    [self setNeedsDisplay:YES];
}

- (void)setTextColor:(NSColor *)color range:(NSRange)range
{
    set_attribute(self, NSForegroundColorAttributeName, color, range);
    [self setNeedsDisplay:YES];
}

static NSParagraphStyle *
paragraph_style_at(NSTextView *self, NSUInteger i)
{
    NSParagraphStyle *ps = [self->_storage length] ? [self->_storage attribute:NSParagraphStyleAttributeName
                                                                       atIndex:MIN(i, [self->_storage length] - 1)
                                                                effectiveRange:NULL]
                                                   : nil;
    return ps ?: self->_typing[NSParagraphStyleAttributeName] ?: self->_defaultParagraphStyle
                                                            ?: [NSParagraphStyle defaultParagraphStyle];
}

static void
set_paragraph_value(NSTextView *self, NSRange range, void (^change)(NSMutableParagraphStyle *ps))
{
    NSUInteger len = [self->_storage length];
    self->_t.selfEdit = YES;
    [self->_storage beginEditing];
    NSUInteger i = range.location;
    while (i < NSMaxRange(range) && i < len) {
        NSRange r;
        NSParagraphStyle *ps = [self->_storage attribute:NSParagraphStyleAttributeName atIndex:i
                                   longestEffectiveRange:&r inRange:range];
        NSMutableParagraphStyle *m = [(ps ?: [NSParagraphStyle defaultParagraphStyle]) mutableCopy];
        change(m);
        [self->_storage addAttribute:NSParagraphStyleAttributeName value:m range:r];
        [m release];
        i = NSMaxRange(r);
    }
    [self->_storage endEditing];
    self->_t.selfEdit = NO;
    if (NSMaxRange(range) >= len) {
        NSMutableParagraphStyle *m = [paragraph_style_at(self, len) mutableCopy];
        change(m);
        set_typing_value(self, NSParagraphStyleAttributeName, m);
        [m release];
    }
    [self setNeedsDisplay:YES];
}

- (NSTextAlignment)alignment { return [paragraph_style_at(self, 0) alignment]; }
- (void)setAlignment:(NSTextAlignment)alignment
{
    set_paragraph_value(self, NSMakeRange(0, [_storage length]), ^(NSMutableParagraphStyle *ps) {
      [ps setAlignment:alignment];
    });
}
- (void)setAlignment:(NSTextAlignment)alignment range:(NSRange)range
{
    set_paragraph_value(self, paragraph_range([_storage string], range), ^(NSMutableParagraphStyle *ps) {
      [ps setAlignment:alignment];
    });
}
- (void)setBaseWritingDirection:(NSWritingDirection)direction range:(NSRange)range
{
    set_paragraph_value(self, paragraph_range([_storage string], range), ^(NSMutableParagraphStyle *ps) {
      [ps setBaseWritingDirection:direction];
    });
}

#pragma mark - The ruler

/*
 * As Apple's: the ruler shows the selected paragraph's indents and tab stops as markers
 * (represented by NSHeadIndentRulerMarkerTag, NSTailIndentRulerMarkerTag,
 * NSFirstLineHeadIndentRulerMarkerTag and the NSTextTabs) over a 30-point format bar.
 * Dragging a marker changes the selected paragraphs; clicking the marker area adds a tab,
 * and dragging a tab off the ruler removes it.
 */
static NSString *const kHeadTag = @"NSHeadIndentRulerMarkerTag";
static NSString *const kTailTag = @"NSTailIndentRulerMarkerTag";
static NSString *const kFirstTag = @"NSFirstLineHeadIndentRulerMarkerTag";
enum { kRulerAlignTag = 7101, kRulerSpacingTag = 7102, kRulerFamilyTag = 7103, kRulerSizeTag = 7104,
       kRulerStyleTag = 7105, kRulerColorTag = 7106 };


static NSArray<NSString *> *
ruler_sizes(void)
{
    return @[ @"9", @"10", @"11", @"12", @"13", @"14", @"18", @"24", @"36", @"48", @"64", @"72" ];
}

static NSImage *
marker_image(NSSize size, void (^draw)(NSBezierPath *p))
{
    return [NSImage imageWithSize:size flipped:YES drawingHandler:^BOOL(NSRect r) {
      NSBezierPath *p = [NSBezierPath bezierPath];
      draw(p);
      [p closePath];
      [[NSColor secondaryLabelColor] setFill];
      [p fill];
      return YES;
    }];
}

static NSImage *
indent_image(BOOL first)
{
    static NSImage *down, *up;
    if (first) {
        if (!down)
            down = [marker_image(NSMakeSize(9, 10), ^(NSBezierPath *p) {
              [p moveToPoint:NSMakePoint(0, 4)];
              [p lineToPoint:NSMakePoint(9, 4)];
              [p lineToPoint:NSMakePoint(4.5, 10)];
            }) retain];
        return down;
    }
    if (!up)
        up = [marker_image(NSMakeSize(9, 6), ^(NSBezierPath *p) {
          [p moveToPoint:NSMakePoint(4.5, 0)];
          [p lineToPoint:NSMakePoint(9, 6)];
          [p lineToPoint:NSMakePoint(0, 6)];
        }) retain];
    return up;
}

static NSImage *
tab_image(void)
{
    static NSImage *img;
    if (!img)
        img = [marker_image(NSMakeSize(6, 9), ^(NSBezierPath *p) {
          [p appendBezierPathWithRect:NSMakeRect(0, 0, 1.5, 9)];
          [p appendBezierPathWithRect:NSMakeRect(0, 7.5, 6, 1.5)];
        }) retain];
    return img;
}

static NSView *
ruler_accessory(NSTextView *tv)
{
    /* as Apple's: a box with no content view or title, holding the bar */
    NSBox *box = [[[NSBox alloc] initWithFrame:NSMakeRect(0, 0, 400, 30)] autorelease];
    [box setTitlePosition:NSNoTitle];
    [box setContentView:nil];
    [box setTransparent:YES];
    NSView *bar = [[[NSView alloc] initWithFrame:NSMakeRect(0, 0, 400, 30)] autorelease];
    [bar setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
    CGFloat x = 8;
    /* the font: family, size, bold, italic and underline, and colour (rich text only) */
    if ([tv isRichText]) {
        NSPopUpButton *family = [[[NSPopUpButton alloc] initWithFrame:NSMakeRect(x, 4, 130, 22) pullsDown:NO] autorelease];
        NSArray *families = [[[NSFontManager sharedFontManager] availableFontFamilies]
            sortedArrayUsingSelector:@selector(localizedCaseInsensitiveCompare:)];
        [family addItemsWithTitles:families];
        [family setTag:kRulerFamilyTag];
        [family setTarget:tv];
        [family setAction:@selector(_finchRulerFamily:)];
        [bar addSubview:family];
        x += 136;
        NSPopUpButton *size = [[[NSPopUpButton alloc] initWithFrame:NSMakeRect(x, 4, 56, 22) pullsDown:NO] autorelease];
        [size addItemsWithTitles:ruler_sizes()];
        [size setTag:kRulerSizeTag];
        [size setTarget:tv];
        [size setAction:@selector(_finchRulerSize:)];
        [bar addSubview:size];
        x += 62;
        NSSegmentedControl *style = [NSSegmentedControl segmentedControlWithLabels:@[ @"B", @"I", @"U" ]
                                                                      trackingMode:NSSegmentSwitchTrackingSelectAny
                                                                            target:tv
                                                                            action:@selector(_finchRulerStyle:)];
        [style setTag:kRulerStyleTag];
        [style setFrame:NSMakeRect(x, 4, 78, 22)];
        [bar addSubview:style];
        x += 84;
        NSColorWell *color = [[[NSColorWell alloc] initWithFrame:NSMakeRect(x, 4, 30, 22)] autorelease];
        [color setColor:[NSColor textColor]];
        [color setTag:kRulerColorTag];
        [color setTarget:tv];
        [color setAction:@selector(_finchRulerColor:)];
        [bar addSubview:color];
        x += 38;
    }
    NSSegmentedControl *align = [NSSegmentedControl segmentedControlWithLabels:@[ @"Left", @"Center", @"Right", @"Justify" ]
                                                                  trackingMode:NSSegmentSwitchTrackingSelectOne
                                                                        target:tv
                                                                        action:@selector(_finchRulerAlignment:)];
    [align setTag:kRulerAlignTag];
    [align setFrame:NSMakeRect(x, 4, 196, 22)];
    [bar addSubview:align];
    x += 202;
    NSPopUpButton *spacing = [[[NSPopUpButton alloc] initWithFrame:NSMakeRect(x, 4, 60, 22) pullsDown:NO] autorelease];
    [spacing addItemsWithTitles:@[ @"1.0", @"1.15", @"1.5", @"2.0" ]];
    [spacing setTag:kRulerSpacingTag];
    [spacing setTarget:tv];
    [spacing setAction:@selector(_finchRulerSpacing:)];
    [bar addSubview:spacing];
    [box addSubview:bar];
    return box;
}

static NSView *
find_tagged(NSView *v, NSInteger tag)
{
    if ([v tag] == tag)
        return v;
    for (NSView *sub in [v subviews]) {
        NSView *f = find_tagged(sub, tag);
        if (f)
            return f;
    }
    return nil;
}

/* Where the text starts, in the text view, and how wide its line fragments are. */
static CGFloat
ruler_left(NSTextView *self)
{
    return [self textContainerOrigin].x + [self->_container lineFragmentPadding];
}

static CGFloat
ruler_width(NSTextView *self)
{
    return [self->_container size].width - 2 * [self->_container lineFragmentPadding];
}

- (BOOL)isRulerVisible { return _t.rulerVisible; }

- (void)setRulerVisible:(BOOL)flag
{
    _t.rulerVisible = flag;
    NSScrollView *sv = [self enclosingScrollView];
    if (flag && _t.usesRuler) {
        [sv setHasHorizontalRuler:YES];
        [self updateRuler];
    }
    [sv setRulersVisible:flag];
}

- (void)toggleRuler:(id)sender { [self setRulerVisible:![self isRulerVisible]]; }

- (void)updateRuler
{
    NSRulerView *ruler = [[self enclosingScrollView] horizontalRulerView];
    if (!ruler || !_t.usesRuler)
        return;
    CGFloat left = ruler_left(self);
    NSParagraphStyle *ps = paragraph_style_at(self, _sel.location);
    if ([ruler clientView] != self) {
        [ruler setClientView:self];
        [ruler setReservedThicknessForAccessoryView:30];
        [ruler setAccessoryView:[[self layoutManager] rulerAccessoryViewForTextView:self paragraphStyle:ps ruler:ruler
                                                                            enabled:[self isEditable]]];
    }
    [ruler setOriginOffset:left];
    /* (the layout manager's markers, as Apple's asks it, so a subclass can change them) */
    [ruler setMarkers:[[self layoutManager] rulerMarkersForTextView:self paragraphStyle:ps ruler:ruler]];
    NSSegmentedControl *align = (NSSegmentedControl *)find_tagged([ruler accessoryView], kRulerAlignTag);
    NSInteger seg = -1;
    switch ([ps alignment]) {
    case NSTextAlignmentLeft: case NSTextAlignmentNatural: seg = 0; break;
    case NSTextAlignmentCenter: seg = 1; break;
    case NSTextAlignmentRight: seg = 2; break;
    case NSTextAlignmentJustified: seg = 3; break;
    }
    [align setSelectedSegment:seg];
    NSPopUpButton *spacing = (NSPopUpButton *)find_tagged([ruler accessoryView], kRulerSpacingTag);
    CGFloat mult = [ps lineHeightMultiple] > 0 ? [ps lineHeightMultiple] : 1;
    NSInteger item = mult >= 1.9 ? 3 : mult >= 1.4 ? 2 : mult >= 1.1 ? 1 : 0;
    [spacing selectItemAtIndex:item];
    /* the font at the insertion point */
    NSRange sel = [self selectedRange];
    NSFont *font = (sel.length && sel.location < [_storage length])
                       ? [_storage attribute:NSFontAttributeName atIndex:sel.location effectiveRange:NULL]
                       : [self typingAttributes][NSFontAttributeName];
    font = font ?: [self font];
    NSPopUpButton *family = (NSPopUpButton *)find_tagged([ruler accessoryView], kRulerFamilyTag);
    if (family && [font familyName])
        [family selectItemWithTitle:[font familyName]];
    NSPopUpButton *size = (NSPopUpButton *)find_tagged([ruler accessoryView], kRulerSizeTag);
    if (size && font) {
        NSString *pt = [NSString stringWithFormat:@"%g", [font pointSize]];
        if (![size itemWithTitle:pt])
            [size insertItemWithTitle:pt atIndex:0];
        [size selectItemWithTitle:pt];
    }
    NSSegmentedControl *style = (NSSegmentedControl *)find_tagged([ruler accessoryView], kRulerStyleTag);
    if (style) {
        NSFontTraitMask traits = font ? [[NSFontManager sharedFontManager] traitsOfFont:font] : 0;
        id underline = (sel.length && sel.location < [_storage length])
                           ? [_storage attribute:NSUnderlineStyleAttributeName atIndex:sel.location effectiveRange:NULL]
                           : [self typingAttributes][NSUnderlineStyleAttributeName];
        [style setSelected:(traits & NSBoldFontMask) != 0 forSegment:0];
        [style setSelected:(traits & NSItalicFontMask) != 0 forSegment:1];
        [style setSelected:[underline integerValue] != 0 forSegment:2];
    }
    NSColorWell *well = (NSColorWell *)find_tagged([ruler accessoryView], kRulerColorTag);
    if (well) {
        NSColor *c = (sel.length && sel.location < [_storage length])
                         ? [_storage attribute:NSForegroundColorAttributeName atIndex:sel.location effectiveRange:NULL]
                         : [self typingAttributes][NSForegroundColorAttributeName];
        [well setColor:c ?: [NSColor textColor]];
    }
}

- (void)_finchRulerFamily:(NSPopUpButton *)sender
{
    NSString *family = [sender titleOfSelectedItem];
    [self _finchConvertFonts:^NSFont *(NSFont *font) {
        return [[NSFontManager sharedFontManager] convertFont:font toFamily:family];
    }];
    [self updateRuler];
}

- (void)_finchRulerSize:(NSPopUpButton *)sender
{
    CGFloat size = [[sender titleOfSelectedItem] doubleValue];
    if (size <= 0)
        return;
    [self _finchConvertFonts:^NSFont *(NSFont *font) {
        return [[NSFontManager sharedFontManager] convertFont:font toSize:size];
    }];
    [self updateRuler];
}

- (void)_finchRulerStyle:(NSSegmentedControl *)sender
{
    NSInteger segment = [sender selectedSegment];
    BOOL on = [sender isSelectedForSegment:segment];
    if (segment == 2) {
        [self underline:sender];
    } else if (segment == 0 || segment == 1) {
        NSFontTraitMask trait = segment == 0 ? NSBoldFontMask : NSItalicFontMask;
        NSFontManager *fm = [NSFontManager sharedFontManager];
        [self _finchConvertFonts:^NSFont *(NSFont *font) {
            return on ? [fm convertFont:font toHaveTrait:trait] : [fm convertFont:font toNotHaveTrait:trait];
        }];
    }
    [self updateRuler];
}

- (void)_finchRulerColor:(NSColorWell *)sender
{
    [self changeColor:sender];
    [self updateRuler];
}

static void
ruler_change(NSTextView *self, void (^change)(NSMutableParagraphStyle *ps))
{
    NSRange r = paragraph_range([self->_storage string], self->_sel);
    if (![self isEditable] || ![self shouldChangeTextInRange:r replacementString:nil])
        return;
    set_paragraph_value(self, r, change);
    [self didChangeText];
    [self updateRuler];
}

- (void)_finchRulerAlignment:(NSSegmentedControl *)sender
{
    static const NSTextAlignment a[] = {NSTextAlignmentLeft, NSTextAlignmentCenter, NSTextAlignmentRight,
                                        NSTextAlignmentJustified};
    NSInteger i = [sender selectedSegment];
    if (i < 0 || i > 3)
        return;
    ruler_change(self, ^(NSMutableParagraphStyle *ps) {
      [ps setAlignment:a[i]];
    });
}

- (void)_finchRulerSpacing:(NSPopUpButton *)sender
{
    CGFloat mult = [[sender titleOfSelectedItem] doubleValue];
    ruler_change(self, ^(NSMutableParagraphStyle *ps) {
      [ps setLineHeightMultiple:mult == 1 ? 0 : mult];
    });
}

- (CGFloat)rulerView:(NSRulerView *)ruler willMoveMarker:(NSRulerMarker *)marker toLocation:(CGFloat)location
{
    CGFloat left = ruler_left(self);
    return MAX(left, MIN(location, left + ruler_width(self)));
}

- (CGFloat)rulerView:(NSRulerView *)ruler willAddMarker:(NSRulerMarker *)marker atLocation:(CGFloat)location
{
    return [self rulerView:ruler willMoveMarker:marker toLocation:location];
}

- (BOOL)rulerView:(NSRulerView *)ruler shouldMoveMarker:(NSRulerMarker *)marker { return [self isEditable]; }
- (BOOL)rulerView:(NSRulerView *)ruler shouldAddMarker:(NSRulerMarker *)marker { return [self isEditable]; }
- (BOOL)rulerView:(NSRulerView *)ruler shouldRemoveMarker:(NSRulerMarker *)marker
{
    return [marker isRemovable] && [self isEditable];
}

/* The tab stops the ruler's tab markers now stand for. */
static NSArray *
ruler_tabs(NSTextView *self, NSRulerView *ruler)
{
    CGFloat left = ruler_left(self);
    NSMutableArray *tabs = [NSMutableArray array];
    for (NSRulerMarker *m in [ruler markers]) {
        NSTextTab *o = (NSTextTab *)[m representedObject];
        if (![o isKindOfClass:[NSTextTab class]])
            continue;
        NSTextTab *t = [[NSTextTab alloc] initWithTextAlignment:[o alignment] location:[m markerLocation] - left
                                                        options:[o options]];
        [tabs addObject:t];
        [t release];
    }
    [tabs sortUsingComparator:^NSComparisonResult(NSTextTab *a, NSTextTab *b) {
      return [@([a location]) compare:@([b location])];
    }];
    return tabs;
}

- (void)rulerView:(NSRulerView *)ruler didMoveMarker:(NSRulerMarker *)marker
{
    CGFloat left = ruler_left(self), width = ruler_width(self), at = [marker markerLocation] - left;
    id what = (id)[marker representedObject];
    NSArray *tabs = ruler_tabs(self, ruler);
    ruler_change(self, ^(NSMutableParagraphStyle *ps) {
      if ([what isEqual:kHeadTag])
          [ps setHeadIndent:at];
      else if ([what isEqual:kFirstTag])
          [ps setFirstLineHeadIndent:at];
      else if ([what isEqual:kTailTag])
          [ps setTailIndent:at - width];
      else
          [ps setTabStops:tabs];
    });
}

- (void)rulerView:(NSRulerView *)ruler didRemoveMarker:(NSRulerMarker *)marker
{
    NSArray *tabs = ruler_tabs(self, ruler);
    ruler_change(self, ^(NSMutableParagraphStyle *ps) {
      [ps setTabStops:tabs];
    });
}

- (void)rulerView:(NSRulerView *)ruler didAddMarker:(NSRulerMarker *)marker
{
    [self rulerView:ruler didRemoveMarker:marker];
}

/* A click in the marker area adds a left tab there. */
- (void)rulerView:(NSRulerView *)ruler handleMouseDown:(NSEvent *)event
{
    NSPoint p = [ruler convertPoint:[event locationInWindow] fromView:nil];
    if (p.y < [ruler reservedThicknessForAccessoryView] || p.y > [ruler baselineLocation] || ![self isEditable])
        return;
    CGFloat loc = [self convertPoint:[ruler convertPoint:p toView:nil] fromView:nil].x;
    NSTextTab *tab = [[[NSTextTab alloc] initWithTextAlignment:NSTextAlignmentLeft location:loc - ruler_left(self)
                                                       options:@{}] autorelease];
    NSRulerMarker *m = [[[NSRulerMarker alloc] initWithRulerView:ruler markerLocation:loc image:tab_image()
                                                     imageOrigin:NSZeroPoint] autorelease];
    [m setRepresentedObject:tab];
    [m setRemovable:YES];
    [ruler trackMarker:m withMouseEvent:event];
}

- (void)rulerView:(NSRulerView *)ruler willSetClientView:(NSView *)client {}


- (void)alignLeft:(id)sender { [self setAlignment:NSTextAlignmentLeft range:_sel]; }
- (void)alignRight:(id)sender { [self setAlignment:NSTextAlignmentRight range:_sel]; }
- (void)alignCenter:(id)sender { [self setAlignment:NSTextAlignmentCenter range:_sel]; }
- (void)alignJustified:(id)sender { [self setAlignment:NSTextAlignmentJustified range:_sel]; }

#pragma mark - The string

- (NSString *)string { return [_storage string]; }

- (void)setString:(NSString *)string
{
    string = string ?: @"";
    NSDictionary *attrs = [_storage length] && _t.rich ? [_storage attributesAtIndex:0 effectiveRange:NULL] : _typing;
    NSAttributedString *a = [[NSAttributedString alloc] initWithString:string attributes:attrs];
    _t.selfEdit = YES;
    [_storage replaceCharactersInRange:NSMakeRange(0, [_storage length]) withAttributedString:a];
    _t.selfEdit = NO;
    [a release];
    [self breakUndoCoalescing];
    _marked = NSMakeRange(NSNotFound, 0);
    _generation++;
    [self _finchResize];
    [self setSelectedRange:NSMakeRange([string length], 0)];
}

- (void)replaceCharactersInRange:(NSRange)range withString:(NSString *)string
{
    [_storage replaceCharactersInRange:range withString:string ?: @""];
}

- (void)replaceCharactersInRange:(NSRange)range withAttributedString:(NSAttributedString *)string
{
    [_storage replaceCharactersInRange:range withAttributedString:string];
}

/* RTF and RTFD of the text (UIFoundation's document formats). */
- (NSData *)RTFFromRange:(NSRange)range
{
    return [[self textStorage] RTFFromRange:range documentAttributes:@{}];
}
- (NSData *)RTFDFromRange:(NSRange)range
{
    return [[self textStorage] RTFDFromRange:range documentAttributes:@{}];
}
- (BOOL)readRTFDFromFile:(NSString *)path
{
    NSAttributedString *s = [[[NSAttributedString alloc] initWithURL:[NSURL fileURLWithPath:path] options:@{}
                                                  documentAttributes:NULL error:NULL] autorelease];
    if (!s)
        return NO;
    [[self textStorage] setAttributedString:s];
    return YES;
}
- (BOOL)writeRTFDToFile:(NSString *)path atomically:(BOOL)flag
{
    NSTextStorage *t = [self textStorage];
    NSFileWrapper *w = [t RTFDFileWrapperFromRange:NSMakeRange(0, [t length]) documentAttributes:@{}];
    /* It replaces what's there either way, as Apple's does (a file wrapper written
       in place wouldn't). */
    if (!flag)
        [[NSFileManager defaultManager] removeItemAtPath:path error:NULL];
    return [w writeToURL:[NSURL fileURLWithPath:path] options:flag ? NSFileWrapperWritingAtomic : 0
        originalContentsURL:nil error:NULL];
}
- (void)replaceCharactersInRange:(NSRange)range withRTF:(NSData *)rtfData
{
    NSAttributedString *s = [[[NSAttributedString alloc] initWithRTF:rtfData documentAttributes:NULL] autorelease];
    if (s)
        [[self textStorage] replaceCharactersInRange:range withAttributedString:s];
}
- (void)replaceCharactersInRange:(NSRange)range withRTFD:(NSData *)rtfdData
{
    NSAttributedString *s = [[[NSAttributedString alloc] initWithRTFD:rtfdData documentAttributes:NULL] autorelease];
    if (s)
        [[self textStorage] replaceCharactersInRange:range withAttributedString:s];
}

/* The text storage was edited (from NSLayoutManager): follow it with the selection and the size. */
- (void)_finchTextStorageEdited:(NSTextStorageEditActions)mask range:(NSRange)range changeInLength:(NSInteger)delta
{
    if (!(mask & NSTextStorageEditedCharacters)) {
        [self setNeedsDisplay:YES];
        return;
    }
    _generation++;
    if (_t.selfEdit)
        return;
    NSUInteger oldEnd = NSMaxRange(range) - delta; /* where the edit ended before it */
    NSRange s = _sel;
    if (NSMaxRange(s) <= range.location && !(s.length == 0 && s.location == range.location && range.location < oldEnd))
        ;
    else if (s.location >= oldEnd)
        s.location = (NSUInteger)((NSInteger)s.location + delta);
    else
        s = NSMakeRange(NSMaxRange(range), 0);
    [self breakUndoCoalescing];
    [self _finchResize];
    if (!NSEqualRanges(s, _sel))
        [self setSelectedRange:s];
}

#pragma mark - Sizing

- (NSSize)minSize { return _minSize; }
- (void)setMinSize:(NSSize)size { _minSize = size; }
- (NSSize)maxSize { return _maxSize; }
- (void)setMaxSize:(NSSize)size { _maxSize = size; }
- (BOOL)isHorizontallyResizable { return _t.hResizable; }
- (void)setHorizontallyResizable:(BOOL)flag { _t.hResizable = flag; }
- (BOOL)isVerticallyResizable { return _t.vResizable; }
- (void)setVerticallyResizable:(BOOL)flag { _t.vResizable = flag; }

- (void)setConstrainedFrameSize:(NSSize)size
{
    NSSize s = [self frame].size;
    if (_t.hResizable)
        s.width = MAX(_minSize.width, MIN(_maxSize.width, size.width));
    if (_t.vResizable)
        s.height = MAX(_minSize.height, MIN(_maxSize.height, size.height));
    if (!NSEqualSizes(s, [self frame].size))
        [self setFrameSize:s];
    else
        [self _finchTrackContainer];
}

- (void)sizeToFit
{
    if (!_t.hResizable && !_t.vResizable)
        return;
    [_lm ensureLayoutForTextContainer:_container];
    NSRect used = [_lm usedRectForTextContainer:_container];
    NSRect extra = [_lm extraLineFragmentUsedRect];
    if (!NSIsEmptyRect(extra) && [_lm extraLineFragmentTextContainer] == _container)
        used = NSUnionRect(used, extra);
    NSSize s = NSMakeSize(ceil(NSMaxX(used)) + 2 * _inset.width, ceil(NSMaxY(used)) + 2 * _inset.height);
    [self setConstrainedFrameSize:s];
}

- (void)_finchResize
{
    if (_t.hResizable || _t.vResizable)
        [self sizeToFit];
    [self setNeedsDisplay:YES];
}

/* A container that tracks the view's size follows it. */
- (void)_finchTrackContainer
{
    NSSize c = [_container size], f = [self frame].size;
    if ([_container widthTracksTextView])
        c.width = MAX(0, f.width - 2 * _inset.width);
    if ([_container heightTracksTextView])
        c.height = MAX(0, f.height - 2 * _inset.height);
    if (!NSEqualSizes(c, [_container size]))
        [_container setSize:c];
}

- (void)setFrameSize:(NSSize)size
{
    [super setFrameSize:size];
    [self _finchTrackContainer];
}

- (void)viewDidMoveToSuperview
{
    [super viewDidMoveToSuperview];
    [self _finchFitClipView];
}

/*
 * As Apple's: in a clip view, the text view's minimum size is what the clip view shows
 * inside its insets, and the view fills it across a direction it can't resize in.
 */
- (void)_finchFitClipView
{
    NSClipView *clip = (NSClipView *)[self superview];
    if (![clip isKindOfClass:[NSClipView class]] || [clip documentView] != self)
        return;
    NSEdgeInsets in = [clip contentInsets];
    NSSize b = [clip bounds].size;
    NSSize v = NSMakeSize(MAX(0, b.width - in.left - in.right), MAX(0, b.height - in.top - in.bottom));
    _minSize = v;
    NSSize f = [self frame].size;
    f.width = _t.hResizable ? MAX(f.width, v.width) : v.width;
    f.height = _t.vResizable ? v.height : f.height;
    if (!NSEqualSizes(f, [self frame].size))
        [self setFrameSize:f];
    if (_t.hResizable || _t.vResizable)
        [self sizeToFit];
}

#pragma mark - Geometry

/* The line holding the caret at `i` (an index at a wrapped line's end belongs to it when upstream). */
static NSRange
line_at(NSTextView *self, NSUInteger i, BOOL upstream, NSRect *rect)
{
    NSUInteger len = [self->_storage length];
    NSString *s = [self->_storage string];
    if (len == 0 || (i >= len && [[NSCharacterSet newlineCharacterSet] characterIsMember:[s characterAtIndex:len - 1]])) {
        if (rect)
            *rect = [self->_lm extraLineFragmentRect];
        return NSMakeRange(len, 0);
    }
    NSUInteger g = MIN(i, len - 1);
    NSRange r;
    NSRect lf = [self->_lm lineFragmentRectForGlyphAtIndex:g effectiveRange:&r];
    if (i < len && upstream && i > 0 && i == r.location) {
        NSRange prev;
        NSRect plf = [self->_lm lineFragmentRectForGlyphAtIndex:i - 1 effectiveRange:&prev];
        if (NSMaxRange(prev) == i) {
            r = prev;
            lf = plf;
        }
    }
    if (rect)
        *rect = lf;
    return r;
}

/* The caret's x for index i in a line (container coordinates). */
static CGFloat
x_in_line(NSTextView *self, NSUInteger i, NSRange line)
{
    CGFloat pad = [self->_container lineFragmentPadding];
    if (line.length == 0)
        return pad;
    if (i > line.location && i >= NSMaxRange(line)) {
        NSRect r = [self->_lm boundingRectForGlyphRange:NSMakeRange(NSMaxRange(line) - 1, 1) inTextContainer:self->_container];
        unichar c = [[self->_storage string] characterAtIndex:NSMaxRange(line) - 1];
        if ([[NSCharacterSet newlineCharacterSet] characterIsMember:c])
            return NSMinX(r);
        return NSMaxX(r);
    }
    return NSMinX([self->_lm boundingRectForGlyphRange:NSMakeRange(i, 0) inTextContainer:self->_container]);
}

/* The caret rectangle for an index, in view coordinates. */
static NSRect
caret_rect(NSTextView *self, NSUInteger i, BOOL upstream)
{
    NSRect lf;
    NSRange line = line_at(self, i, upstream, &lf);
    CGFloat x = x_in_line(self, i, line);
    NSPoint o = [self textContainerOrigin];
    if (NSIsEmptyRect(lf)) {
        NSFont *f = self->_typing[NSFontAttributeName] ?: [NSFont userFontOfSize:12];
        lf.size.height = [self->_lm defaultLineHeightForFont:f];
    }
    return NSMakeRect(o.x + x, o.y + NSMinY(lf), 1, NSHeight(lf));
}

/* The insertion index nearest x in a line. */
static NSUInteger
index_in_line(NSTextView *self, NSRange line, NSRect lf, CGFloat x, BOOL *upstream)
{
    NSUInteger len = [self->_storage length];
    if (upstream)
        *upstream = NO;
    if (line.length == 0)
        return line.location;
    CGFloat f = 0;
    NSUInteger i = [self->_lm characterIndexForPoint:NSMakePoint(x, NSMidY(lf)) inTextContainer:self->_container
                fractionOfDistanceBetweenInsertionPoints:&f];
    if (f > 0.5)
        i++;
    i = MAX(i, line.location);
    unichar last = [[self->_storage string] characterAtIndex:NSMaxRange(line) - 1];
    BOOL hard = [[NSCharacterSet newlineCharacterSet] characterIsMember:last];
    NSUInteger max = hard ? NSMaxRange(line) - 1 : NSMaxRange(line);
    if (i >= max) {
        i = max;
        if (!hard && i < len && upstream)
            *upstream = YES;
    }
    return i;
}

- (NSUInteger)characterIndexForInsertionAtPoint:(NSPoint)point
{
    NSUInteger len = [_storage length];
    if (!len)
        return 0;
    NSPoint o = [self textContainerOrigin];
    NSPoint p = NSMakePoint(point.x - o.x, point.y - o.y);
    if (p.y < 0)
        return 0;
    NSRect extra = [_lm extraLineFragmentRect];
    if (!NSIsEmptyRect(extra) && p.y >= NSMinY(extra))
        return len;
    NSRange last;
    NSRect lastRect = [_lm lineFragmentRectForGlyphAtIndex:len - 1 effectiveRange:&last];
    if (p.y >= NSMaxY(lastRect))
        return len;
    NSUInteger g = [_lm glyphIndexForPoint:p inTextContainer:_container];
    NSRange line;
    NSRect lf = [_lm lineFragmentRectForGlyphAtIndex:g effectiveRange:&line];
    return index_in_line(self, line, lf, p.x, NULL);
}

- (NSRect)firstRectForCharacterRange:(NSRange)range actualRange:(NSRangePointer)actual
{
    NSUInteger len = [_storage length];
    range.location = MIN(range.location, len);
    range.length = MIN(range.length, len - range.location);
    NSRect r;
    if (!range.length) {
        r = caret_rect(self, range.location, NO);
        r.size.width = 0;
    } else {
        NSRange line = line_at(self, range.location, NO, NULL);
        NSRange first = NSIntersectionRange(range, line);
        if (!first.length)
            first = range;
        r = [_lm boundingRectForGlyphRange:first inTextContainer:_container];
        NSPoint o = [self textContainerOrigin];
        r = NSOffsetRect(r, o.x, o.y);
        range = first;
    }
    if (actual)
        *actual = range;
    r = [self convertRect:r toView:nil];
    return [self window] ? [[self window] convertRectToScreen:r] : r;
}

- (NSUInteger)characterIndexForPoint:(NSPoint)point
{
    NSPoint p = point;
    if ([self window])
        p = [[self window] convertPointFromScreen:point];
    return [self characterIndexForInsertionAtPoint:[self convertPoint:p fromView:nil]];
}

#pragma mark - Selection

- (NSRange)selectedRange { return _sel; }
- (NSArray<NSValue *> *)selectedRanges { return @[ [NSValue valueWithRange:_sel] ]; }
- (NSSelectionAffinity)selectionAffinity { return _affinity; }
- (NSSelectionGranularity)selectionGranularity { return _granularity; }
- (void)setSelectionGranularity:(NSSelectionGranularity)granularity { _granularity = granularity; }

static NSRange
clamp_range(NSTextView *self, NSRange r)
{
    NSUInteger len = [self->_storage length];
    NSUInteger loc = MIN(r.location, len);
    return NSMakeRange(loc, MIN(r.length, len - loc));
}

static void
update_typing_from_text(NSTextView *self)
{
    NSUInteger len = [self->_storage length];
    if (!len)
        return;
    /* as Apple's: the character before the insertion point's attributes, but at a paragraph's
       start the paragraph's own (so typing into an empty table cell stays in the cell) */
    NSUInteger at = self->_sel.location;
    NSUInteger i = at > 0 ? at - 1 : 0;
    if (at > 0 && at < len) {
        unichar before = [[self->_storage string] characterAtIndex:at - 1];
        if (before == '\n' || before == '\r' || before == 0x2029)
            i = at;
    }
    NSDictionary *a = [self->_storage attributesAtIndex:MIN(i, len - 1) effectiveRange:NULL];
    [self->_typing autorelease];
    self->_typing = [a copy];
}

/* TextKit 2: the text layout manager's selections follow the view's. */
static void
sync_text_selections(NSTextView *self)
{
    NSTextLayoutManager *tlm = self->_tlm;
    NSTextContentManager *tcm = tlm.textContentManager;
    if (!tlm || !tcm)
        return;
    id<NSTextLocation> start = tcm.documentRange.location;
    id<NSTextLocation> a = [tcm locationFromLocation:start withOffset:(NSInteger)self->_sel.location];
    id<NSTextLocation> b = [tcm locationFromLocation:start withOffset:(NSInteger)NSMaxRange(self->_sel)];
    NSTextRange *r = a && b ? [[[NSTextRange alloc] initWithLocation:a endLocation:b] autorelease] : nil;
    if (!r)
        return;
    NSTextSelection *sel = [[[NSTextSelection alloc]
        initWithRange:r
             affinity:self->_affinity == NSSelectionAffinityUpstream ? NSTextSelectionAffinityUpstream : NSTextSelectionAffinityDownstream
          granularity:NSTextSelectionGranularityCharacter] autorelease];
    sel.anchorPositionOffset = -1;
    tlm.textSelections = @[ sel ];
}

- (void)setSelectedRange:(NSRange)range affinity:(NSSelectionAffinity)affinity stillSelecting:(BOOL)still
{
    range = clamp_range(self, range);
    if (still) {
        if (!_t.stillSelecting) {
            _selBeforeDrag = _sel;
            _t.stillSelecting = YES;
        }
        _sel = range;
        _affinity = affinity;
        sync_text_selections(self);
        [self setNeedsDisplay:YES];
        return;
    }
    NSRange old = _t.stillSelecting ? _selBeforeDrag : _sel;
    _t.stillSelecting = NO;
    if ([_delegate respondsToSelector:@selector(textView:willChangeSelectionFromCharacterRange:toCharacterRange:)])
        range = clamp_range(self, [_delegate textView:self willChangeSelectionFromCharacterRange:old toCharacterRange:range]);
    BOOL moved = !NSEqualRanges(range, _sel);
    _sel = range;
    _affinity = affinity;
    _generation++;
    sync_text_selections(self);
    if (moved && !_t.selfEdit) {
        update_typing_from_text(self);
        [self breakUndoCoalescing];
    }
    _t.caretOn = YES;
    [self setNeedsDisplay:YES];
    [[NSNotificationCenter defaultCenter]
        postNotificationName:NSTextViewDidChangeSelectionNotification
                      object:self
                    userInfo:@{@"NSOldSelectedCharacterRange" : [NSValue valueWithRange:old]}];
    if (_t.rulerVisible)
        [self updateRuler];
}

- (void)setSelectedRange:(NSRange)range
{
    _t.hasGoal = NO;
    _movingSide = SIDE_UNKNOWN;
    [self setSelectedRange:range affinity:NSSelectionAffinityDownstream stillSelecting:NO];
}

/* Whether there's something to select: nil changes nothing, an empty array is refused. */
static BOOL
have_ranges(NSArray *ranges)
{
    if (ranges && ![ranges count])
        [NSException raise:NSInvalidArgumentException format:@"*** +[NSSelectionArray newWithArray:]: no ranges"];
    return ranges != nil;
}

- (void)setSelectedRanges:(NSArray<NSValue *> *)ranges affinity:(NSSelectionAffinity)affinity stillSelecting:(BOOL)still
{
    if (!have_ranges(ranges)) return;
    [self setSelectedRange:[ranges[0] rangeValue] affinity:affinity stillSelecting:still];
}

- (void)setSelectedRanges:(NSArray<NSValue *> *)ranges
{
    if (!have_ranges(ranges)) return;
    [self setSelectedRange:[ranges[0] rangeValue]];
}

/* Move the selection from an action: keeps the goal x when asked, and scrolls to it. */
static void
select_range(NSTextView *self, NSRange r, BOOL upstream, BOOL keepGoal)
{
    BOOL goal = self->_t.hasGoal;
    CGFloat gx = self->_goalX;
    int side = self->_movingSide;
    [self setSelectedRange:r affinity:upstream ? NSSelectionAffinityUpstream : NSSelectionAffinityDownstream
            stillSelecting:NO];
    self->_t.hasGoal = keepGoal && goal;
    self->_goalX = gx;
    self->_movingSide = side;
    [self scrollRangeToVisible:NSMakeRange(r.location + r.length, 0)];
}

static BOOL
is_word_char(unichar c)
{
    static NSCharacterSet *word;
    if (!word) {
        NSMutableCharacterSet *s = [[NSCharacterSet alphanumericCharacterSet] mutableCopy];
        [s addCharactersInString:@"_"];
        word = s;
    }
    return [word characterIsMember:c];
}

static NSUInteger
word_end(NSString *s, NSUInteger i)
{
    NSUInteger n = [s length];
    while (i < n && !is_word_char([s characterAtIndex:i]))
        i++;
    while (i < n && (is_word_char([s characterAtIndex:i]) ||
                     ([s characterAtIndex:i] == '\'' && i + 1 < n && is_word_char([s characterAtIndex:i + 1]) && i > 0 &&
                      is_word_char([s characterAtIndex:i - 1]))))
        i++;
    return i;
}

static NSUInteger
word_start(NSString *s, NSUInteger i)
{
    while (i > 0 && !is_word_char([s characterAtIndex:i - 1]))
        i--;
    while (i > 0 && (is_word_char([s characterAtIndex:i - 1]) ||
                     ([s characterAtIndex:i - 1] == '\'' && i > 1 && is_word_char([s characterAtIndex:i - 2]) &&
                      i < [s length] && is_word_char([s characterAtIndex:i]))))
        i--;
    return i;
}

static NSRange
word_range_at(NSString *s, NSUInteger i)
{
    NSUInteger n = [s length];
    if (!n)
        return NSMakeRange(0, 0);
    if (i >= n || (!is_word_char([s characterAtIndex:i]) && i > 0 && is_word_char([s characterAtIndex:i - 1])))
        i = i > 0 ? i - 1 : 0;
    i = MIN(i, n - 1);
    unichar c = [s characterAtIndex:i];
    if (is_word_char(c)) {
        NSUInteger a = word_start(s, i + 1), b = word_end(s, i);
        return NSMakeRange(a, b - a);
    }
    /* a run of the same kind of non-word character (spaces, or one punctuation mark) */
    BOOL space = [[NSCharacterSet whitespaceCharacterSet] characterIsMember:c];
    if (!space)
        return composed_range(s, i);
    NSUInteger a = i, b = i + 1;
    while (a > 0 && [[NSCharacterSet whitespaceCharacterSet] characterIsMember:[s characterAtIndex:a - 1]])
        a--;
    while (b < n && [[NSCharacterSet whitespaceCharacterSet] characterIsMember:[s characterAtIndex:b]])
        b++;
    return NSMakeRange(a, b - a);
}

- (NSRange)selectionRangeForProposedRange:(NSRange)range granularity:(NSSelectionGranularity)granularity
{
    NSString *s = [_storage string];
    range = clamp_range(self, range);
    switch (granularity) {
    case NSSelectByWord: {
        NSRange a = word_range_at(s, range.location);
        if (!range.length)
            return a;
        NSRange b = word_range_at(s, NSMaxRange(range) - 1);
        return NSUnionRange(a, b);
    }
    case NSSelectByParagraph:
        return paragraph_range(s, range);
    default:
        return range;
    }
}

- (NSRange)rangeForUserTextChange { return _t.editable ? _sel : NSMakeRange(NSNotFound, 0); }
- (NSRange)rangeForUserCharacterAttributeChange { return _t.editable ? _sel : NSMakeRange(NSNotFound, 0); }
- (NSRange)rangeForUserParagraphAttributeChange
{
    return _t.editable ? paragraph_range([_storage string], _sel) : NSMakeRange(NSNotFound, 0);
}

#pragma mark - Editing

static void
post(NSTextView *self, NSString *name, NSDictionary *info)
{
    [[NSNotificationCenter defaultCenter] postNotificationName:name object:self userInfo:info];
}

static BOOL
is_first_responder(NSTextView *self)
{
    return [[self window] firstResponder] == self;
}

- (BOOL)shouldChangeTextInRange:(NSRange)range replacementString:(NSString *)string
{
    if (!_t.editable)
        return NO;
    if (!_t.editing) {
        if ([_delegate respondsToSelector:@selector(textShouldBeginEditing:)] && ![_delegate textShouldBeginEditing:self])
            return NO;
        _t.editing = YES;
        post(self, NSTextDidBeginEditingNotification, nil);
    }
    if ([_delegate respondsToSelector:@selector(textView:shouldChangeTextInRange:replacementString:)])
        return [_delegate textView:self shouldChangeTextInRange:range replacementString:string];
    return YES;
}

- (BOOL)shouldChangeTextInRanges:(NSArray<NSValue *> *)ranges replacementStrings:(NSArray<NSString *> *)strings
{
    if (![ranges count])
        return [self shouldChangeTextInRange:_sel replacementString:nil];
    return [self shouldChangeTextInRange:[ranges[0] rangeValue] replacementString:[strings count] ? strings[0] : nil];
}

- (NSArray<NSValue *> *)rangesForUserTextChange { return _t.editable ? [self selectedRanges] : nil; }
- (NSArray<NSValue *> *)rangesForUserCharacterAttributeChange { return [self rangesForUserTextChange]; }
- (NSArray<NSValue *> *)rangesForUserParagraphAttributeChange { return [self rangesForUserTextChange]; }

/* End editing: the delegate may refuse; then the end is posted with a movement. */
static BOOL
end_editing(NSTextView *self, NSInteger movement, BOOL always)
{
    if (self->_t.editing) {
        if ([self->_delegate respondsToSelector:@selector(textShouldEndEditing:)] &&
            ![self->_delegate textShouldEndEditing:self])
            return NO;
        self->_t.editing = NO;
    } else if (!always) {
        return YES;
    }
    [self breakUndoCoalescing];
    post(self, NSTextDidEndEditingNotification, @{NSTextMovementUserInfoKey : @(movement)});
    return YES;
}

- (void)didChangeText
{
    post(self, NSTextDidChangeNotification, nil);
    /* The find bar's match count follows the text. */
    id finder = objc_getAssociatedObject(self, &FinchTextFinderKey);
    if (finder)
        [finder noteClientStringWillChange];
    if (!is_first_responder(self))
        end_editing(self, NSTextMovementOther, NO);
}

- (NSUndoManager *)undoManager
{
    if ([_delegate respondsToSelector:@selector(undoManagerForTextView:)])
        return [_delegate undoManagerForTextView:self];
    return [super undoManager];
}

static void
register_undo(NSTextView *self, NSRange range, NSUInteger newLength, NSString *name, BOOL redo)
{
    NSUndoManager *um = self->_t.allowsUndo ? [self undoManager] : nil;
    if (!um || ![um isUndoRegistrationEnabled])
        return;
    FinchTextUndo *u = [[FinchTextUndo alloc] init];
    u->_range = NSMakeRange(range.location, newLength);
    u->_old = [[self->_storage attributedSubstringFromRange:range] retain];
    u->_redo = redo;
    [um registerUndoWithTarget:self selector:@selector(_finchUndo:) object:u];
    if (name && ![um isUndoing] && ![um isRedoing])
        [um setActionName:name];
    if ([name isEqualToString:@"Typing"] && ![um isUndoing] && ![um isRedoing]) {
        [self->_typingUndo release];
        self->_typingUndo = [u retain];
    }
    [u release];
}

/*
 * Replace a range with text (the typing attributes unless attributed), as
 * the user did it: undo, then the change, then the new selection. The
 * caller asked -shouldChangeTextInRange: and calls -didChangeText.
 */
static void
replace(NSTextView *self, NSRange range, id text, NSString *undoName, NSRange newSel)
{
    NSAttributedString *a = [text isKindOfClass:[NSAttributedString class]]
                                ? text
                                : [[[NSAttributedString alloc] initWithString:text ?: @"" attributes:self->_typing]
                                      autorelease];
    NSUInteger n = [a length];
    /* typing just after the previous typing extends its undo */
    FinchTextUndo *t = self->_typingUndo;
    BOOL coalesce = t && [undoName isEqualToString:@"Typing"] && range.length == 0 && n &&
                    range.location == NSMaxRange(t->_range) && self->_t.editing;
    if (coalesce)
        t->_range.length += n;
    else {
        [self breakUndoCoalescing];
        if (undoName)
            register_undo(self, range, n, undoName, NO);
    }
    self->_t.selfEdit = YES;
    [self->_storage replaceCharactersInRange:range withAttributedString:a];
    self->_t.selfEdit = NO;
    self->_marked = NSMakeRange(NSNotFound, 0);
    [self _finchResize];
    NSDictionary *typing = [[self->_typing retain] autorelease];
    self->_t.selfEdit = YES;
    select_range(self, newSel, NO, NO);
    self->_t.selfEdit = NO;
    /* the typing attributes stay what they were for the text just typed */
    if (![self->_typing isEqual:typing]) {
        [self->_typing release];
        self->_typing = [typing copy];
    }
}

- (void)_finchUndo:(FinchTextUndo *)u
{
    NSRange r = clamp_range(self, u->_range);
    NSAttributedString *now = [_storage attributedSubstringFromRange:r];
    if (![self shouldChangeTextInRange:r replacementString:[u->_old string]])
        return;
    [self breakUndoCoalescing];
    register_undo(self, r, [u->_old length], nil, !u->_redo);
    (void)now;
    _t.selfEdit = YES;
    [_storage replaceCharactersInRange:r withAttributedString:u->_old];
    _t.selfEdit = NO;
    [self _finchResize];
    NSRange sel = u->_redo ? NSMakeRange(r.location + [u->_old length], 0) : NSMakeRange(r.location, [u->_old length]);
    _t.selfEdit = YES;
    select_range(self, sel, NO, NO);
    _t.selfEdit = NO;
    [self didChangeText];
}

/* Insert text over a range as typing (or a paste), with the delegate's say. */
static BOOL
insert(NSTextView *self, id text, NSRange range, NSString *undoName)
{
    NSString *plain = [text isKindOfClass:[NSAttributedString class]] ? [text string] : text;
    if (![self shouldChangeTextInRange:range replacementString:plain])
        return NO;
    NSUInteger n = [plain length];
    replace(self, range, self->_t.rich && [text isKindOfClass:[NSAttributedString class]] && ![undoName isEqual:@"Typing"]
                             ? text
                             : plain,
            undoName, NSMakeRange(range.location + n, 0));
    [self didChangeText];
    return YES;
}

/* Delete a range, as the user did it. */
static BOOL
delete_range(NSTextView *self, NSRange range, NSString *undoName)
{
    range = clamp_range(self, range);
    if (!range.length || !self->_t.editable)
        return NO;
    if (![self shouldChangeTextInRange:range replacementString:@""])
        return NO;
    replace(self, range, @"", undoName, NSMakeRange(range.location, 0));
    [self didChangeText];
    return YES;
}

- (void)insertText:(id)string replacementRange:(NSRange)replacementRange
{
    if (!_t.editable) {
        NSBeep();
        return;
    }
    NSRange r = replacementRange.location != NSNotFound ? clamp_range(self, replacementRange)
                : _marked.location != NSNotFound           ? _marked
                                                           : _sel;
    if (replacementRange.location != NSNotFound && !NSEqualRanges(r, _sel)) {
        /* elsewhere than the selection: the selection stays, moved by the change */
        NSString *plain = [string isKindOfClass:[NSAttributedString class]] ? [string string] : string;
        if (![self shouldChangeTextInRange:r replacementString:plain])
            return;
        NSInteger delta = (NSInteger)[plain length] - (NSInteger)r.length;
        NSRange s = _sel;
        if (s.location >= NSMaxRange(r))
            s.location = (NSUInteger)((NSInteger)s.location + delta);
        else if (NSMaxRange(s) > r.location)
            s = NSMakeRange(r.location + [plain length], 0);
        replace(self, r, plain, @"Typing", s);
        [self didChangeText];
        return;
    }
    insert(self, string, r, @"Typing");
}

- (void)insertText:(id)string
{
    [self insertText:string replacementRange:NSMakeRange(NSNotFound, 0)];
}

- (void)doCommandBySelector:(SEL)selector
{
    if ([_delegate respondsToSelector:@selector(textView:doCommandBySelector:)] &&
        [_delegate textView:self doCommandBySelector:selector])
        return;
    if ([self respondsToSelector:selector]) {
        ((void (*)(id, SEL, id))objc_msgSend)(self, selector, nil);
        return;
    }
    [super doCommandBySelector:selector];
}

#pragma mark - Newlines and tabs (and the field editor's movements)

static void
type_text(NSTextView *self, NSString *s)
{
    [self insertText:s replacementRange:NSMakeRange(NSNotFound, 0)];
}

/* The field editor ends editing; the delegate (a control) takes it from there. */
static void
field_editor_end(NSTextView *self, NSInteger movement)
{
    if (self->_t.editing && [self->_delegate respondsToSelector:@selector(textShouldEndEditing:)] &&
        ![self->_delegate textShouldEndEditing:self])
        return;
    self->_t.editing = NO;
    NSWindow *w = [self window];
    self->_t.ending = YES;
    if ([w firstResponder] == self)
        [w makeFirstResponder:w];
    self->_t.ending = NO;
    end_editing(self, movement, YES);
}

- (void)insertNewline:(id)sender
{
    if (_t.fieldEditor)
        field_editor_end(self, NSTextMovementReturn);
    else
        type_text(self, @"\n");
}

- (void)insertTab:(id)sender
{
    if (_t.fieldEditor)
        field_editor_end(self, NSTextMovementTab);
    else
        type_text(self, @"\t");
}

- (void)insertBacktab:(id)sender
{
    if (_t.fieldEditor)
        field_editor_end(self, NSTextMovementBacktab);
}

- (void)insertNewlineIgnoringFieldEditor:(id)sender { type_text(self, @"\n"); }
- (void)insertTabIgnoringFieldEditor:(id)sender { type_text(self, @"\t"); }
- (void)insertLineBreak:(id)sender { type_text(self, @" "); }
- (void)insertParagraphSeparator:(id)sender { type_text(self, @" "); }
- (void)insertContainerBreak:(id)sender { type_text(self, @"\f"); }
- (void)insertSingleQuoteIgnoringSubstitution:(id)sender { type_text(self, @"'"); }
- (void)insertDoubleQuoteIgnoringSubstitution:(id)sender { type_text(self, @"\""); }

#pragma mark - Deleting

/* Deleting to a boundary kills: the text joins the kill buffer when kills follow each other. */
static void
kill_text(NSTextView *self, NSRange range, BOOL backward)
{
    range = clamp_range(self, range);
    if (!range.length || !self->_t.editable)
        return;
    NSString *s = [[self->_storage string] substringWithRange:range];
    BOOL append = kill_view == self && kill_generation == self->_generation;
    if (!delete_range(self, range, @"Typing"))
        return;
    if (!append)
        _NSNewKillRingSequence();
    _NSResetKillRingOperationFlag(); /* (one sequence, whichever way each goes) */
    if (backward)
        _NSPrependToKillRing(s);
    else
        _NSAppendToKillRing(s);
    kill_view = self;
    kill_generation = self->_generation;
}

static NSRange
composed(NSTextView *self, NSUInteger i)
{
    return composed_range([self->_storage string], i);
}

- (void)deleteBackward:(id)sender
{
    if (_sel.length)
        delete_range(self, _sel, @"Typing");
    else if (_sel.location > 0)
        delete_range(self, composed(self, _sel.location - 1), @"Typing");
}

- (void)deleteForward:(id)sender
{
    if (_sel.length)
        delete_range(self, _sel, @"Typing");
    else if (_sel.location < [_storage length])
        delete_range(self, composed(self, _sel.location), @"Typing");
}

- (void)deleteBackwardByDecomposingPreviousCharacter:(id)sender
{
    if (_sel.length)
        delete_range(self, _sel, @"Typing");
    else if (_sel.location > 0)
        delete_range(self, NSMakeRange(_sel.location - 1, 1), @"Typing");
}

- (void)deleteWordBackward:(id)sender
{
    if (_sel.length) {
        delete_range(self, _sel, @"Typing");
        return;
    }
    NSUInteger a = word_start([_storage string], _sel.location);
    delete_range(self, NSMakeRange(a, _sel.location - a), @"Typing");
}

- (void)deleteWordForward:(id)sender
{
    if (_sel.length) {
        delete_range(self, _sel, @"Typing");
        return;
    }
    NSUInteger b = word_end([_storage string], _sel.location);
    delete_range(self, NSMakeRange(_sel.location, b - _sel.location), @"Typing");
}

static NSUInteger
line_start(NSTextView *self, NSUInteger i, BOOL upstream)
{
    return line_at(self, i, upstream, NULL).location;
}

/* The end of the line holding i: before its newline, or at its end (upstream) when it wraps. */
static NSUInteger
line_end(NSTextView *self, NSUInteger i, BOOL upstream, BOOL *isUpstream)
{
    NSRange line = line_at(self, i, upstream, NULL);
    if (isUpstream)
        *isUpstream = NO;
    if (!line.length)
        return line.location;
    unichar c = [[self->_storage string] characterAtIndex:NSMaxRange(line) - 1];
    if ([[NSCharacterSet newlineCharacterSet] characterIsMember:c])
        return NSMaxRange(line) - 1;
    if (isUpstream && NSMaxRange(line) < [self->_storage length])
        *isUpstream = YES;
    return NSMaxRange(line);
}

static NSUInteger
paragraph_start(NSTextView *self, NSUInteger i)
{
    return paragraph_range([self->_storage string], NSMakeRange(i, 0)).location;
}

/* The end of i's paragraph, before its terminator. */
static NSUInteger
paragraph_end(NSTextView *self, NSUInteger i)
{
    return paragraph_contents_end([self->_storage string], i);
}

- (void)deleteToBeginningOfLine:(id)sender
{
    if (_sel.length) {
        kill_text(self, _sel, YES);
        return;
    }
    NSUInteger a = line_start(self, _sel.location, _affinity == NSSelectionAffinityUpstream);
    if (a == _sel.location && a > 0)
        a--;
    kill_text(self, NSMakeRange(a, _sel.location - a), YES);
}

- (void)deleteToEndOfLine:(id)sender
{
    if (_sel.length) {
        kill_text(self, _sel, NO);
        return;
    }
    NSUInteger b = line_end(self, _sel.location, _affinity == NSSelectionAffinityUpstream, NULL);
    if (b == _sel.location && b < [_storage length])
        b++;
    kill_text(self, NSMakeRange(_sel.location, b - _sel.location), NO);
}

- (void)deleteToBeginningOfParagraph:(id)sender
{
    if (_sel.length) {
        kill_text(self, _sel, YES);
        return;
    }
    NSUInteger a = paragraph_start(self, _sel.location);
    if (a == _sel.location && a > 0)
        a--;
    kill_text(self, NSMakeRange(a, _sel.location - a), YES);
}

- (void)deleteToEndOfParagraph:(id)sender
{
    if (_sel.length) {
        kill_text(self, _sel, NO);
        return;
    }
    NSUInteger b = paragraph_end(self, _sel.location);
    if (b == _sel.location && b < [_storage length])
        b = NSMaxRange(composed(self, b));
    kill_text(self, NSMakeRange(_sel.location, b - _sel.location), NO);
}

- (void)yank:(id)sender
{
    NSString *killed = _NSYankFromKillRing();
    if (!_t.editable || ![killed length])
        return;
    insert(self, killed, _sel, @"Typing");
}

- (void)delete:(id)sender
{
    if (_sel.length)
        delete_range(self, _sel, @"Delete");
}

- (void)setMark:(id)sender { _mark = _sel.location; }
- (void)deleteToMark:(id)sender
{
    if (_mark == NSNotFound)
        return;
    NSUInteger a = MIN(_mark, _sel.location), b = MAX(_mark, _sel.location);
    kill_text(self, NSMakeRange(a, b - a), _mark < _sel.location);
}
- (void)selectToMark:(id)sender
{
    if (_mark == NSNotFound)
        return;
    NSUInteger a = MIN(_mark, _sel.location), b = MAX(_mark, NSMaxRange(_sel));
    select_range(self, NSMakeRange(a, b - a), NO, NO);
}
- (void)swapWithMark:(id)sender
{
    if (_mark == NSNotFound)
        return;
    NSUInteger m = MIN(_mark, [_storage length]);
    _mark = _sel.location;
    select_range(self, NSMakeRange(m, 0), NO, NO);
}

#pragma mark - Transposing and changing case

- (void)transpose:(id)sender
{
    NSUInteger len = [_storage length];
    if (_sel.length || _sel.location == 0 || len < 2 || !_t.editable)
        return;
    NSUInteger i = _sel.location == len ? len - 1 : _sel.location;
    NSRange r = NSMakeRange(i - 1, 2);
    NSString *s = [[_storage string] substringWithRange:r];
    NSString *swapped = [NSString stringWithFormat:@"%C%C", [s characterAtIndex:1], [s characterAtIndex:0]];
    if (![self shouldChangeTextInRange:r replacementString:swapped])
        return;
    NSMutableAttributedString *a = [[[_storage attributedSubstringFromRange:r] mutableCopy] autorelease];
    [a replaceCharactersInRange:NSMakeRange(0, 2) withString:swapped];
    replace(self, r, a, @"Typing", NSMakeRange(i + 1, 0));
    [self didChangeText];
}

- (void)transposeWords:(id)sender {}

static void
change_case(NSTextView *self, NSString * (^change)(NSString *))
{
    NSRange r = self->_sel.length ? self->_sel : word_range_at([self->_storage string], self->_sel.location);
    if (!r.length || !self->_t.editable)
        return;
    NSString *now = [[self->_storage string] substringWithRange:r];
    NSString *s = change(now);
    if (![self shouldChangeTextInRange:r replacementString:s])
        return;
    NSMutableAttributedString *a = [[[self->_storage attributedSubstringFromRange:r] mutableCopy] autorelease];
    [a replaceCharactersInRange:NSMakeRange(0, [a length]) withString:s];
    replace(self, r, a, @"Typing", NSMakeRange(r.location, [s length]));
    [self didChangeText];
}

- (void)uppercaseWord:(id)sender
{
    change_case(self, ^NSString *(NSString *s) { return [s uppercaseString]; });
}
- (void)lowercaseWord:(id)sender
{
    change_case(self, ^NSString *(NSString *s) { return [s lowercaseString]; });
}
- (void)capitalizeWord:(id)sender
{
    change_case(self, ^NSString *(NSString *s) { return [s capitalizedString]; });
}

#pragma mark - Selecting

- (void)selectAll:(id)sender
{
    if (_t.selectable)
        select_range(self, NSMakeRange(0, [_storage length]), NO, NO);
}

- (void)selectWord:(id)sender
{
    select_range(self, [self selectionRangeForProposedRange:_sel granularity:NSSelectByWord], NO, NO);
}

- (void)selectParagraph:(id)sender
{
    select_range(self, [self selectionRangeForProposedRange:_sel granularity:NSSelectByParagraph], NO, NO);
}

- (void)selectLine:(id)sender
{
    NSRange a = line_at(self, _sel.location, NO, NULL);
    NSRange b = _sel.length ? line_at(self, NSMaxRange(_sel) - 1, NO, NULL) : a;
    select_range(self, NSUnionRange(a, b), NO, NO);
}

#pragma mark - Moving

/* Where a vertical move from i lands (dir -1 up, +1 down), keeping the goal x. */
static NSUInteger
vertical(NSTextView *self, NSUInteger i, BOOL upstream, int dir, BOOL *landedUpstream)
{
    NSUInteger len = [self->_storage length];
    *landedUpstream = NO;
    NSRect lf;
    NSRange line = line_at(self, i, upstream, &lf);
    if (!self->_t.hasGoal) {
        self->_goalX = x_in_line(self, i, line);
        self->_t.hasGoal = YES;
    }
    NSRect target;
    NSRange tl;
    if (dir < 0) {
        if (line.location == 0)
            return 0;
        tl = line_at(self, line.location - 1, NO, &target);
        if (NSMaxRange(tl) > line.location) /* a hard break: the line before ends at the newline */
            tl = line_at(self, line.location - 1, NO, &target);
    } else {
        NSUInteger next = NSMaxRange(line);
        if (line.length == 0 || next >= len) {
            if (next >= len && line.length && [[NSCharacterSet newlineCharacterSet] characterIsMember:[[self->_storage string] characterAtIndex:len - 1]])
                return len; /* onto the extra line */
            return len;
        }
        tl = line_at(self, next, NO, &target);
    }
    return index_in_line(self, tl, target, self->_goalX, landedUpstream);
}

/* The page's height for page moves: the visible part of the view. */
static CGFloat
page_height(NSTextView *self)
{
    NSRect v = [self visibleRect];
    CGFloat h = NSHeight(v);
    if (h <= 0 || h > 1e6)
        h = NSHeight([self bounds]);
    return MAX(h, 1);
}

static NSUInteger
page(NSTextView *self, NSUInteger i, BOOL upstream, int dir, BOOL *landedUpstream)
{
    NSRect c = caret_rect(self, i, upstream);
    if (!self->_t.hasGoal) {
        self->_goalX = NSMinX(c) - [self textContainerOrigin].x;
        self->_t.hasGoal = YES;
    }
    *landedUpstream = NO;
    CGFloat y = NSMidY(c) + dir * page_height(self);
    NSPoint o = [self textContainerOrigin];
    NSUInteger r = [self characterIndexForInsertionAtPoint:NSMakePoint(self->_goalX + o.x, y)];
    if (y < 0)
        return 0;
    return r;
}

typedef NS_ENUM(int, MoveKind) {
    M_LEFT, M_RIGHT, M_UP, M_DOWN, M_WORD_LEFT, M_WORD_RIGHT, M_LINE_START, M_LINE_END, M_PARA_START, M_PARA_END,
    M_DOC_START, M_DOC_END, M_PARA_BACK, M_PARA_FORWARD, M_PAGE_UP, M_PAGE_DOWN,
};

/* One step of a move from index i (relative kinds) or the boundary (the others). */
static NSUInteger
step(NSTextView *self, MoveKind kind, NSUInteger i, BOOL upstream, BOOL *landedUpstream)
{
    NSString *s = [self->_storage string];
    NSUInteger len = [s length];
    *landedUpstream = NO;
    switch (kind) {
    case M_LEFT:
        return i > 0 ? composed(self, i - 1).location : 0;
    case M_RIGHT:
        return i < len ? NSMaxRange(composed(self, i)) : len;
    case M_UP:
        return vertical(self, i, upstream, -1, landedUpstream);
    case M_DOWN:
        return vertical(self, i, upstream, 1, landedUpstream);
    case M_PAGE_UP:
        return page(self, i, upstream, -1, landedUpstream);
    case M_PAGE_DOWN:
        return page(self, i, upstream, 1, landedUpstream);
    case M_WORD_LEFT:
        return word_start(s, i);
    case M_WORD_RIGHT:
        return word_end(s, i);
    case M_LINE_START:
        return line_start(self, i, upstream);
    case M_LINE_END:
        return line_end(self, i, upstream, landedUpstream);
    case M_PARA_START:
        return paragraph_start(self, i);
    case M_PARA_END:
        return paragraph_end(self, i);
    case M_PARA_BACK: {
        NSUInteger a = paragraph_start(self, i);
        if (a == i && i > 0)
            a = paragraph_start(self, i - 1);
        return a;
    }
    case M_PARA_FORWARD:
        return i >= len ? len : NSMaxRange(paragraph_range(s, NSMakeRange(i, 0)));
    case M_DOC_START:
        return 0;
    case M_DOC_END:
        return len;
    }
    return i;
}

static BOOL
is_vertical(MoveKind k)
{
    return k == M_UP || k == M_DOWN || k == M_PAGE_UP || k == M_PAGE_DOWN;
}

static BOOL
is_backward(MoveKind k)
{
    return k == M_LEFT || k == M_UP || k == M_WORD_LEFT || k == M_LINE_START || k == M_PARA_START || k == M_DOC_START ||
           k == M_PARA_BACK || k == M_PAGE_UP;
}

static BOOL
is_boundary(MoveKind k)
{
    return k == M_LINE_START || k == M_LINE_END || k == M_PARA_START || k == M_PARA_END || k == M_DOC_START ||
           k == M_DOC_END;
}

/* A plain move: the caret goes, the selection collapses. */
static void
move_caret(NSTextView *self, MoveKind kind)
{
    if (!self->_t.selectable)
        return;
    NSRange sel = self->_sel;
    BOOL upstream = self->_affinity == NSSelectionAffinityUpstream, landed = NO;
    NSUInteger to;
    BOOL keepGoal = is_vertical(kind);
    if (!keepGoal)
        self->_t.hasGoal = NO;
    if (sel.length && (kind == M_LEFT || kind == M_RIGHT)) {
        to = kind == M_LEFT ? sel.location : NSMaxRange(sel);
    } else if (sel.length && is_vertical(kind)) {
        /* from the start's x, on the start's line (up) or the line the selection ends on (down) */
        BOOL back = is_backward(kind);
        NSRange line = line_at(self, sel.location, NO, NULL);
        self->_goalX = x_in_line(self, sel.location, line);
        self->_t.hasGoal = YES;
        to = step(self, kind, back ? sel.location : NSMaxRange(sel), !back, &landed);
        keepGoal = NO;
    } else if (sel.length) {
        BOOL back = is_backward(kind);
        NSUInteger from = back ? sel.location : NSMaxRange(sel);
        /* the end of a selection belongs to the line its last character is on */
        to = step(self, kind, from, !back, &landed);
    } else {
        to = step(self, kind, sel.location, upstream, &landed);
    }
    self->_movingSide = SIDE_UNKNOWN;
    select_range(self, NSMakeRange(to, 0), landed, keepGoal);
}

/* Extending the selection: see the comment at the top. */
static void
extend_selection(NSTextView *self, MoveKind kind)
{
    if (!self->_t.selectable)
        return;
    NSRange sel = self->_sel;
    BOOL keepGoal = is_vertical(kind), landed = NO;
    if (!keepGoal)
        self->_t.hasGoal = NO;
    BOOL back = is_backward(kind);
    if (is_boundary(kind)) {
        NSRange r;
        int side = self->_movingSide;
        if (back) {
            NSUInteger a = step(self, kind, sel.location, NO, &landed);
            a = MIN(a, sel.location);
            r = NSMakeRange(a, NSMaxRange(sel) - a);
            if (!sel.length)
                side = SIDE_START;
        } else {
            NSUInteger b = step(self, kind, NSMaxRange(sel), sel.length > 0, &landed);
            b = MAX(b, NSMaxRange(sel));
            r = NSMakeRange(sel.location, b - sel.location);
            if (!sel.length)
                side = SIDE_END;
        }
        self->_movingSide = side;
        select_range(self, r, landed, NO);
        self->_movingSide = side;
        return;
    }
    NSUInteger anchor, moving;
    if (!sel.length) {
        anchor = moving = sel.location;
    } else if (self->_movingSide == SIDE_END || (self->_movingSide == SIDE_UNKNOWN && !back)) {
        anchor = sel.location;
        moving = NSMaxRange(sel);
    } else {
        anchor = NSMaxRange(sel);
        moving = sel.location;
    }
    BOOL upstream = sel.length ? (moving == NSMaxRange(sel)) : self->_affinity == NSSelectionAffinityUpstream;
    NSUInteger to = step(self, kind, moving, upstream, &landed);
    BOOL stops = kind == M_WORD_LEFT || kind == M_WORD_RIGHT || kind == M_PARA_BACK || kind == M_PARA_FORWARD;
    if (stops && ((moving < anchor && to > anchor) || (moving > anchor && to < anchor)))
        to = anchor;
    int side = to < anchor ? SIDE_START : to > anchor ? SIDE_END : SIDE_UNKNOWN;
    NSRange r = to < anchor ? NSMakeRange(to, anchor - to) : NSMakeRange(anchor, to - anchor);
    self->_movingSide = side;
    select_range(self, r, landed, keepGoal);
    self->_movingSide = side;
}

#define MOVES(name, kind)                                         \
    -(void)name:(id)sender { move_caret(self, kind); }                 \
    -(void)name##AndModifySelection:(id)sender { extend_selection(self, kind); }

MOVES(moveLeft, M_LEFT)
MOVES(moveRight, M_RIGHT)
MOVES(moveBackward, M_LEFT)
MOVES(moveForward, M_RIGHT)
MOVES(moveUp, M_UP)
MOVES(moveDown, M_DOWN)
MOVES(moveWordLeft, M_WORD_LEFT)
MOVES(moveWordRight, M_WORD_RIGHT)
MOVES(moveWordBackward, M_WORD_LEFT)
MOVES(moveWordForward, M_WORD_RIGHT)
MOVES(moveToBeginningOfLine, M_LINE_START)
MOVES(moveToEndOfLine, M_LINE_END)
MOVES(moveToLeftEndOfLine, M_LINE_START)
MOVES(moveToRightEndOfLine, M_LINE_END)
MOVES(moveToBeginningOfParagraph, M_PARA_START)
MOVES(moveToEndOfParagraph, M_PARA_END)
MOVES(moveToBeginningOfDocument, M_DOC_START)
MOVES(moveToEndOfDocument, M_DOC_END)
MOVES(moveParagraphBackward, M_PARA_BACK)
MOVES(moveParagraphForward, M_PARA_FORWARD)
MOVES(pageUp, M_PAGE_UP)
MOVES(pageDown, M_PAGE_DOWN)
#undef MOVES

#pragma mark - Scrolling

- (void)scrollRangeToVisible:(NSRange)range
{
    range = clamp_range(self, range);
    NSRect r;
    if (!range.length) {
        r = caret_rect(self, range.location, _affinity == NSSelectionAffinityUpstream);
    } else {
        r = [_lm boundingRectForGlyphRange:range inTextContainer:_container];
        NSPoint o = [self textContainerOrigin];
        r = NSOffsetRect(r, o.x, o.y);
    }
    r.size.width = MAX(r.size.width, 1);
    [self scrollRectToVisible:r];
}

static NSScrollView *
scroll_view(NSTextView *self)
{
    return [self enclosingScrollView];
}

- (void)scrollPageUp:(id)sender { [scroll_view(self) scrollPageUp:sender]; }
- (void)scrollPageDown:(id)sender { [scroll_view(self) scrollPageDown:sender]; }
- (void)scrollLineUp:(id)sender { [scroll_view(self) scrollLineUp:sender]; }
- (void)scrollLineDown:(id)sender { [scroll_view(self) scrollLineDown:sender]; }
- (void)scrollToBeginningOfDocument:(id)sender { [self scrollRectToVisible:NSMakeRect(0, 0, 1, 1)]; }
- (void)scrollToEndOfDocument:(id)sender
{
    NSRect b = [self bounds];
    [self scrollRectToVisible:NSMakeRect(0, NSMaxY(b) - 1, 1, 1)];
}

- (void)centerSelectionInVisibleArea:(id)sender
{
    NSClipView *clip = (NSClipView *)[self superview];
    if (![clip isKindOfClass:[NSClipView class]])
        return;
    NSRect c = caret_rect(self, _sel.location, _affinity == NSSelectionAffinityUpstream);
    NSRect v = [clip bounds];
    NSPoint p = [clip convertPoint:NSMakePoint(NSMidX(c), NSMidY(c)) fromView:self];
    NSPoint o = NSMakePoint(v.origin.x, p.y - NSHeight(v) / 2);
    [clip scrollToPoint:[clip constrainScrollPoint:o]];
}

#pragma mark - Drawing

- (void)drawViewBackgroundInRect:(NSRect)rect
{
    if (!_t.drawsBackground)
        return;
    NSColor *c = [self backgroundColor];
    /* printed, the system's text background is the paper's white, as it is on macOS (Finch's
       on screen is Fieldwork's paper tone) */
    if (![NSGraphicsContext currentContextDrawingToScreen] && [c isEqual:[NSColor textBackgroundColor]])
        c = [NSColor whiteColor];
    [c setFill];
    NSRectFillUsingOperation(rect, NSCompositingOperationSourceOver);
}

- (void)drawInsertionPointInRect:(NSRect)rect color:(NSColor *)color turnedOn:(BOOL)flag
{
    if (!flag)
        return;
    [color setFill];
    NSRectFill(rect);
}

- (BOOL)shouldDrawInsertionPoint
{
    return _t.selectable && _t.editable;
}

static BOOL
is_active(NSTextView *self)
{
    NSWindow *w = [self window];
    return w && [w firstResponder] == self && [w isKeyWindow];
}

char FinchTextDropIndexKey;
static char pending_drag_key;

- (void)drawRect:(NSRect)rect
{
    [self drawViewBackgroundInRect:rect];
    NSPoint o = [self textContainerOrigin];
    NSRect inContainer = NSOffsetRect(rect, -o.x, -o.y);
    if (_sel.length && _t.selectable) {
        NSUInteger n = 0;
        NSRectArray rects = [_lm rectArrayForCharacterRange:_sel withinSelectedCharacterRange:_sel
                                            inTextContainer:_container rectCount:&n];
        NSColor *c = is_active(self) ? ([self selectedTextAttributes][NSBackgroundColorAttributeName]
                                            ?: [NSColor selectedTextBackgroundColor])
                                     : [NSColor unemphasizedSelectedTextBackgroundColor];
        [c setFill];
        for (NSUInteger i = 0; i < n; i++)
            NSRectFillUsingOperation(NSOffsetRect(rects[i], o.x, o.y), NSCompositingOperationSourceOver);
    }
    /* As Apple's, text blocks and tables are TextKit 1's: a text view holding them switches to it. */
    if (_tlm && has_text_blocks(_storage))
        [self _finchSwitchToTextKit1];
    if (_tlm) {
        /* TextKit 2: the viewport's layout fragments draw themselves. */
        [[_tlm textViewportLayoutController] layoutViewport];
        CGContextRef cg = [[NSGraphicsContext currentContext] CGContext];
        static int tracePrint = -1;
        if (tracePrint < 0)
            tracePrint = getenv("FINCH_TRACE_PRINT") != NULL;
        __block int seen = 0, drawn = 0;
        [_tlm enumerateTextLayoutFragmentsFromLocation:nil
                                               options:NSTextLayoutFragmentEnumerationOptionsEnsuresLayout
                                            usingBlock:^BOOL(NSTextLayoutFragment *f) {
                                              CGRect fr = [f layoutFragmentFrame];
                                              seen++;
                                              if (CGRectGetMinY(fr) >= NSMaxY(inContainer))
                                                  return NO;
                                              if (CGRectGetMaxY(fr) > NSMinY(inContainer)) {
                                                  [f drawAtPoint:CGPointMake(o.x + fr.origin.x, o.y + fr.origin.y) inContext:cg];
                                                  drawn++;
                                              }
                                              return YES;
                                            }];
        if (tracePrint && ![NSGraphicsContext currentContextDrawingToScreen])
            fprintf(stderr, "print: text view drew %d of %d fragments in %s (container %s, context %p)\n", drawn, seen,
                    NSStringFromRect(inContainer).UTF8String, NSStringFromSize([_container size]).UTF8String, cg);
    } else {
        NSRange glyphs = [_lm glyphRangeForBoundingRect:inContainer inTextContainer:_container];
        if (glyphs.length) {
            [_lm drawBackgroundForGlyphRange:glyphs atPoint:o];
            [_lm drawGlyphsForGlyphRange:glyphs atPoint:o];
        }
    }
    if (!_sel.length && [self shouldDrawInsertionPoint] && is_active(self) && _t.caretOn) {
        NSRect c = caret_rect(self, _sel.location, _affinity == NSSelectionAffinityUpstream);
        if (NSIntersectsRect(c, rect))
            [self drawInsertionPointInRect:c color:[self insertionPointColor] turnedOn:YES];
    }
    /* where a drag over the view would drop (NSTextViewMore.m sets it) */
    NSNumber *drop = objc_getAssociatedObject(self, &FinchTextDropIndexKey);
    if (drop) {
        NSRect c = caret_rect(self, [drop unsignedIntegerValue], NO);
        if (NSIntersectsRect(c, rect))
            [self drawInsertionPointInRect:c color:[self insertionPointColor] turnedOn:YES];
    }
}

#pragma mark - The insertion point's blinking

- (void)_finchBlink:(NSTimer *)timer
{
    _t.caretOn = !_t.caretOn;
    if (!_sel.length)
        [self setNeedsDisplayInRect:NSInsetRect(caret_rect(self, _sel.location, _affinity == NSSelectionAffinityUpstream),
                                                -1, 0)];
}

static void
stop_blinking(NSTextView *self)
{
    [self->_blink invalidate];
    [self->_blink release];
    self->_blink = nil;
}

static void
start_blinking(NSTextView *self)
{
    stop_blinking(self);
    self->_t.caretOn = YES;
    if (![self window])
        return;
    self->_blink = [[NSTimer timerWithTimeInterval:0.5 target:self selector:@selector(_finchBlink:) userInfo:nil
                                           repeats:YES] retain];
    [[NSRunLoop currentRunLoop] addTimer:self->_blink forMode:NSRunLoopCommonModes];
}

- (void)updateInsertionPointStateAndRestartTimer:(BOOL)restart
{
    _t.caretOn = YES;
    if (restart && is_first_responder(self))
        start_blinking(self);
    [self setNeedsDisplay:YES];
}

- (void)viewWillMoveToWindow:(NSWindow *)window
{
    if (!window)
        stop_blinking(self);
    [super viewWillMoveToWindow:window];
}

#pragma mark - First responder

- (BOOL)acceptsFirstResponder { return _t.selectable; }
- (BOOL)needsPanelToBecomeKey { return _t.editable; }
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }

- (BOOL)becomeFirstResponder
{
    if (!_t.selectable)
        return NO;
    if (_t.editable)
        start_blinking(self);
    [self setNeedsDisplay:YES];
    return YES;
}

- (BOOL)resignFirstResponder
{
    /* (a control is told that its field editor is done even when nothing was typed) */
    if (!end_editing(self, NSTextMovementOther, _t.fieldEditor && !_t.ending))
        return NO;
    [self unmarkText]; /* (what was being composed is the text's now) */
    stop_blinking(self);
    [self setNeedsDisplay:YES];
    return YES;
}

#pragma mark - Mouse and keys

/* The character whose glyph is under a point (in the view), or NSNotFound. */
- (NSUInteger)_finchCharacterAt:(NSPoint)p
{
    NSUInteger n = [[self textStorage] length], i = [self characterIndexForInsertionAtPoint:p];
    if (![self window])
        return NSNotFound;
    for (NSUInteger k = i ? i - 1 : 0; k <= i && k < n; k++) {
        NSRect r = [self firstRectForCharacterRange:NSMakeRange(k, 1) actualRange:NULL];
        if (NSMouseInRect(p, [self convertRect:[[self window] convertRectFromScreen:r] fromView:nil], [self isFlipped]))
            return k;
    }
    return NSNotFound;
}

/* The I-beam over text that can be selected, the link attributes' cursor over a link, and the
   arrow over the selection (which can be dragged) and where there's nothing to select. */
- (void)_finchSetCursorFor:(NSEvent *)event
{
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    NSUInteger i = [self _finchCharacterAt:p];
    NSCursor *cursor = _t.selectable ? [NSCursor IBeamCursor] : [NSCursor arrowCursor];
    if (i != NSNotFound) {
        if ([[self textStorage] attribute:NSLinkAttributeName atIndex:i effectiveRange:NULL])
            cursor = [self linkTextAttributes][NSCursorAttributeName] ?: [NSCursor pointingHandCursor];
        else if (_t.selectable && NSLocationInRange(i, _sel))
            cursor = [NSCursor arrowCursor];
    }
    if (cursor != [NSCursor currentCursor])
        [cursor set];
}

- (void)updateTrackingAreas
{
    [super updateTrackingAreas];
    for (NSTrackingArea *a in [self trackingAreas])
        if ([a owner] == self && ([a options] & NSTrackingCursorUpdate) && ([a options] & NSTrackingInVisibleRect))
            return;
    [self addTrackingArea:[[[NSTrackingArea alloc]
                              initWithRect:NSZeroRect
                                   options:NSTrackingMouseEnteredAndExited | NSTrackingMouseMoved | NSTrackingCursorUpdate |
                                           NSTrackingActiveInKeyWindow | NSTrackingInVisibleRect
                                     owner:self userInfo:nil] autorelease]];
}

- (void)cursorUpdate:(NSEvent *)event { [self _finchSetCursorFor:event]; }

/* The tip of the text under the pointer: its tool tip attribute, or where a link goes. */
- (void)_finchTipFor:(NSEvent *)event
{
    NSUInteger i = event ? [self _finchCharacterAt:[self convertPoint:[event locationInWindow] fromView:nil]] : NSNotFound;
    NSString *tip = nil;
    NSRange r = {0, 0};
    if (i != NSNotFound) {
        NSTextStorage *text = [self textStorage];
        NSRange all = NSMakeRange(0, [text length]);
        tip = [text attribute:NSToolTipAttributeName atIndex:i longestEffectiveRange:&r inRange:all];
        id link = tip || _t.noLinkTips ? nil : [text attribute:NSLinkAttributeName atIndex:i longestEffectiveRange:&r inRange:all];
        if (link)
            tip = [link isKindOfClass:[NSURL class]] ? [link absoluteString] : [link description];
    }
    [[NSToolTipManager sharedToolTipManager] _finchPointerOver:tip key:[NSValue valueWithRange:r] inView:self];
}

- (void)mouseEntered:(NSEvent *)event { [self _finchTipFor:event]; }
- (void)mouseExited:(NSEvent *)event { [self _finchTipFor:nil]; }

/* (only while the text has the cursor: a view over it may have set its own) */
- (void)mouseMoved:(NSEvent *)event
{
    if ([[[self window] contentView] hitTest:[[[[self window] contentView] superview] convertPoint:[event locationInWindow] fromView:nil]] == self) {
        [self _finchSetCursorFor:event];
        [self _finchTipFor:event];
    }
}

- (void)mouseDown:(NSEvent *)event
{
    if (!_t.selectable) {
        [super mouseDown:event];
        return;
    }
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    NSUInteger i = [self characterIndexForInsertionAtPoint:p];
    NSInteger clicks = [event clickCount];
    /* a press inside the selection may be a drag of it: decided when the mouse moves */
    if (clicks == 1 && _sel.length && !([event modifierFlags] & NSEventModifierFlagShift) && i > _sel.location && i < NSMaxRange(_sel)) {
        objc_setAssociatedObject(self, &pending_drag_key, @[ [NSValue valueWithPoint:p], @(i) ], OBJC_ASSOCIATION_RETAIN);
        return;
    }
    _granularity = clicks >= 3 ? NSSelectByParagraph : clicks == 2 ? NSSelectByWord : NSSelectByCharacter;
    NSRange unit = [self selectionRangeForProposedRange:NSMakeRange(i, 0) granularity:_granularity];
    if (([event modifierFlags] & NSEventModifierFlagShift) && clicks == 1) {
        /* extend from the far end of the selection */
        NSUInteger a = i < _sel.location ? NSMaxRange(_sel) : _sel.location;
        unit = NSMakeRange(a, 0);
    }
    _dragUnit = unit;
    _t.dragging = YES;
    _t.hasGoal = NO;
    _movingSide = SIDE_UNKNOWN;
    NSRange r = NSUnionRange(unit, [self selectionRangeForProposedRange:NSMakeRange(i, 0) granularity:_granularity]);
    if (_granularity == NSSelectByCharacter)
        r = i < unit.location ? NSMakeRange(i, unit.location - i) : NSMakeRange(unit.location, i - unit.location);
    [self setSelectedRange:r affinity:NSSelectionAffinityDownstream stillSelecting:YES];
    _t.caretOn = YES;
}

- (void)mouseDragged:(NSEvent *)event
{
    NSArray *pending = objc_getAssociatedObject(self, &pending_drag_key);
    if (pending) {
        NSPoint start = [pending[0] pointValue], p = [self convertPoint:[event locationInWindow] fromView:nil];
        if (hypot(p.x - start.x, p.y - start.y) >= 3) {
            objc_setAssociatedObject(self, &pending_drag_key, nil, OBJC_ASSOCIATION_RETAIN);
            [self dragSelectionWithEvent:event offset:NSZeroSize slideBack:YES];
        }
        return;
    }
    if (!_t.dragging)
        return;
    [self autoscroll:event];
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    NSUInteger i = [self characterIndexForInsertionAtPoint:p];
    NSRange r;
    if (_granularity == NSSelectByCharacter) {
        NSUInteger a = _dragUnit.location;
        r = i < a ? NSMakeRange(i, a - i) : NSMakeRange(a, i - a);
    } else {
        NSRange u = [self selectionRangeForProposedRange:NSMakeRange(i, 0) granularity:_granularity];
        r = NSUnionRange(_dragUnit, u);
    }
    [self setSelectedRange:r affinity:NSSelectionAffinityDownstream stillSelecting:YES];
}

- (void)mouseUp:(NSEvent *)event
{
    NSArray *pending = objc_getAssociatedObject(self, &pending_drag_key);
    if (pending) {
        /* (pressed and released without a drag: a click there) */
        objc_setAssociatedObject(self, &pending_drag_key, nil, OBJC_ASSOCIATION_RETAIN);
        [self setSelectedRange:NSMakeRange([pending[1] unsignedIntegerValue], 0)];
        return;
    }
    if (!_t.dragging)
        return;
    _t.dragging = NO;
    [self setSelectedRange:_sel affinity:_affinity stillSelecting:NO];
    if (!_sel.length && [event clickCount] == 1) {
        /* a click on a link follows it */
        NSUInteger i = [self _finchCharacterAt:[self convertPoint:[event locationInWindow] fromView:nil]];
        id link = i == NSNotFound ? nil : [[self textStorage] attribute:NSLinkAttributeName atIndex:i effectiveRange:NULL];
        if (link)
            [self clickedOnLink:link atIndex:i];
    }
    if (is_first_responder(self) && _t.editable)
        start_blinking(self);
}

- (void)keyDown:(NSEvent *)event
{
    if (!_t.selectable) {
        [super keyDown:event];
        return;
    }
    [self interpretKeyEvents:@[ event ]];
    if (is_first_responder(self) && _t.editable)
        start_blinking(self);
}

/* With no menu to give them, the standard editing equivalents. */
- (BOOL)performKeyEquivalent:(NSEvent *)event
{
    if (!is_first_responder(self))
        return [super performKeyEquivalent:event];
    /* the menu's own equivalents first: once it has performed one, the event is
     * done (returning NO would have the application perform it again) */
    if ([[NSApp mainMenu] performKeyEquivalent:event])
        return YES;
    NSEventModifierFlags m = [event modifierFlags] & (NSEventModifierFlagCommand | NSEventModifierFlagShift |
                                                      NSEventModifierFlagOption | NSEventModifierFlagControl);
    NSString *k = [event charactersIgnoringModifiers];
    if (!(m & NSEventModifierFlagCommand) || [k length] != 1)
        return [super performKeyEquivalent:event];
    unichar c = [[k lowercaseString] characterAtIndex:0];
    BOOL shift = (m & NSEventModifierFlagShift) != 0;
    if (m & (NSEventModifierFlagOption | NSEventModifierFlagControl))
        return [super performKeyEquivalent:event];
    switch (c) {
    case 'x':
        [self cut:self];
        return YES;
    case 'c':
        [self copy:self];
        return YES;
    case 'v':
        [self paste:self];
        return YES;
    case 'a':
        [self selectAll:self];
        return YES;
    case 'z':
        if (shift)
            [[self undoManager] redo];
        else
            [[self undoManager] undo];
        return YES;
    }
    return [super performKeyEquivalent:event];
}

- (BOOL)validateUserInterfaceItem:(id<NSValidatedUserInterfaceItem>)item
{
    SEL a = [item action];
    if (a == @selector(cut:) || a == @selector(delete:))
        return _t.editable && _sel.length;
    if (a == @selector(copy:))
        return _sel.length > 0;
    if (a == @selector(paste:) || a == @selector(pasteAsPlainText:) || a == @selector(pasteAsRichText:))
        return _t.editable && [[NSPasteboard generalPasteboard] availableTypeFromArray:[self readablePasteboardTypes]];
    if (a == @selector(undo:))
        return [[self undoManager] canUndo];
    if (a == @selector(redo:))
        return [[self undoManager] canRedo];
    return [self respondsToSelector:a];
}

- (BOOL)validateMenuItem:(NSMenuItem *)item { return [self validateUserInterfaceItem:(id)item]; }

#pragma mark - The pasteboard

/* As Apple's: the old type names, rich text first in a rich text view (RTFD too when the
   selection holds attachments it takes), plain text first in a plain one; nothing to write without a selection.
   Writing stores the modern types, which the pasteboard also offers under the old names. */
- (NSArray<NSPasteboardType> *)writablePasteboardTypes
{
    if (!_sel.length)
        return @[];
    if (!_t.rich)
        return @[ NSStringPboardType ];
    BOOL attachments = _t.imports && [[[_storage string] substringWithRange:_sel] rangeOfString:[NSString stringWithFormat:@"%C", (unichar)NSAttachmentCharacter]].location != NSNotFound;
    return attachments ? @[ NSRTFDPboardType, NSRTFPboardType, NSStringPboardType ] : @[ NSRTFPboardType, NSStringPboardType ];
}

- (NSArray<NSPasteboardType> *)readablePasteboardTypes
{
    NSArray *rest = @[ NSHTMLPboardType, @"WebURLsWithTitlesPboardType", NSPasteboardTypeURL, NSURLPboardType ];
    NSArray *tail = @[ NSFilenamesPboardType, NSColorPboardType, NSFontPboardType, NSRulerPboardType ];
    if (!_t.rich)
        return [[@[ NSStringPboardType, NSRTFPboardType, NSRTFDPboardType ] arrayByAddingObjectsFromArray:rest] arrayByAddingObjectsFromArray:tail];
    return [[[@[ NSRTFPboardType, NSRTFDPboardType ] arrayByAddingObjectsFromArray:rest] arrayByAddingObjectsFromArray:@[ NSStringPboardType ]]
        arrayByAddingObjectsFromArray:tail];
}

- (NSPasteboardType)preferredPasteboardTypeFromArray:(NSArray<NSPasteboardType> *)availableTypes
                         restrictedToTypesFromArray:(NSArray<NSPasteboardType> *)allowedTypes
{
    for (NSString *t in [self readablePasteboardTypes])
        if ([availableTypes containsObject:t] && (!allowedTypes || [allowedTypes containsObject:t]))
            return t;
    return nil;
}

/* The modern type an old pasteboard name stands for. */
static NSPasteboardType
modern_pasteboard_type(NSPasteboardType type)
{
    if ([type isEqualToString:NSStringPboardType])
        return NSPasteboardTypeString;
    if ([type isEqualToString:NSRTFPboardType])
        return NSPasteboardTypeRTF;
    if ([type isEqualToString:NSRTFDPboardType])
        return NSPasteboardTypeRTFD;
    if ([type isEqualToString:NSHTMLPboardType])
        return NSPasteboardTypeHTML;
    return type;
}

/* The selection in one pasteboard form, or nil. */
static id
selection_for_type(NSTextView *self, NSPasteboardType type)
{
    NSRange r = self->_sel;
    NSString *t = modern_pasteboard_type(type);
    if ([t isEqualToString:NSPasteboardTypeString])
        return [[self->_storage string] substringWithRange:r];
    if ([t isEqualToString:NSPasteboardTypeRTF])
        return [self->_storage RTFFromRange:r documentAttributes:@{}];
    if ([t isEqualToString:NSPasteboardTypeRTFD])
        return [self->_storage RTFDFromRange:r documentAttributes:@{}];
    return nil;
}

static BOOL
write_selection(NSTextView *self, NSPasteboard *pboard, NSPasteboardType type)
{
    id value = selection_for_type(self, type);
    NSPasteboardType t = modern_pasteboard_type(type);
    if ([value isKindOfClass:[NSString class]])
        return [pboard setString:value forType:t];
    return value ? [pboard setData:value forType:t] : NO;
}

- (BOOL)writeSelectionToPasteboard:(NSPasteboard *)pboard type:(NSPasteboardType)type
{
    if (!_sel.length)
        return NO;
    NSPasteboardType t = modern_pasteboard_type(type);
    if (![[pboard types] containsObject:type] && ![[pboard types] containsObject:t])
        return NO;
    return write_selection(self, pboard, type);
}

- (BOOL)writeSelectionToPasteboard:(NSPasteboard *)pboard types:(NSArray<NSPasteboardType> *)types
{
    if (!_sel.length)
        return NO;
    NSMutableArray *declared = [NSMutableArray array];
    for (NSString *t in types)
        if (selection_for_type(self, t) && ![declared containsObject:modern_pasteboard_type(t)])
            [declared addObject:modern_pasteboard_type(t)];
    if (![declared count])
        return NO;
    [pboard declareTypes:declared owner:nil];
    BOOL wrote = NO;
    for (NSString *t in declared)
        wrote = write_selection(self, pboard, t) || wrote;
    return wrote;
}

/* Text from a pasteboard form: rich forms as attributed strings (a plain view keeps their
   characters), file names and URLs as their text. */
static id
text_from_pasteboard(NSTextView *self, NSPasteboard *pboard, NSPasteboardType type)
{
    NSString *t = modern_pasteboard_type(type);
    NSData *data = nil;
    if ([t isEqualToString:NSPasteboardTypeRTF] || [t isEqualToString:NSPasteboardTypeRTFD] || [t isEqualToString:NSPasteboardTypeHTML]) {
        data = [pboard dataForType:t] ?: [pboard dataForType:type];
        if (!data)
            return nil;
        NSString *doc = [t isEqualToString:NSPasteboardTypeRTF] ? NSRTFTextDocumentType
                      : [t isEqualToString:NSPasteboardTypeRTFD] ? NSRTFDTextDocumentType
                                                                  : NSHTMLTextDocumentType;
        NSAttributedString *a = [[[NSAttributedString alloc] initWithData:data options:@{NSDocumentTypeDocumentOption : doc}
                                                       documentAttributes:NULL error:NULL] autorelease];
        return self->_t.rich ? (id)a : (id)[a string];
    }
    if ([type isEqualToString:NSFilenamesPboardType]) {
        id names = [pboard propertyListForType:type];
        return [names isKindOfClass:[NSArray class]] ? [names componentsJoinedByString:@"\n"] : nil;
    }
    if ([type isEqualToString:NSColorPboardType] || [type isEqualToString:NSFontPboardType] || [type isEqualToString:NSRulerPboardType])
        return nil;
    return [pboard stringForType:t] ?: [pboard stringForType:type];
}

- (BOOL)readSelectionFromPasteboard:(NSPasteboard *)pboard type:(NSPasteboardType)type
{
    if (!_t.editable)
        return NO;
    id text = text_from_pasteboard(self, pboard, type);
    if (!text)
        return NO;
    return insert(self, text, _sel, @"Paste");
}

- (BOOL)readSelectionFromPasteboard:(NSPasteboard *)pboard
{
    for (NSString *t in [self readablePasteboardTypes])
        if ([pboard availableTypeFromArray:@[ t ]] && [self readSelectionFromPasteboard:pboard type:t])
            return YES;
    return NO;
}

- (void)copy:(id)sender
{
    if (!_sel.length)
        return;
    [self writeSelectionToPasteboard:[NSPasteboard generalPasteboard] types:[self writablePasteboardTypes]];
}

- (void)cut:(id)sender
{
    if (!_sel.length || !_t.editable)
        return;
    [self copy:sender];
    delete_range(self, _sel, @"Cut");
}

- (void)paste:(id)sender { [self readSelectionFromPasteboard:[NSPasteboard generalPasteboard]]; }

- (void)pasteAsPlainText:(id)sender
{
    NSPasteboard *pb = [NSPasteboard generalPasteboard];
    NSString *s = [pb stringForType:NSPasteboardTypeString];
    if (!s) {
        id rich = nil;
        for (NSString *t in @[ NSPasteboardTypeRTFD, NSPasteboardTypeRTF, NSPasteboardTypeHTML ])
            if ((rich = text_from_pasteboard(self, pb, t)))
                break;
        s = [rich isKindOfClass:[NSAttributedString class]] ? [rich string] : rich;
    }
    if (s && _t.editable)
        insert(self, s, _sel, @"Paste");
}

- (void)pasteAsRichText:(id)sender { [self readSelectionFromPasteboard:[NSPasteboard generalPasteboard]]; }

- (id)validRequestorForSendType:(NSPasteboardType)sendType returnType:(NSPasteboardType)returnType
{
    return [super validRequestorForSendType:sendType returnType:returnType];
}

#pragma mark - NSTextInputClient

- (BOOL)hasMarkedText { return _marked.location != NSNotFound && _marked.length > 0; }
- (NSRange)markedRange { return [self hasMarkedText] ? _marked : NSMakeRange(NSNotFound, 0); }

- (void)setMarkedText:(id)string selectedRange:(NSRange)selectedRange replacementRange:(NSRange)replacementRange
{
    if (!_t.editable)
        return;
    NSString *plain = [string isKindOfClass:[NSAttributedString class]] ? [string string] : string;
    NSRange r = replacementRange.location != NSNotFound ? clamp_range(self, replacementRange)
                : [self hasMarkedText]                     ? _marked
                                                           : _sel;
    if (![self shouldChangeTextInRange:r replacementString:plain])
        return;
    NSMutableDictionary *attrs = [[_typing mutableCopy] autorelease];
    [attrs addEntriesFromDictionary:[self markedTextAttributes]];
    NSAttributedString *a = [[[NSAttributedString alloc] initWithString:plain ?: @"" attributes:attrs] autorelease];
    NSRange sel = NSMakeRange(r.location + MIN(selectedRange.location, [plain length]), selectedRange.length);
    replace(self, r, a, @"Typing", sel);
    _marked = [plain length] ? NSMakeRange(r.location, [plain length]) : NSMakeRange(NSNotFound, 0);
    [self didChangeText];
}

- (void)setMarkedText:(id)string selectedRange:(NSRange)selectedRange
{
    [self setMarkedText:string selectedRange:selectedRange replacementRange:NSMakeRange(NSNotFound, 0)];
}

- (void)unmarkText
{
    if ([self hasMarkedText]) {
        NSRange m = clamp_range(self, _marked);
        _t.selfEdit = YES;
        for (NSString *k in [self markedTextAttributes])
            if (!_typing[k])
                [_storage removeAttribute:k range:m];
        _t.selfEdit = NO;
    }
    _marked = NSMakeRange(NSNotFound, 0);
    [self setNeedsDisplay:YES];
}

- (NSArray<NSAttributedStringKey> *)validAttributesForMarkedText { return @[]; }

- (NSAttributedString *)attributedSubstringForProposedRange:(NSRange)range actualRange:(NSRangePointer)actual
{
    range = clamp_range(self, range);
    if (actual)
        *actual = range;
    return [_storage attributedSubstringFromRange:range];
}

- (NSAttributedString *)attributedString { return _storage; }
- (CGFloat)baselineDeltaForCharacterAtIndex:(NSUInteger)index
{
    NSFont *f = [_storage length] ? [_storage attribute:NSFontAttributeName atIndex:MIN(index, [_storage length] - 1)
                                         effectiveRange:NULL]
                                  : nil;
    return [f ?: _typing[NSFontAttributeName] ascender];
}
- (NSInteger)windowLevel { return [[self window] level]; }
- (BOOL)drawsVerticallyForCharacterAtIndex:(NSUInteger)index { return NO; }

#pragma mark - Misc actions

- (void)complete:(id)sender {}
- (void)toggleContinuousSpellChecking:(id)sender { _t.continuousSpelling = !_t.continuousSpelling; }
- (void)checkSpelling:(id)sender {}
- (void)showGuessPanel:(id)sender {}
- (void)changeAttributes:(id)sender {}
- (void)changeDocumentBackgroundColor:(id)sender {}
- (void)orderFrontSpellingPanel:(id)sender {}

- (void)showFindIndicatorForRange:(NSRange)range {}
- (void)setNeedsDisplayInRect:(NSRect)rect avoidAdditionalLayout:(BOOL)flag { [self setNeedsDisplayInRect:rect]; }

#pragma mark - Archiving

- (instancetype)initWithCoder:(NSCoder *)coder
{
    self = [super initWithCoder:coder];
    if (!self)
        return nil;
    tv_defaults(self);
    NSTextContainer *tc = [coder decodeObjectForKey:@"NSTextContainer"];
    NSTextContentStorage *tcs = nil;
    if (tc && ![tc textLayoutManager]) {
        /* Nibs hold TextKit 1 objects; on macOS 26 the view comes up on TextKit 2 all the
         * same, over the decoded text storage, when its layout manager is the plain kind. */
        NSLayoutManager *lm = [tc layoutManager];
        NSTextStorage *ts = [[[lm textStorage] retain] autorelease];
        if (lm && [[lm textContainers] count] == 1 && ![lm delegate] && [lm isMemberOfClass:[NSLayoutManager class]] &&
            (!ts || [ts isKindOfClass:[NSTextStorage class]])) {
            [[lm retain] autorelease];
            [[tc retain] autorelease];
            [lm removeTextContainerAtIndex:0];
            [ts removeLayoutManager:lm];
            tcs = [[NSTextContentStorage alloc] init];
            if (ts)
                [tcs setTextStorage:ts];
            NSTextLayoutManager *tlm = [[NSTextLayoutManager alloc] init];
            [tcs addTextLayoutManager:tlm];
            [tlm setTextContainer:tc];
            [tlm release];
        }
    }
    if (tc)
        adopt(self, tc);
    else {
        NSTextContainer *fresh = new_text_kit_2_container(NSMakeSize(NSWidth([self frame]), 10000000), &tcs);
        adopt(self, fresh);
        [fresh release];
    }
    [tcs release];
    unsigned tv = (unsigned)[coder decodeIntForKey:@"NSTVFlags"];
    _t.hResizable = (tv & TV_HORIZONTALLY_RESIZABLE) != 0;
    _t.vResizable = (tv & TV_VERTICALLY_RESIZABLE) != 0;
    _minSize = [coder containsValueForKey:@"NSMinize"]   ? [coder decodeSizeForKey:@"NSMinize"]
               : [coder containsValueForKey:@"NSMinSize"] ? [coder decodeSizeForKey:@"NSMinSize"]
                                                          : [self frame].size;
    _maxSize = [coder containsValueForKey:@"NSMaxSize"] ? [coder decodeSizeForKey:@"NSMaxSize"] : [self frame].size;
    if ([coder containsValueForKey:@"NSTextContainerInset"])
        _inset = [coder decodeSizeForKey:@"NSTextContainerInset"];
    NSTextViewSharedData *shared = [coder decodeObjectForKey:@"NSSharedData"];
    if ([shared isKindOfClass:[NSTextViewSharedData class]]) {
        uint32_t f = shared->_flags;
        _t.selectable = (f & TF_SELECTABLE) != 0;
        _t.editable = (f & TF_EDITABLE) != 0;
        _t.rich = (f & TF_RICH) != 0;
        _t.imports = (f & TF_IMPORTS_GRAPHICS) != 0;
        _t.fieldEditor = (f & TF_FIELD_EDITOR) != 0;
        _t.rulerVisible = (f & TF_RULER_VISIBLE) != 0;
        _t.usesRuler = (f & TF_USES_RULER) != 0;
        _t.continuousSpelling = (f & TF_CONTINUOUS_SPELLING) != 0;
        _t.drawsBackground = (f & TF_DRAWS_BACKGROUND) != 0;
        _t.smartInsert = (f & TF_SMART_INSERT) != 0;
        _t.allowsUndo = (f & TF_ALLOWS_UNDO) != 0;
        _t.usesFontPanel = (f & TF_USES_FONT_PANEL) != 0;
        _t.findPanel = (f & TF_USES_FIND_PANEL) != 0;
        _t.documentBackground = (f & TF_DOCUMENT_BACKGROUND) != 0;
        _t.grammar = (f & TF_GRAMMAR) != 0;
        _t.imageEditing = (f & TF_IMAGE_EDITING) != 0;
        _t.quotes = (f & TF_QUOTES) != 0;
        _t.links = (f & TF_LINKS) != 0;
        _t.data = (f & TF_DATA_DETECTION) != 0;
        _t.dashes = (f & TF_DASHES) != 0;
        _t.replacement = (f & TF_REPLACEMENT) != 0;
        _t.spellingCorrection = (f & TF_SPELLING_CORRECTION) != 0;
        _t.incremental = (f & TF_INCREMENTAL_SEARCH) != 0;
        _t.inspectorBar = (f & TF_INSPECTOR_BAR) != 0;
        _background = [shared->_background retain];
        _insertionColor = [shared->_insertion retain];
        _selectedAttributes = [shared->_selected copy];
        _markedAttributes = [shared->_marked copy];
        _linkAttributes = [shared->_link copy];
        _defaultParagraphStyle = [shared->_paragraphStyle copy];
    }
    if ([_storage length]) {
        [_typing release];
        _typing = [[_storage attributesAtIndex:[_storage length] - 1 effectiveRange:NULL] copy];
    }
    _sel = NSMakeRange(0, 0);
    [self setDelegate:[coder decodeObjectForKey:@"NSDelegate"]];
    return self;
}

- (void)encodeWithCoder:(NSCoder *)coder
{
    [super encodeWithCoder:coder];
    if (_container)
        [coder encodeObject:_container forKey:@"NSTextContainer"];
    unsigned tv = (_t.hResizable ? TV_HORIZONTALLY_RESIZABLE : 0) | (_t.vResizable ? TV_VERTICALLY_RESIZABLE : 0);
    [coder encodeInt:(int)tv forKey:@"NSTVFlags"];
    [coder encodeSize:_minSize forKey:@"NSMinize"];
    [coder encodeSize:_maxSize forKey:@"NSMaxSize"];
    if (!NSEqualSizes(_inset, NSZeroSize))
        [coder encodeSize:_inset forKey:@"NSTextContainerInset"];
    NSTextViewSharedData *shared = [[NSTextViewSharedData alloc] init];
    shared->_flags = (_t.selectable ? TF_SELECTABLE : 0) | (_t.editable ? TF_EDITABLE : 0) | (_t.rich ? TF_RICH : 0) |
                     (_t.imports ? TF_IMPORTS_GRAPHICS : 0) | (_t.fieldEditor ? TF_FIELD_EDITOR : 0) |
                     (_t.rulerVisible ? TF_RULER_VISIBLE : 0) | (_t.usesRuler ? TF_USES_RULER : 0) |
                     (_t.continuousSpelling ? TF_CONTINUOUS_SPELLING : 0) |
                     (_t.drawsBackground ? TF_DRAWS_BACKGROUND : 0) | (_t.smartInsert ? TF_SMART_INSERT : 0) |
                     (_t.allowsUndo ? TF_ALLOWS_UNDO : 0) | (_t.usesFontPanel ? TF_USES_FONT_PANEL : 0);
    shared->_background = [_background retain];
    shared->_insertion = [_insertionColor retain];
    shared->_selected = [_selectedAttributes copy];
    shared->_marked = [_markedAttributes copy];
    shared->_link = [_linkAttributes copy];
    shared->_paragraphStyle = [_defaultParagraphStyle copy];
    [coder encodeObject:shared forKey:@"NSSharedData"];
    [shared release];
    if (_delegate)
        [coder encodeConditionalObject:_delegate forKey:@"NSDelegate"];
}

@end

#pragma mark - TextKit 2's viewport

@implementation NSTextView (FinchViewport)

/* The visible part of the view, in the text container's coordinates. */
- (CGRect)viewportBoundsForTextViewportLayoutController:(NSTextViewportLayoutController *)controller
{
    NSRect v = [self visibleRect];
    if (NSIsEmptyRect(v))
        v = [self bounds];
    NSPoint o = [self textContainerOrigin];
    return NSRectToCGRect(NSOffsetRect(v, -o.x, -o.y));
}

- (void)textViewportLayoutController:(NSTextViewportLayoutController *)controller
    configureRenderingSurfaceForTextLayoutFragment:(NSTextLayoutFragment *)fragment
{
}

@end

#pragma mark - The field editor

@implementation NSWindow (FinchFieldEditor)

static const void *field_editor_key = &field_editor_key;
static const void *secure_editor_key = &secure_editor_key;

- (NSText *)fieldEditor:(BOOL)createFlag forObject:(id)object
{
    id d = [self delegate];
    if ([d respondsToSelector:@selector(windowWillReturnFieldEditor:toObject:)]) {
        id fe = [d windowWillReturnFieldEditor:self toObject:object];
        if (fe)
            return fe;
    }
    /* a password's has an editor of its own, which shows bullets and gives its text to nobody */
    BOOL secure = [object isKindOfClass:[NSSecureTextField class]] || [object isKindOfClass:[NSSecureTextFieldCell class]] ||
                  ([object isKindOfClass:[NSControl class]] && [[object cell] isKindOfClass:[NSSecureTextFieldCell class]]);
    const void *key = secure ? secure_editor_key : field_editor_key;
    NSTextView *fe = objc_getAssociatedObject(self, key);
    if (!fe && createFlag) {
        fe = [[secure ? [FinchSecureTextView class] : [NSTextView class] alloc] initWithFrame:NSZeroRect];
        [fe setFieldEditor:YES];
        [fe setHorizontallyResizable:NO];
        [fe setVerticallyResizable:YES];
        [[fe textContainer] setWidthTracksTextView:NO];
        [[fe textContainer] setHeightTracksTextView:NO];
        [[fe textContainer] setSize:NSMakeSize(9000000, 9000000)];
        [[fe textContainer] setLineFragmentPadding:2];
        objc_setAssociatedObject(self, key, fe, OBJC_ASSOCIATION_RETAIN);
        [fe release];
    }
    return fe;
}

- (void)endEditingFor:(id)object
{
    NSResponder *first = [self firstResponder];
    if (first && (first == objc_getAssociatedObject(self, field_editor_key) || first == objc_getAssociatedObject(self, secure_editor_key)))
        [self makeFirstResponder:self];
}

@end

/*
 * macOS 15's text highlighting: the Highlight menu item (Format and context
 * menus ask NSTextView for it, as Apple's private API) and its action, which
 * marks the selection with a highlight in the chosen colour scheme.
 */
@implementation NSTextView (FinchHighlight)

+ (NSArray<NSMenuItem *> *)_textHighlightMenuItems
{
    NSMenuItem *item = [[[NSMenuItem alloc] initWithTitle:@"Highlight" action:@selector(highlight:) keyEquivalent:@""]
        autorelease];
    NSMenu *sub = [[[NSMenu alloc] initWithTitle:@""] autorelease];
    NSArray *schemes = @[
        @[ @"Accent", NSTextHighlightColorSchemeDefault ], @[], @[ @"Purple", NSTextHighlightColorSchemePurple ],
        @[ @"Pink", NSTextHighlightColorSchemePink ], @[ @"Orange", NSTextHighlightColorSchemeOrange ],
        @[ @"Mint", NSTextHighlightColorSchemeMint ], @[ @"Blue", NSTextHighlightColorSchemeBlue ]
    ];
    for (NSArray *s in schemes) {
        if (![s count]) {
            [sub addItem:[NSMenuItem separatorItem]];
            continue;
        }
        NSMenuItem *i = [[NSMenuItem alloc] initWithTitle:s[0] action:@selector(highlight:) keyEquivalent:@""];
        [i setRepresentedObject:s[1]];
        [sub addItem:i];
        [i release];
    }
    [item setSubmenu:sub];
    return @[ item ];
}

- (IBAction)highlight:(id)sender
{
    NSRange r = [self selectedRange];
    if (!r.length || ![self shouldChangeTextInRange:r replacementString:nil])
        return;
    id scheme = [sender respondsToSelector:@selector(representedObject)] ? [sender representedObject] : nil;
    NSTextStorage *s = [self textStorage];
    [s beginEditing];
    [s addAttribute:NSTextHighlightStyleAttributeName value:NSTextHighlightStyleDefault range:r];
    [s addAttribute:NSTextHighlightColorSchemeAttributeName value:scheme ?: NSTextHighlightColorSchemeDefault range:r];
    [s endEditing];
    [self didChangeText];
}

@end

/* Vertical text isn't laid out yet: views stay horizontal, as their containers do. */
@interface NSTextContainer (FinchOrientation)
- (void)setLayoutOrientation:(NSTextLayoutOrientation)o;
@end

@implementation NSTextView (FinchLayoutOrientation)
- (NSTextLayoutOrientation)layoutOrientation { return [[self textContainer] layoutOrientation]; }
- (void)setLayoutOrientation:(NSTextLayoutOrientation)o { [[self textContainer] setLayoutOrientation:o]; }
- (IBAction)changeLayoutOrientation:(id)sender
{
    [self setLayoutOrientation:(NSTextLayoutOrientation)[sender tag]];
}
- (NSRange)documentRange { return NSMakeRange(0, [[self string] length]); }
- (NSAttributedString *)attributedSubstringFromRange:(NSRange)r
{
    return [self attributedSubstringForProposedRange:r actualRange:NULL];
}
@end

#pragma mark - The layout manager's ruler support

@implementation NSLayoutManager (NSTextViewRulerSupport)

/* The paragraph's head, tail and first-line indents and its tab stops, as markers. */
- (NSArray<NSRulerMarker *> *)rulerMarkersForTextView:(NSTextView *)view paragraphStyle:(NSParagraphStyle *)style ruler:(NSRulerView *)ruler
{
    NSParagraphStyle *ps = style ?: [NSParagraphStyle defaultParagraphStyle];
    CGFloat left = ruler_left(view), width = ruler_width(view);
    NSMutableArray *markers = [NSMutableArray array];
    NSRulerMarker *m = [[[NSRulerMarker alloc] initWithRulerView:ruler markerLocation:left + [ps headIndent]
                                                           image:indent_image(NO) imageOrigin:NSMakePoint(4, 0)] autorelease];
    [m setRepresentedObject:kHeadTag];
    [markers addObject:m];
    CGFloat tail = [ps tailIndent];
    m = [[[NSRulerMarker alloc] initWithRulerView:ruler markerLocation:left + (tail > 0 ? tail : width + tail)
                                            image:indent_image(NO) imageOrigin:NSMakePoint(4, 0)] autorelease];
    [m setRepresentedObject:kTailTag];
    [markers addObject:m];
    m = [[[NSRulerMarker alloc] initWithRulerView:ruler markerLocation:left + [ps firstLineHeadIndent]
                                            image:indent_image(YES) imageOrigin:NSMakePoint(4, 0)] autorelease];
    [m setRepresentedObject:kFirstTag];
    [markers addObject:m];
    for (NSTextTab *tab in [ps tabStops]) {
        m = [[[NSRulerMarker alloc] initWithRulerView:ruler markerLocation:left + [tab location]
                                                image:tab_image() imageOrigin:NSZeroPoint] autorelease];
        [m setRepresentedObject:tab];
        [m setRemovable:YES];
        [markers addObject:m];
    }
    return markers;
}

/* The format bar: alignment and line spacing. */
- (NSView *)rulerAccessoryViewForTextView:(NSTextView *)view paragraphStyle:(NSParagraphStyle *)style ruler:(NSRulerView *)ruler
                                  enabled:(BOOL)isEnabled
{
    NSView *bar = ruler_accessory(view);
    for (NSView *v in [bar subviews])
        if ([v respondsToSelector:@selector(setEnabled:)])
            [(NSControl *)v setEnabled:isEnabled];
    return bar;
}

@end
