/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * The document architecture: NSDocument (a file's contents, its windows,
 * reading and writing, the change count and undo) and NSDocumentController
 * (the app's documents and document types, from Info.plist's
 * CFBundleDocumentTypes, as on macOS).
 *
 * Open and save panels come with NSOpenPanel/NSSavePanel; until then the
 * actions that need one log and do nothing.
 */
#import "NSView_Finch.h"
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

#pragma mark - Types

/* A file's type: the app's declared types first, then the common ones by extension. */
static NSString *
uti_for_extension(NSString *ext)
{
    ext = [ext lowercaseString];
    static NSDictionary *common;
    if (!common)
        common = [@{
            @"txt" : @"public.plain-text", @"text" : @"public.plain-text", @"rtf" : @"public.rtf",
            @"rtfd" : @"com.apple.rtfd", @"html" : @"public.html", @"htm" : @"public.html",
            @"webarchive" : @"com.apple.webarchive", @"png" : @"public.png", @"jpg" : @"public.jpeg",
            @"jpeg" : @"public.jpeg", @"pdf" : @"com.adobe.pdf", @"json" : @"public.json", @"xml" : @"public.xml",
            @"c" : @"public.c-source", @"m" : @"public.objective-c-source", @"swift" : @"public.swift-source",
            @"md" : @"net.daringfireball.markdown", @"plist" : @"com.apple.property-list",
            @"doc" : @"com.microsoft.word.doc", @"docx" : @"org.openxmlformats.wordprocessingml.document",
            @"odt" : @"org.oasis-open.opendocument.text",
        } retain];
    return common[ext];
}

#pragma mark - NSDocumentController

/* Each of `docs` asked in turn whether it can close (canCloseDocumentWithDelegate:, which
   asks the user about unsaved changes), closed when `closing`; then `done` with whether all could. */
@interface _FinchDocumentReview : NSObject {
@public
    NSMutableArray<NSDocument *> *docs;
    BOOL closing;
    void (^done)(BOOL);
}
- (void)next;
@end

@implementation _FinchDocumentReview

- (void)dealloc
{
    [docs release];
    [done release];
    [super dealloc];
}

- (void)next
{
    if (![docs count]) {
        done(YES);
        [self release];
        return;
    }
    NSDocument *d = [docs firstObject];
    [d canCloseDocumentWithDelegate:self shouldCloseSelector:@selector(document:shouldClose:contextInfo:) contextInfo:NULL];
}

- (void)document:(NSDocument *)d shouldClose:(BOOL)shouldClose contextInfo:(void *)contextInfo
{
    if (!shouldClose) {
        done(NO);
        [self release];
        return;
    }
    if (closing)
        [d close];
    [docs removeObject:d];
    [self next];
}

@end

static void
review_documents(NSArray *docs, BOOL closing, void (^done)(BOOL))
{
    _FinchDocumentReview *r = [[_FinchDocumentReview alloc] init];  /* released when done */
    r->docs = [docs mutableCopy];
    r->closing = closing;
    r->done = [done copy];
    [r next];
}

/* A document whose changes are kept, autosaved, while the app quits, to come back with
   its window (NSApplication's -terminate:); it isn't asked about. */
static char kept_key;

static BOOL
kept_at_quit(NSDocument *d)
{
    return objc_getAssociatedObject(d, &kept_key) != nil;
}

static NSString *const RecentsKey = @"FinchRecentDocumentPaths";  /* the app's defaults */

@implementation NSDocumentController {
    NSMutableArray<NSDocument *> *_documents;
    NSMutableArray<NSURL *> *_recents;
    NSTimeInterval _autosavingDelay;
}

static NSDocumentController *shared_controller;

/* As Apple's: the first document controller made is the shared one, so an app's subclass made in a nib wins. */
+ (__kindof NSDocumentController *)sharedDocumentController
{
    if (!shared_controller)
        [[self alloc] init];
    return shared_controller;
}

- (instancetype)init
{
    self = [super init];
    if (self) {
        _documents = [[NSMutableArray alloc] init];
        _recents = [[NSMutableArray alloc] init];
        /* the recent documents kept in the app's defaults, those still there */
        for (NSString *path in [[NSUserDefaults standardUserDefaults] arrayForKey:RecentsKey])
            if ([path isKindOfClass:[NSString class]] && [[NSFileManager defaultManager] fileExistsAtPath:path])
                [_recents addObject:[NSURL fileURLWithPath:path]];
        if (!shared_controller) {
            shared_controller = [self retain];
            [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(_finchUpdateRecentsMenu)
                                                         name:NSApplicationDidFinishLaunchingNotification object:nil];
        }
    }
    return self;
}

- (instancetype)initWithCoder:(NSCoder *)coder
{
    return [self init];
}

- (void)dealloc
{
    [_documents release];
    [_recents release];
    [super dealloc];
}

- (NSArray<__kindof NSDocument *> *)documents { return [[_documents copy] autorelease]; }

- (void)addDocument:(NSDocument *)document
{
    if ([_documents indexOfObjectIdenticalTo:document] == NSNotFound)
        [_documents addObject:document];
}

- (void)removeDocument:(NSDocument *)document
{
    [[document retain] autorelease];
    [_documents removeObjectIdenticalTo:document];
}

- (__kindof NSDocument *)currentDocument
{
    NSWindow *w = [NSApp mainWindow];
    return [self documentForWindow:w];
}

- (__kindof NSDocument *)documentForWindow:(NSWindow *)window
{
    id doc = [[window windowController] document];
    return [_documents indexOfObjectIdenticalTo:doc] != NSNotFound ? doc : nil;
}

- (__kindof NSDocument *)documentForURL:(NSURL *)url
{
    NSURL *std = [url URLByStandardizingPath];
    for (NSDocument *d in _documents)
        if ([[[d fileURL] URLByStandardizingPath] isEqual:std])
            return d;
    return nil;
}

- (BOOL)hasEditedDocuments
{
    for (NSDocument *d in _documents)
        if ([d isDocumentEdited] && !kept_at_quit(d))
            return YES;
    return NO;
}

/* The app's document types (Info.plist CFBundleDocumentTypes). */
- (NSArray<NSDictionary *> *)_finchDocumentTypes
{
    NSArray *types = [[NSBundle mainBundle] objectForInfoDictionaryKey:@"CFBundleDocumentTypes"];
    return [types isKindOfClass:[NSArray class]] ? types : @[];
}

static NSArray *
type_names(NSDictionary *t)
{
    NSArray *uti = t[@"LSItemContentTypes"];
    if ([uti count])
        return uti;
    return t[@"CFBundleTypeName"] ? @[ t[@"CFBundleTypeName"] ] : @[];
}

- (NSArray<NSString *> *)documentClassNames
{
    NSMutableArray *names = [NSMutableArray array];
    for (NSDictionary *t in [self _finchDocumentTypes]) {
        NSString *c = t[@"NSDocumentClass"];
        if (c && ![names containsObject:c])
            [names addObject:c];
    }
    return names;
}

- (NSString *)defaultType
{
    for (NSDictionary *t in [self _finchDocumentTypes]) {
        NSString *role = t[@"CFBundleTypeRole"];
        if ([role isEqualToString:@"Editor"] || !role)
            return [type_names(t) firstObject];
    }
    return nil;
}

- (Class)documentClassForType:(NSString *)typeName
{
    for (NSDictionary *t in [self _finchDocumentTypes])
        if ([type_names(t) containsObject:typeName] && t[@"NSDocumentClass"])
            return NSClassFromString(t[@"NSDocumentClass"]);
    return nil;
}

/* As Apple's: the type's name in the app's document types, localized by its InfoPlist
   strings ("NSRTFPboardType" is TextEdit's "Rich Text Document"). */
- (NSString *)displayNameForType:(NSString *)typeName
{
    for (NSDictionary *t in [self _finchDocumentTypes])
        if ([type_names(t) containsObject:typeName]) {
            NSString *name = t[@"CFBundleTypeName"];
            if (!name)
                break;
            return [[NSBundle mainBundle] localizedStringForKey:name value:name table:@"InfoPlist"];
        }
    NSString *desc = [[UTType typeWithIdentifier:typeName] localizedDescription];
    return desc ?: typeName;
}

- (NSString *)typeForContentsOfURL:(NSURL *)url error:(NSError **)outError
{
    NSString *ext = [url pathExtension];
    for (NSDictionary *t in [self _finchDocumentTypes])
        for (NSString *e in t[@"CFBundleTypeExtensions"])
            if ([e caseInsensitiveCompare:ext] == NSOrderedSame)
                return [type_names(t) firstObject];
    NSString *uti = uti_for_extension(ext);
    if (uti)
        return uti;
    if (outError)
        *outError = [NSError errorWithDomain:NSCocoaErrorDomain code:NSFileReadUnknownError userInfo:nil];
    return nil;
}

- (NSArray<NSString *> *)allowedTypesForOpenPanel
{
    NSMutableArray *a = [NSMutableArray array];
    for (NSDictionary *t in [self _finchDocumentTypes])
        [a addObjectsFromArray:type_names(t)];
    return a;
}

#pragma mark Making documents

- (__kindof NSDocument *)makeUntitledDocumentOfType:(NSString *)typeName error:(NSError **)outError
{
    Class c = [self documentClassForType:typeName];
    if (!c) {
        if (outError)
            *outError = [NSError errorWithDomain:NSCocoaErrorDomain code:NSFileReadUnknownError userInfo:nil];
        return nil;
    }
    return [[[c alloc] initWithType:typeName error:outError] autorelease];
}

- (__kindof NSDocument *)makeDocumentWithContentsOfURL:(NSURL *)url ofType:(NSString *)typeName
                                                  error:(NSError **)outError
{
    Class c = [self documentClassForType:typeName];
    if (!c) {
        if (outError)
            *outError = [NSError errorWithDomain:NSCocoaErrorDomain code:NSFileReadUnknownError userInfo:nil];
        return nil;
    }
    return [[[c alloc] initWithContentsOfURL:url ofType:typeName error:outError] autorelease];
}

- (__kindof NSDocument *)makeDocumentForURL:(NSURL *)urlOrNil withContentsOfURL:(NSURL *)contentsURL
                                     ofType:(NSString *)typeName error:(NSError **)outError
{
    Class c = [self documentClassForType:typeName];
    return c ? [[[c alloc] initForURL:urlOrNil withContentsOfURL:contentsURL ofType:typeName error:outError] autorelease]
             : nil;
}

- (id)openUntitledDocumentAndDisplay:(BOOL)display error:(NSError **)outError
{
    NSDocument *d = [self makeUntitledDocumentOfType:[self defaultType] error:outError];
    if (!d)
        return nil;
    [self addDocument:d];
    if (display) {
        [d makeWindowControllers];
        [d showWindows];
    }
    return d;
}

- (void)openDocumentWithContentsOfURL:(NSURL *)url display:(BOOL)display
                    completionHandler:(void (^)(NSDocument *, BOOL, NSError *))completionHandler
{
    NSDocument *existing = [self documentForURL:url];
    if (existing) {
        if (display)
            [existing showWindows];
        if (completionHandler)
            completionHandler(existing, YES, nil);
        return;
    }
    NSError *error = nil;
    NSString *type = [self typeForContentsOfURL:url error:&error];
    NSDocument *d = type ? [self makeDocumentWithContentsOfURL:url ofType:type error:&error] : nil;
    if (d) {
        [self addDocument:d];
        [self noteNewRecentDocument:d];
        if (display) {
            [d makeWindowControllers];
            [d showWindows];
        }
    }
    if (completionHandler)
        completionHandler(d, NO, error);
    else if (!d && error)
        [self presentError:error];
}

- (id)openDocumentWithContentsOfURL:(NSURL *)url display:(BOOL)display error:(NSError **)outError
{
    __block NSDocument *result = nil;
    __block NSError *error = nil;
    [self openDocumentWithContentsOfURL:url display:display
                      completionHandler:^(NSDocument *d, BOOL already, NSError *e) {
                          result = d;
                          error = [e retain];
                      }];
    if (outError)
        *outError = [error autorelease];
    else
        [error release];
    return result;
}

- (IBAction)newDocument:(id)sender
{
    NSError *error = nil;
    if (![self openUntitledDocumentAndDisplay:YES error:&error] && error)
        [self presentError:error];
}

- (IBAction)openDocument:(id)sender
{
    NSArray *urls = [self URLsFromRunningOpenPanel];
    for (NSURL *u in urls)
        [self openDocumentWithContentsOfURL:u display:YES
                          completionHandler:^(NSDocument *d, BOOL already, NSError *e) {
                              if (!d && e)
                                  [self presentError:e];
                          }];
}

- (NSArray<NSURL *> *)URLsFromRunningOpenPanel
{
    Class panel = FINCH_CLASS(NSOpenPanel);
    if (!panel) {
        NSLog(@"Finch: no open panel yet");
        return nil;
    }
    NSOpenPanel *p = [panel openPanel];
    [p setAllowsMultipleSelection:YES];
    return [p runModal] == NSModalResponseOK ? [p URLs] : nil;
}

- (NSInteger)runModalOpenPanel:(NSOpenPanel *)openPanel forTypes:(NSArray<NSString *> *)types
{
    return [openPanel runModal];
}

- (IBAction)saveAllDocuments:(id)sender
{
    for (NSDocument *d in [self documents])
        if ([d isDocumentEdited])
            [d saveDocument:sender];
}

- (void)closeAllDocumentsWithDelegate:(id)delegate didCloseAllSelector:(SEL)didCloseAllSelector
                          contextInfo:(void *)contextInfo
{
    review_documents([self documents], YES, ^(BOOL all) {
        if (delegate && didCloseAllSelector)
            ((void (*)(id, SEL, id, BOOL, void *))objc_msgSend)(delegate, didCloseAllSelector, self, all, contextInfo);
    });
}

/* As Apple's: each edited document asked about its changes in turn, until one is cancelled. */
- (void)reviewUnsavedDocumentsWithAlertTitle:(NSString *)title cancellable:(BOOL)cancellable
                                    delegate:(id)delegate didReviewAllSelector:(SEL)didReviewAllSelector
                                 contextInfo:(void *)contextInfo
{
    NSMutableArray *edited = [NSMutableArray array];
    for (NSDocument *d in [self documents])
        if ([d isDocumentEdited] && !kept_at_quit(d))
            [edited addObject:d];
    review_documents(edited, NO, ^(BOOL all) {
        if (delegate && didReviewAllSelector)
            ((void (*)(id, SEL, id, BOOL, void *))objc_msgSend)(delegate, didReviewAllSelector, self, all, contextInfo);
    });
}

#pragma mark Recents and settings

- (NSUInteger)maximumRecentDocumentCount { return 10; }
- (NSArray<NSURL *> *)recentDocumentURLs { return [[_recents copy] autorelease]; }

- (void)noteNewRecentDocumentURL:(NSURL *)url
{
    if (!url)
        return;
    [_recents removeObject:url];
    [_recents insertObject:url atIndex:0];
    while ([_recents count] > [self maximumRecentDocumentCount])
        [_recents removeLastObject];
    [self _finchRecentsChanged];
}

- (void)_finchRecentsChanged
{
    NSMutableArray *paths = [NSMutableArray array];
    for (NSURL *u in _recents)
        if ([u isFileURL])
            [paths addObject:[u path]];
    [[NSUserDefaults standardUserDefaults] setObject:paths forKey:RecentsKey];
    [self _finchUpdateRecentsMenu];
}

/* The main menu's Open Recent submenu (the one holding Clear Menu): an item for each recent
   document, as Apple's controller keeps it. */
static NSMenu *
recents_menu(NSMenu *menu)
{
    for (NSMenuItem *item in [menu itemArray]) {
        if ([item action] == @selector(clearRecentDocuments:))
            return menu;
        NSMenu *found = [item submenu] ? recents_menu([item submenu]) : nil;
        if (found)
            return found;
    }
    return nil;
}

- (void)_finchUpdateRecentsMenu
{
    NSMenu *menu = recents_menu([NSApp mainMenu]);
    if (!menu)
        return;
    for (NSMenuItem *item in [[[menu itemArray] copy] autorelease])
        if ([item action] == @selector(_finchOpenRecentDocument:) || ([item isSeparatorItem] && [item tag] == 0x52454354))
            [menu removeItem:item];
    NSInteger at = 0;
    NSFileManager *fm = [NSFileManager defaultManager];
    for (NSURL *u in _recents) {
        NSMenuItem *item = [[[NSMenuItem alloc] initWithTitle:[fm displayNameAtPath:[u path]] ?: [u lastPathComponent]
                                                       action:@selector(_finchOpenRecentDocument:) keyEquivalent:@""] autorelease];
        [item setTarget:self];
        [item setRepresentedObject:u];
        [menu insertItem:item atIndex:at++];
    }
    if (at && !(at < [menu numberOfItems] && [[menu itemAtIndex:at] isSeparatorItem])) {
        NSMenuItem *sep = [NSMenuItem separatorItem];
        [sep setTag:0x52454354];
        [menu insertItem:sep atIndex:at];
    }
}

- (void)_finchOpenRecentDocument:(NSMenuItem *)sender
{
    NSURL *url = [sender representedObject];
    [self openDocumentWithContentsOfURL:url display:YES completionHandler:^(NSDocument *doc, BOOL already, NSError *error) {
        if (error)
            [self presentError:error];
    }];
}

- (void)noteNewRecentDocument:(NSDocument *)document
{
    [self noteNewRecentDocumentURL:[document fileURL]];
}

- (IBAction)clearRecentDocuments:(id)sender
{
    [_recents removeAllObjects];
    [self _finchRecentsChanged];
}

- (NSTimeInterval)autosavingDelay { return _autosavingDelay; }
- (void)setAutosavingDelay:(NSTimeInterval)delay { _autosavingDelay = delay; }
- (BOOL)allowsAutomaticShareMenu { return NO; }

- (BOOL)presentError:(NSError *)error
{
    return [NSApp presentError:error];
}

- (NSError *)willPresentError:(NSError *)error
{
    return error;
}

- (BOOL)validateUserInterfaceItem:(id<NSValidatedUserInterfaceItem>)item
{
    /* as Apple's: with no document types, there is nothing to make or open */
    if ([item action] == @selector(newDocument:) || [item action] == @selector(openDocument:))
        return [[self documentClassNames] count] > 0;
    if ([item action] == @selector(saveAllDocuments:))
        return [self hasEditedDocuments];
    if ([item action] == @selector(clearRecentDocuments:))
        return [_recents count] > 0;
    return YES;
}

@end

#pragma mark - NSDocument

/* Does the document's class override one of NSDocument's methods (an older one the
   current methods call when an app implements it, as Apple's do)? */
static BOOL
overrides(id doc, SEL sel)
{
    return [doc methodForSelector:sel] != [NSDocument instanceMethodForSelector:sel];
}

static char last_save_type_key;
static char running_save_panel_key, running_save_operation_key;

/* The save panel's File Format pop-up: the document's writable types by their names; a
   choice sets the name's extension and the type to save as. */
@interface _FinchFileFormatChooser : NSObject {
@public
    NSDocument *document;  /* not retained: the panel runs while the document does */
    NSSavePanel *panel;
    NSArray<NSString *> *types;
    NSSaveOperationType op;
}
- (NSView *)viewSelecting:(NSString *)type;
@end

@implementation _FinchFileFormatChooser

- (void)dealloc
{
    [types release];
    [super dealloc];
}

- (NSView *)viewSelecting:(NSString *)type
{
    NSView *v = [[[NSView alloc] initWithFrame:NSMakeRect(0, 0, 320, 34)] autorelease];
    NSTextField *label = [NSTextField labelWithString:@"File Format:"];
    [label sizeToFit];
    NSPopUpButton *popup = [[[NSPopUpButton alloc] initWithFrame:NSMakeRect(0, 6, 200, 24) pullsDown:NO] autorelease];
    NSDocumentController *dc = [NSDocumentController sharedDocumentController];
    for (NSString *t in types)
        [popup addItemWithTitle:[dc displayNameForType:t] ?: t];
    NSUInteger at = [types indexOfObject:type];
    if (at != NSNotFound)
        [popup selectItemAtIndex:(NSInteger)at];
    [popup setTarget:self];
    [popup setAction:@selector(chooseFormat:)];
    [popup sizeToFit];
    CGFloat pw = MAX(160, NSWidth([popup frame]));
    [label setFrameOrigin:NSMakePoint(0, 10)];
    [popup setFrame:NSMakeRect(NSWidth([label frame]) + 8, 6, pw, 24)];
    [v setFrameSize:NSMakeSize(NSWidth([label frame]) + 8 + pw, 34)];
    [v addSubview:label];
    [v addSubview:popup];
    /* the chooser lives as long as its view */
    objc_setAssociatedObject(v, &last_save_type_key, self, OBJC_ASSOCIATION_RETAIN);
    return v;
}

- (void)chooseFormat:(NSPopUpButton *)sender
{
    NSInteger i = [sender indexOfSelectedItem];
    if (i < 0 || (NSUInteger)i >= [types count])
        return;
    NSString *type = types[(NSUInteger)i];
    objc_setAssociatedObject(document, &last_save_type_key, type, OBJC_ASSOCIATION_COPY);
    NSString *ext = [document fileNameExtensionForType:type saveOperation:op];
    if ([ext length]) {
        [panel setAllowedFileTypes:@[ ext ]];
        NSString *name = [[panel nameFieldStringValue] stringByDeletingPathExtension];
        [panel setNameFieldStringValue:[name stringByAppendingPathExtension:ext]];
    }
}

@end

@implementation NSDocument {
    NSURL *_fileURL;
    NSString *_fileType;
    NSDate *_modificationDate;
    NSMutableArray<NSWindowController *> *_windowControllers;
    NSUndoManager *_undoManager;
    NSInteger _changeCount;
    NSString *_displayName;  /* the untitled name, once given */
    NSInteger _untitledNumber;
    NSPrintInfo *_printInfo;
    BOOL _hasUndoManager;
    BOOL _autosaveScheduled;
    BOOL _unautosaved;       /* changes since the last save or autosave */
    NSURL *_autosavedURL;    /* where it was last autosaved elsewhere */
}

- (instancetype)init
{
    self = [super init];
    if (self) {
        _windowControllers = [[NSMutableArray alloc] init];
        _hasUndoManager = YES;
    }
    return self;
}

- (instancetype)initWithType:(NSString *)typeName error:(NSError **)outError
{
    self = [self init];
    if (self)
        [self setFileType:typeName];
    return self;
}

- (instancetype)initWithContentsOfURL:(NSURL *)url ofType:(NSString *)typeName error:(NSError **)outError
{
    self = [self init];
    if (!self)
        return nil;
    if (![self readFromURL:url ofType:typeName error:outError]) {
        [self release];
        return nil;
    }
    [self setFileURL:url];
    [self setFileType:typeName];
    [self setFileModificationDate:[[[NSFileManager defaultManager] attributesOfItemAtPath:[url path] error:NULL]
                                      fileModificationDate]];
    return self;
}

- (instancetype)initForURL:(NSURL *)urlOrNil withContentsOfURL:(NSURL *)contentsURL ofType:(NSString *)typeName
                     error:(NSError **)outError
{
    self = [self initWithContentsOfURL:contentsURL ofType:typeName error:outError];
    if (self) {
        [self setFileURL:urlOrNil];
        /* as Apple's: read from somewhere else (an autosaved copy), the document is edited
           and keeps that copy as its autosaved contents */
        if (!urlOrNil || ![[urlOrNil URLByStandardizingPath] isEqual:[contentsURL URLByStandardizingPath]]) {
            [self setAutosavedContentsFileURL:contentsURL];
            [self updateChangeCount:NSChangeReadOtherContents];
        }
    }
    return self;
}

- (void)dealloc
{
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [_fileURL release];
    [_fileType release];
    [_modificationDate release];
    [_windowControllers release];
    [_undoManager release];
    [_displayName release];
    [_printInfo release];
    [_autosavedURL release];
    [super dealloc];
}

- (NSString *)description
{
    return [NSString stringWithFormat:@"<%@: %p>", [self class], self];
}

+ (BOOL)autosavesInPlace { return NO; }
+ (BOOL)autosavesDrafts { return NO; }
/* as Apple's: a document that autosaves in place keeps its versions */
+ (BOOL)preservesVersions { return [self autosavesInPlace]; }
+ (BOOL)usesUbiquitousStorage { return NO; }
/* As Apple's, from the app's CFBundleDocumentTypes: the entries naming this class (by its
   name, or any entry when the app names no class), their types readable; an editor's
   writable, with its exportable types. */
static NSArray<NSDictionary *> *
class_entries(Class cls)
{
    NSArray *all = [[NSBundle mainBundle] objectForInfoDictionaryKey:@"CFBundleDocumentTypes"];
    if (![all isKindOfClass:[NSArray class]])
        return @[];
    NSMutableArray *mine = [NSMutableArray array];
    for (NSDictionary *t in all) {
        NSString *c = t[@"NSDocumentClass"];
        Class tc = c ? NSClassFromString(c) : Nil;
        if (!c || tc == cls || (tc && [cls isSubclassOfClass:tc]))
            [mine addObject:t];
    }
    return mine;
}

static void
add_unique(NSMutableArray *out, NSArray *items)
{
    for (id x in items)
        if (![out containsObject:x])
            [out addObject:x];
}

+ (BOOL)isNativeType:(NSString *)type
{
    for (NSDictionary *t in class_entries(self))
        if ([t[@"CFBundleTypeRole"] isEqual:@"Editor"] && [type_names(t) containsObject:type])
            return YES;
    return NO;
}

+ (NSArray<NSString *> *)readableTypes
{
    NSMutableArray *out = [NSMutableArray array];
    for (NSDictionary *t in class_entries(self))
        add_unique(out, type_names(t));
    return out;
}

+ (NSArray<NSString *> *)writableTypes
{
    NSMutableArray *out = [NSMutableArray array];
    for (NSDictionary *t in class_entries(self))
        if ([t[@"CFBundleTypeRole"] isEqual:@"Editor"]) {
            add_unique(out, type_names(t));
            if ([t[@"NSExportableTypes"] isKindOfClass:[NSArray class]])
                add_unique(out, t[@"NSExportableTypes"]);
        }
    return out;
}
+ (BOOL)canConcurrentlyReadDocumentsOfType:(NSString *)typeName { return NO; }

- (NSURL *)fileURL { return _fileURL; }

- (void)setFileURL:(NSURL *)url
{
    [_fileURL autorelease];
    _fileURL = [url copy];
    for (NSWindowController *wc in _windowControllers)
        [wc synchronizeWindowTitleWithDocumentName];
}

- (NSString *)fileType { return _fileType; }
- (void)setFileType:(NSString *)type { [_fileType autorelease]; _fileType = [type copy]; }
- (NSDate *)fileModificationDate { return _modificationDate; }
- (void)setFileModificationDate:(NSDate *)date { [_modificationDate autorelease]; _modificationDate = [date copy]; }
/* (locked: the file's user-immutable flag, as Apple's sets it) */
- (BOOL)isLocked
{
    NSNumber *immutable = nil;
    return _fileURL && [_fileURL getResourceValue:&immutable forKey:NSURLIsUserImmutableKey error:NULL] && [immutable boolValue];
}
- (BOOL)isInViewingMode { return NO; }
- (BOOL)isBrowsingVersions { return NO; }
- (BOOL)hasUnautosavedChanges { return _unautosaved; }
- (void)_finchSetKeptAtQuit:(BOOL)kept { objc_setAssociatedObject(self, &kept_key, kept ? @YES : nil, OBJC_ASSOCIATION_RETAIN); }
- (NSURL *)autosavedContentsFileURL { return _autosavedURL; }
- (void)setAutosavedContentsFileURL:(NSURL *)url { [_autosavedURL autorelease]; _autosavedURL = [url copy]; }

/* The autosaved copy is no longer wanted (the document was saved, or closed without). */
- (void)_finchRemoveAutosavedContents
{
    if (!_autosavedURL)
        return;
    [[NSFileManager defaultManager] removeItemAtURL:_autosavedURL error:NULL];
    [self setAutosavedContentsFileURL:nil];
}
- (NSString *)autosavingFileType { return _fileType; }

/* "Untitled", "Untitled 2", ...: one more than the highest number the controller's untitled documents have. */
- (NSString *)displayName
{
    if (_fileURL) {
        NSString *name = nil;
        if ([_fileURL respondsToSelector:@selector(getResourceValue:forKey:error:)] &&
            [_fileURL getResourceValue:&name forKey:NSURLLocalizedNameKey error:NULL] && name)
            return name;
        return [_fileURL lastPathComponent];
    }
    if (!_displayName) {
        NSInteger highest = 0;
        for (NSDocument *d in [[NSDocumentController sharedDocumentController] documents])
            highest = MAX(highest, d->_untitledNumber);
        _untitledNumber = highest + 1;
        _displayName = _untitledNumber == 1 ? @"Untitled"
                                            : [[NSString alloc] initWithFormat:@"Untitled %ld", (long)_untitledNumber];
    }
    return _displayName;
}

- (void)setDisplayName:(NSString *)name
{
    [_displayName autorelease];
    _displayName = [name copy];
    /* an untitled name given back (a restored document's) keeps its number taken */
    if ([name isEqualToString:@"Untitled"])
        _untitledNumber = 1;
    else if ([name hasPrefix:@"Untitled "] && [[name substringFromIndex:9] integerValue] > 1)
        _untitledNumber = [[name substringFromIndex:9] integerValue];
}

#pragma mark Windows

- (NSString *)windowNibName { return nil; }
- (void)windowControllerWillLoadNib:(NSWindowController *)controller {}
- (void)windowControllerDidLoadNib:(NSWindowController *)controller {}
- (NSArray<NSWindowController *> *)windowControllers { return [[_windowControllers copy] autorelease]; }

- (void)makeWindowControllers
{
    NSString *nib = [self windowNibName];
    if (!nib)
        return;
    NSWindowController *wc = [[NSWindowController alloc] initWithWindowNibName:nib owner:self];
    [self addWindowController:wc];
    [wc release];
}

- (void)addWindowController:(NSWindowController *)controller
{
    if ([_windowControllers indexOfObjectIdenticalTo:controller] != NSNotFound)
        return;
    [_windowControllers addObject:controller];
    if ([controller document] != self)
        [controller setDocument:self];
}

- (void)removeWindowController:(NSWindowController *)controller
{
    [[controller retain] autorelease];
    [_windowControllers removeObjectIdenticalTo:controller];
    if ([controller document] == self)
        [controller setDocument:nil];
}

- (void)showWindows
{
    for (NSWindowController *wc in [self windowControllers])
        [wc showWindow:self];
}

- (NSWindow *)windowForSheet
{
    NSWindow *w = [[_windowControllers firstObject] window];
    return w ?: [NSApp mainWindow];
}

- (void)setWindow:(NSWindow *)window
{
    [[_windowControllers firstObject] setWindow:window];
}

static void
answer_close(id delegate, SEL selector, NSDocument *doc, BOOL yes, void *contextInfo)
{
    if (delegate && selector)
        ((void (*)(id, SEL, id, BOOL, void *))objc_msgSend)(delegate, selector, doc, yes, contextInfo);
}

/* As Apple's: closing a window that isn't the document's last (nor closes it) asks nothing;
   otherwise the document is asked whether it can close. */
- (void)shouldCloseWindowController:(NSWindowController *)controller delegate:(id)delegate
                shouldCloseSelector:(SEL)shouldCloseSelector contextInfo:(void *)contextInfo
{
    if ([_windowControllers count] > 1 && ![controller shouldCloseDocument]) {
        answer_close(delegate, shouldCloseSelector, self, YES, contextInfo);
        return;
    }
    [self canCloseDocumentWithDelegate:delegate shouldCloseSelector:shouldCloseSelector contextInfo:contextInfo];
}

/* As Apple's: an unedited document closes; one that autosaves in place and has a file is
   saved and closes; an untitled one that autosaves asks whether to keep it (Save..., Delete,
   Cancel); any other edited one whether to save its changes (Save, Don't Save, Cancel). */
- (void)canCloseDocumentWithDelegate:(id)delegate shouldCloseSelector:(SEL)shouldCloseSelector
                         contextInfo:(void *)contextInfo
{
    if (![self isDocumentEdited]) {
        answer_close(delegate, shouldCloseSelector, self, YES, contextInfo);
        return;
    }
    BOOL autosaves = [[self class] autosavesInPlace];
    if (autosaves && _fileURL) {
        [self saveToURL:_fileURL ofType:_fileType forSaveOperation:NSAutosaveInPlaceOperation
            completionHandler:^(NSError *e) {
                if (e)
                    [self presentError:e];
                answer_close(delegate, shouldCloseSelector, self, e == nil, contextInfo);
            }];
        return;
    }
    NSAlert *alert = [[[NSAlert alloc] init] autorelease];
    if (autosaves) {
        [alert setMessageText:[NSString stringWithFormat:@"Do you want to keep this new document “%@”?", [self displayName]]];
        [alert setInformativeText:@"You can choose to save your changes, or delete this document immediately. "
                                  @"You can't undo this action."];
        [alert addButtonWithTitle:@"Save…"];
        [alert addButtonWithTitle:@"Delete"];
    } else {
        [alert setMessageText:[NSString stringWithFormat:@"Do you want to save the changes made to the document “%@”?",
                                                         [self displayName]]];
        [alert setInformativeText:@"Your changes will be lost if you don't save them."];
        [alert addButtonWithTitle:@"Save"];
        [alert addButtonWithTitle:@"Don't Save"];
    }
    [alert addButtonWithTitle:@"Cancel"];
    void (^answer)(NSModalResponse) = ^(NSModalResponse r) {
        if (r == NSAlertFirstButtonReturn) {
            [self saveDocumentWithDelegate:nil didSaveSelector:NULL contextInfo:NULL];
            answer_close(delegate, shouldCloseSelector, self, ![self isDocumentEdited], contextInfo);
        } else {
            answer_close(delegate, shouldCloseSelector, self, r == NSAlertSecondButtonReturn, contextInfo);
        }
    };
    NSWindow *w = [self windowForSheet];
    if (w && [w isVisible])
        [alert beginSheetModalForWindow:w completionHandler:answer];
    else
        answer([alert runModal]);
}

- (void)close
{
    [self retain];
    for (NSWindowController *wc in [self windowControllers]) {
        [wc close];
        [self removeWindowController:wc];
    }
    [[NSDocumentController sharedDocumentController] removeDocument:self];
    [self _finchRemoveAutosavedContents];
    [self release];
}

#pragma mark Changes and undo

- (BOOL)isDocumentEdited { return _changeCount != 0; }

- (void)updateChangeCount:(NSDocumentChangeType)change
{
    switch (change & 0xff) {
    case NSChangeDone:
    case NSChangeRedone:
        _changeCount++;
        _unautosaved = YES;
        break;
    case NSChangeUndone:
        _changeCount--;
        _unautosaved = YES;
        break;
    case NSChangeCleared:
        _changeCount = 0;
        _unautosaved = NO;
        break;
    case NSChangeReadOtherContents:
        /* as Apple's: contents that aren't the file's are changes to it */
        if (!_changeCount)
            _changeCount = 1;
        _unautosaved = NO;
        break;
    case NSChangeAutosaved:
        _unautosaved = NO;
        break;
    default:
        break;
    }
    for (NSWindowController *wc in _windowControllers)
        [wc setDocumentEdited:[self isDocumentEdited]];
    switch (change & 0xff) {
    case NSChangeDone:
    case NSChangeUndone:
    case NSChangeRedone:
        [self scheduleAutosaving];
        break;
    default:
        break;
    }
}

- (id)changeCountTokenForSaveOperation:(NSSaveOperationType)op { return @(_changeCount); }
- (void)updateChangeCountWithToken:(id)token forSaveOperation:(NSSaveOperationType)op
{
    if ([token integerValue] == _changeCount)
        [self updateChangeCount:op == NSAutosaveElsewhereOperation ? NSChangeAutosaved : NSChangeCleared];
}

- (BOOL)hasUndoManager { return _hasUndoManager; }

- (void)setHasUndoManager:(BOOL)flag
{
    _hasUndoManager = flag;
    if (!flag)
        [self setUndoManager:nil];
}

- (NSUndoManager *)undoManager
{
    if (!_undoManager && _hasUndoManager) {
        NSUndoManager *u = [[NSUndoManager alloc] init];
        [self setUndoManager:u];
        [u release];
    }
    return _undoManager;
}

/* As Apple's: closing an undo group marks a change; undoing and redoing step the count. */
- (void)setUndoManager:(NSUndoManager *)manager
{
    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    if (_undoManager) {
        [nc removeObserver:self name:nil object:_undoManager];
        [_undoManager release];
    }
    _undoManager = [manager retain];
    if (manager) {
        [nc addObserver:self selector:@selector(_finchUndoChange:) name:NSUndoManagerDidCloseUndoGroupNotification
                 object:manager];
        [nc addObserver:self selector:@selector(_finchUndoChange:) name:NSUndoManagerDidUndoChangeNotification
                 object:manager];
        [nc addObserver:self selector:@selector(_finchUndoChange:) name:NSUndoManagerDidRedoChangeNotification
                 object:manager];
    }
}

- (void)_finchUndoChange:(NSNotification *)note
{
    NSString *name = [note name];
    if ([name isEqualToString:NSUndoManagerDidUndoChangeNotification])
        [self updateChangeCount:NSChangeUndone];
    else if ([name isEqualToString:NSUndoManagerDidRedoChangeNotification])
        [self updateChangeCount:NSChangeRedone];
    else if ([[note object] groupingLevel] == 0 && ![[note object] isUndoing] && ![[note object] isRedoing])
        [self updateChangeCount:NSChangeDone];
}

#pragma mark Reading and writing

- (BOOL)readFromURL:(NSURL *)url ofType:(NSString *)typeName error:(NSError **)outError
{
    if (overrides(self, @selector(readFromFile:ofType:)))
        return [self readFromFile:[url path] ofType:typeName];
    if (overrides(self, @selector(readFromURL:ofType:)))
        return [self readFromURL:url ofType:typeName];
    BOOL dir = NO;
    [[NSFileManager defaultManager] fileExistsAtPath:[url path] isDirectory:&dir];
    if (dir || overrides(self, @selector(readFromFileWrapper:ofType:error:))) {
        NSFileWrapper *w = [[[NSFileWrapper alloc] initWithURL:url options:0 error:outError] autorelease];
        return w && [self readFromFileWrapper:w ofType:typeName error:outError];
    }
    NSData *data = [NSData dataWithContentsOfURL:url options:0 error:outError];
    return data && [self readFromData:data ofType:typeName error:outError];
}

- (BOOL)readFromFileWrapper:(NSFileWrapper *)wrapper ofType:(NSString *)typeName error:(NSError **)outError
{
    if (overrides(self, @selector(loadFileWrapperRepresentation:ofType:)))
        return [self loadFileWrapperRepresentation:wrapper ofType:typeName];
    NSData *d = [wrapper regularFileContents];
    return d && [self readFromData:d ofType:typeName error:outError];
}

- (BOOL)readFromData:(NSData *)data ofType:(NSString *)typeName error:(NSError **)outError
{
    if (overrides(self, @selector(loadDataRepresentation:ofType:)))
        return [self loadDataRepresentation:data ofType:typeName];
    [NSException raise:NSInternalInconsistencyException
                format:@"%@ must implement readFromData:ofType:error: or another reading method", [self class]];
    return NO;
}

- (BOOL)revertToContentsOfURL:(NSURL *)url ofType:(NSString *)typeName error:(NSError **)outError
{
    if (![self readFromURL:url ofType:typeName error:outError])
        return NO;
    [self updateChangeCount:NSChangeCleared];
    [[self undoManager] removeAllActions];
    return YES;
}

- (NSData *)dataOfType:(NSString *)typeName error:(NSError **)outError
{
    if (overrides(self, @selector(dataRepresentationOfType:)))
        return [self dataRepresentationOfType:typeName];
    [NSException raise:NSInternalInconsistencyException
                format:@"%@ must implement dataOfType:error: or another writing method", [self class]];
    return nil;
}

- (NSFileWrapper *)fileWrapperOfType:(NSString *)typeName error:(NSError **)outError
{
    if (overrides(self, @selector(fileWrapperRepresentationOfType:)))
        return [self fileWrapperRepresentationOfType:typeName];
    NSData *d = [self dataOfType:typeName error:outError];
    return d ? [[[NSFileWrapper alloc] initRegularFileWithContents:d] autorelease] : nil;
}

- (BOOL)writeToURL:(NSURL *)url ofType:(NSString *)typeName error:(NSError **)outError
{
    if (overrides(self, @selector(writeToFile:ofType:)))
        return [self writeToFile:[url path] ofType:typeName];
    if (overrides(self, @selector(writeToURL:ofType:)))
        return [self writeToURL:url ofType:typeName];
    NSFileWrapper *w = [self fileWrapperOfType:typeName error:outError];
    return w && [w writeToURL:url options:NSFileWrapperWritingAtomic originalContentsURL:nil error:outError];
}

- (BOOL)writeToURL:(NSURL *)url ofType:(NSString *)typeName forSaveOperation:(NSSaveOperationType)op
    originalContentsURL:(NSURL *)absoluteOriginalContentsURL error:(NSError **)outError
{
    if (overrides(self, @selector(writeToFile:ofType:originalFile:saveOperation:)))
        return [self writeToFile:[url path] ofType:typeName originalFile:[absoluteOriginalContentsURL path] saveOperation:op];
    return [self writeToURL:url ofType:typeName error:outError];
}

- (BOOL)writeSafelyToURL:(NSURL *)url ofType:(NSString *)typeName forSaveOperation:(NSSaveOperationType)op
                   error:(NSError **)outError
{
    return [self writeToURL:url ofType:typeName forSaveOperation:op originalContentsURL:_fileURL error:outError];
}

- (NSDictionary<NSString *, id> *)fileAttributesToWriteToURL:(NSURL *)url ofType:(NSString *)typeName
                                            forSaveOperation:(NSSaveOperationType)op
                                         originalContentsURL:(NSURL *)original
                                                       error:(NSError **)outError
{
    return @{};
}

/* A saved document's contents as a new version of it (NSFileVersion's store), as macOS's
   revision store keeps them: every save, and an autosave in place at most hourly. */
static void
add_version(NSURL *url, NSSaveOperationType op)
{
    if (op == NSAutosaveInPlaceOperation) {
        NSFileVersion *last = [[NSFileVersion otherVersionsOfItemAtURL:url] lastObject];
        if (last && -[[last modificationDate] timeIntervalSinceNow] < 3600)
            return;
    }
    [NSFileVersion addVersionOfItemAtURL:url withContentsOfURL:url options:0 error:NULL];
}

- (void)saveToURL:(NSURL *)url ofType:(NSString *)typeName forSaveOperation:(NSSaveOperationType)op
    completionHandler:(void (^)(NSError *))completionHandler
{
    NSError *error = nil;
    id token = [self changeCountTokenForSaveOperation:op];
    if (op == NSAutosaveElsewhereOperation)
        [[NSFileManager defaultManager] createDirectoryAtURL:[url URLByDeletingLastPathComponent]
                                 withIntermediateDirectories:YES attributes:nil error:NULL];
    BOOL ok = [self writeSafelyToURL:url ofType:typeName forSaveOperation:op error:&error];
    if (ok && op == NSAutosaveElsewhereOperation) {
        [self setAutosavedContentsFileURL:url];
        [self updateChangeCountWithToken:token forSaveOperation:op];
    } else if (ok && op != NSSaveToOperation && [[self class] preservesVersions])
        add_version(url, op);
    if (ok && op != NSSaveToOperation && op != NSAutosaveElsewhereOperation) {
        if (_autosavedURL && ![[_autosavedURL URLByStandardizingPath] isEqual:[url URLByStandardizingPath]])
            [self _finchRemoveAutosavedContents];
        [self setFileURL:url];
        [self setFileType:typeName];
        [self setFileModificationDate:[NSDate date]];
        [self updateChangeCountWithToken:token forSaveOperation:op];
        [[NSDocumentController sharedDocumentController] noteNewRecentDocument:self];
    }
    if (completionHandler)
        completionHandler(ok ? nil : error);
    else if (!ok && error)
        [self presentError:error];
}

- (void)saveToURL:(NSURL *)url ofType:(NSString *)typeName forSaveOperation:(NSSaveOperationType)op
             delegate:(id)delegate didSaveSelector:(SEL)didSaveSelector contextInfo:(void *)contextInfo
{
    [self saveToURL:url ofType:typeName forSaveOperation:op completionHandler:^(NSError *error) {
        if (delegate && didSaveSelector)
            ((void (*)(id, SEL, id, BOOL, void *))objc_msgSend)(delegate, didSaveSelector, self, error == nil,
                                                                 contextInfo);
    }];
}

- (BOOL)prepareSavePanel:(NSSavePanel *)savePanel { return YES; }
- (BOOL)shouldRunSavePanelWithAccessoryView { return YES; }

- (void)runModalSavePanelForSaveOperation:(NSSaveOperationType)op delegate:(id)delegate
                          didSaveSelector:(SEL)didSaveSelector contextInfo:(void *)contextInfo
{
    Class panelClass = FINCH_CLASS(NSSavePanel);
    if (!panelClass) {
        NSLog(@"Finch: no save panel yet");
        return;
    }
    NSSavePanel *p = [panelClass savePanel];
    [p setNameFieldStringValue:[self displayName]];
    /* the type's extension is added to the name the user gives, as on macOS */
    NSString *ext = [self fileNameExtensionForType:_fileType saveOperation:op];
    if ([ext length])
        [p setAllowedFileTypes:@[ ext ]];
    objc_setAssociatedObject(self, &last_save_type_key, _fileType, OBJC_ASSOCIATION_COPY);
    /* as Apple's: with more than one type to write, a File Format pop-up under the browser */
    NSArray<NSString *> *types = [self writableTypesForSaveOperation:op];
    if ([self shouldRunSavePanelWithAccessoryView] && [types count] > 1) {
        _FinchFileFormatChooser *chooser = [[[_FinchFileFormatChooser alloc] init] autorelease];
        chooser->document = self;
        chooser->panel = p;
        chooser->types = [types retain];
        chooser->op = op;
        [p setAccessoryView:[chooser viewSelecting:_fileType]];
    }
    /* (the panel being run, for changeSaveType: from the app's own accessory view) */
    objc_setAssociatedObject(self, &running_save_panel_key, p, OBJC_ASSOCIATION_RETAIN);
    objc_setAssociatedObject(self, &running_save_operation_key, @(op), OBJC_ASSOCIATION_RETAIN);
    BOOL ok = [self prepareSavePanel:p] && [p runModal] == NSModalResponseOK;
    objc_setAssociatedObject(self, &running_save_panel_key, nil, OBJC_ASSOCIATION_RETAIN);
    objc_setAssociatedObject(self, &running_save_operation_key, nil, OBJC_ASSOCIATION_RETAIN);
    if (!ok)
        return;
    [self saveToURL:[p URL] ofType:[self fileTypeFromLastRunSavePanel] ?: _fileType forSaveOperation:op
           delegate:delegate didSaveSelector:didSaveSelector contextInfo:contextInfo];
}

/* The save type chosen, as Apple's: remembered for fileTypeFromLastRunSavePanel, and the
   running save panel's extension follows it. */
- (void)_setSaveType:(NSString *)type
{
    if (![type isKindOfClass:[NSString class]])
        return;
    objc_setAssociatedObject(self, &last_save_type_key, type, OBJC_ASSOCIATION_COPY);
    NSSavePanel *panel = objc_getAssociatedObject(self, &running_save_panel_key);
    NSSaveOperationType op = [objc_getAssociatedObject(self, &running_save_operation_key) integerValue];
    NSString *ext = [self fileNameExtensionForType:type saveOperation:op];
    if (panel && [ext length]) {
        [panel setAllowedFileTypes:@[ ext ]];
        NSString *name = [[panel nameFieldStringValue] stringByDeletingPathExtension];
        [panel setNameFieldStringValue:[name stringByAppendingPathExtension:ext]];
    }
}

/* The action of a File Format pop-up (Apple's, and an app's own in its accessory view):
   the selected item's represented type, or the writable type at its index. */
- (IBAction)changeSaveType:(id)sender
{
    NSString *type = nil;
    if ([sender respondsToSelector:@selector(selectedItem)]) {
        id represented = [[sender selectedItem] representedObject];
        if ([represented isKindOfClass:[NSString class]])
            type = represented;
    }
    if (!type && [sender respondsToSelector:@selector(indexOfSelectedItem)]) {
        NSNumber *op = objc_getAssociatedObject(self, &running_save_operation_key);
        NSArray<NSString *> *types = [self writableTypesForSaveOperation:op ? [op integerValue] : NSSaveAsOperation];
        NSInteger i = [sender indexOfSelectedItem];
        if (i >= 0 && (NSUInteger)i < [types count])
            type = types[(NSUInteger)i];
    }
    [self _setSaveType:type];
}

/* The type chosen in the save panel's File Format pop-up (the document's type otherwise). */
- (NSString *)fileTypeFromLastRunSavePanel
{
    return objc_getAssociatedObject(self, &last_save_type_key);
}

- (IBAction)saveDocument:(id)sender
{
    if (_fileURL)
        [self saveToURL:_fileURL ofType:_fileType forSaveOperation:NSSaveOperation
            completionHandler:^(NSError *e) {
                if (e)
                    [self presentError:e];
            }];
    else
        [self runModalSavePanelForSaveOperation:NSSaveAsOperation delegate:nil didSaveSelector:NULL contextInfo:NULL];
}

- (IBAction)saveDocumentAs:(id)sender
{
    [self runModalSavePanelForSaveOperation:NSSaveAsOperation delegate:nil didSaveSelector:NULL contextInfo:NULL];
}

- (IBAction)saveDocumentTo:(id)sender
{
    [self runModalSavePanelForSaveOperation:NSSaveToOperation delegate:nil didSaveSelector:NULL contextInfo:NULL];
}

- (IBAction)revertDocumentToSaved:(id)sender
{
    if (_fileURL)
        [self revertToContentsOfURL:_fileURL ofType:_fileType error:NULL];
}

/* Where a document is autosaved elsewhere, as Apple's: "Unsaved <App> Document" (or
   "<name> (Autosaved)") in ~/Library/Autosave Information, numbered when taken. */
static NSURL *
new_autosave_url(NSDocument *doc)
{
    NSString *dir = [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Autosave Information"];
    NSString *app = [[NSBundle mainBundle] objectForInfoDictionaryKey:@"CFBundleName"] ?: [[NSProcessInfo processInfo] processName];
    NSString *base = [doc fileURL] ? [NSString stringWithFormat:@"%@ (Autosaved)", [[[doc fileURL] lastPathComponent] stringByDeletingPathExtension]]
                                   : [NSString stringWithFormat:@"Unsaved %@ Document", app];
    NSString *ext = [doc fileNameExtensionForType:[doc autosavingFileType] saveOperation:NSAutosaveElsewhereOperation];
    for (int n = 1;; n++) {
        NSString *name = n == 1 ? base : [NSString stringWithFormat:@"%@ %d", base, n];
        if ([ext length])
            name = [name stringByAppendingPathExtension:ext];
        NSString *path = [dir stringByAppendingPathComponent:name];
        if (![[NSFileManager defaultManager] fileExistsAtPath:path])
            return [NSURL fileURLWithPath:path];
    }
}

/* Autosaving: an edited document with a file that autosaves in place is saved to
 * it (Apple's do so a few seconds after an edit, and when the app quits); an
 * untitled one, or one in an app with an autosaving delay, is saved elsewhere,
 * to its autosavedContentsFileURL, and its file is left as it was. */
- (void)autosaveWithImplicitCancellability:(BOOL)implicit completionHandler:(void (^)(NSError *))handler
{
    BOOL inPlace = _fileURL && [[self class] autosavesInPlace];
    BOOL elsewhere = !inPlace && ([[self class] autosavesInPlace] ||
                                  [[NSDocumentController sharedDocumentController] autosavingDelay] > 0);
    if (![self hasUnautosavedChanges] || (!inPlace && !elsewhere)) {
        if (handler)
            handler(nil);
        return;
    }
    NSURL *url = inPlace ? _fileURL : (_autosavedURL ?: new_autosave_url(self));
    NSSaveOperationType op = inPlace ? NSAutosaveInPlaceOperation : NSAutosaveElsewhereOperation;
    [self saveToURL:url ofType:inPlace ? _fileType : [self autosavingFileType] forSaveOperation:op completionHandler:^(NSError *e) {
        if (handler)
            handler(e);
    }];
}

- (BOOL)checkAutosavingSafetyAndReturnError:(NSError **)outError { return YES; }

#define AUTOSAVE_IN_PLACE_DELAY 5.0   /* seconds after an edit */

- (void)scheduleAutosaving
{
    NSTimeInterval delay = [[self class] autosavesInPlace] ? AUTOSAVE_IN_PLACE_DELAY
                                                           : [[NSDocumentController sharedDocumentController] autosavingDelay];
    if (_autosaveScheduled || delay <= 0 || ![self hasUnautosavedChanges])
        return;
    _autosaveScheduled = YES;
    [self retain];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        self->_autosaveScheduled = NO;
        if ([self hasUnautosavedChanges])
            [self autosaveWithImplicitCancellability:YES completionHandler:^(NSError *error) {}];
        [self release];
    });
}
/* As Apple's: a copy of the shared print info until the document is given its own. */
- (NSPrintInfo *)printInfo
{
    if (!_printInfo)
        _printInfo = [[FINCH_CLASS(NSPrintInfo) sharedPrintInfo] copy];
    return _printInfo;
}
- (void)setPrintInfo:(NSPrintInfo *)info { [_printInfo autorelease]; _printInfo = [info retain]; }

- (BOOL)presentError:(NSError *)error
{
    return [[NSDocumentController sharedDocumentController] presentError:[self willPresentError:error]];
}

- (NSError *)willPresentError:(NSError *)error
{
    return error;
}

- (BOOL)validateUserInterfaceItem:(id<NSValidatedUserInterfaceItem>)item
{
    SEL a = [item action];
    if (a == @selector(revertDocumentToSaved:))
        return _fileURL != nil && [self isDocumentEdited];
    if (a == @selector(saveDocument:))
        return YES;
    return YES;
}

@end

#pragma mark - File access, activities, saving details

@implementation NSDocument (FinchFileAccess)

/* Writing happens on the calling thread (no asynchronous saving yet). */
- (BOOL)canAsynchronouslyWriteToURL:(NSURL *)url ofType:(NSString *)typeName forSaveOperation:(NSSaveOperationType)op
{
    return NO;
}

/* As Apple's: the blocks run at once when nothing else is using the file. */
- (void)performSynchronousFileAccessUsingBlock:(void (NS_NOESCAPE ^)(void))block
{
    if (block)
        block();
}

- (void)performAsynchronousFileAccessUsingBlock:(void (^)(void (^)(void)))block
{
    if (block)
        block(^{
        });
}

- (void)performActivityWithSynchronousWaiting:(BOOL)wait usingBlock:(void (^)(void (^)(void)))block
{
    if (block)
        block(^{
        });
}

- (void)continueActivityUsingBlock:(void (NS_NOESCAPE ^)(void))block
{
    if (block)
        block();
}

- (void)continueAsynchronousWorkOnMainThreadUsingBlock:(void (^)(void))block
{
    if (block)
        dispatch_async(dispatch_get_main_queue(), block);
}

/* Native types for saving in place, every writable type for Save To. */
- (NSArray<NSString *> *)writableTypesForSaveOperation:(NSSaveOperationType)op
{
    NSMutableArray *types = [NSMutableArray array];
    for (NSString *t in [[self class] writableTypes])
        if (op == NSSaveToOperation || [[self class] isNativeType:t])
            [types addObject:t];
    return types;
}

/* The type's preferred filename extension (UTType). */
- (NSString *)fileNameExtensionForType:(NSString *)typeName saveOperation:(NSSaveOperationType)op
{
    NSString *ext = [[UTType typeWithIdentifier:typeName] preferredFilenameExtension];
    if (ext)
        return ext;
    /* a type named the old way (CFBundleTypeName, "script"): its first declared extension */
    return [[[NSDocumentController sharedDocumentController] fileExtensionsFromType:typeName] firstObject];
}

- (BOOL)duplicateAndReturnError:(NSError **)outError
{
    NSError *e = nil;
    NSDocument *copy = [[NSDocumentController sharedDocumentController] duplicateDocumentWithContentsOfURL:[self fileURL]
                                                                                                   copying:YES
                                                                                               displayName:nil
                                                                                                     error:&e];
    if (!copy && outError)
        *outError = e;
    return copy != nil;
}


- (NSPrintOperation *)printOperationWithSettings:(NSDictionary<NSPrintInfoAttributeKey, id> *)settings
                                           error:(NSError **)outError
{
    [NSException raise:NSInternalInconsistencyException
                format:@"printOperationWithSettings:error: is a subclass responsibility but has not been overridden."];
    return nil;
}

/* The document is an editor's owner for bindings (NSEditorRegistration). */
- (void)presentError:(NSError *)error modalForWindow:(NSWindow *)window delegate:(id)delegate
    didPresentSelector:(SEL)didPresentSelector contextInfo:(void *)contextInfo
{
    [NSApp presentError:[self willPresentError:error] modalForWindow:window delegate:delegate
        didPresentSelector:didPresentSelector contextInfo:contextInfo];
}

- (void)objectDidBeginEditing:(id<NSEditor>)editor {}
- (void)objectDidEndEditing:(id<NSEditor>)editor {}

/* Window restoration: what the document keeps (its URL is enough here). */
- (void)encodeRestorableStateWithCoder:(NSCoder *)coder {}
- (void)restoreStateWithCoder:(NSCoder *)coder {}
- (void)invalidateRestorableState {}

/* As Apple's: Revert needs a saved, edited document; other actions are left to their own checks. */
- (BOOL)validateMenuItem:(NSMenuItem *)item
{
    /* as Apple's: a document that keeps versions shows Revert To, a submenu of its last
       saved version and the version browser, in place of Revert to Saved */
    enum { kLastSavedTag = 0x52564c53 };
    if ([item action] == @selector(revertDocumentToSaved:) && ![item submenu] && [item tag] != kLastSavedTag &&
        [[self class] preservesVersions]) {
        NSMenu *sub = [[[NSMenu alloc] initWithTitle:@"Revert To"] autorelease];
        [[sub addItemWithTitle:@"Last Saved Version" action:@selector(revertDocumentToSaved:) keyEquivalent:@""]
            setTag:kLastSavedTag];
        [sub addItem:[NSMenuItem separatorItem]];
        [sub addItemWithTitle:@"Browse All Versions…" action:@selector(browseDocumentVersions:) keyEquivalent:@""];
        [item setTitle:@"Revert To"];
        [item setAction:NULL];
        [item setSubmenu:sub];
        return [self fileURL] != nil;
    }
    if ([item action] == @selector(browseDocumentVersions:))
        return [self fileURL] != nil;
    return [self validateUserInterfaceItem:item];
}

@end

@implementation NSDocumentController (FinchMore)

/* A document window kept from the last launch (NSWindowRestoration.m): its document
   reopened from its file, or from its autosaved copy when it had unsaved changes (an
   untitled one has only that), and asked for the window. */
+ (void)restoreWindowWithIdentifier:(NSUserInterfaceItemIdentifier)identifier state:(NSCoder *)state
                  completionHandler:(void (^)(NSWindow *, NSError *))completionHandler
{
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *path = [state decodeObjectForKey:@"FinchDocumentPath"];
    NSString *autosaved = [state decodeObjectForKey:@"FinchDocumentAutosavedPath"];
    NSURL *url = [path length] ? [NSURL fileURLWithPath:path] : nil;
    NSURL *contents = [autosaved length] && [fm fileExistsAtPath:autosaved] ? [NSURL fileURLWithPath:autosaved] : nil;
    if (!contents && url && [fm fileExistsAtPath:path])
        contents = url;
    if (!contents) {
        if (completionHandler)
            completionHandler(nil, [NSError errorWithDomain:NSCocoaErrorDomain code:NSFileNoSuchFileError userInfo:nil]);
        return;
    }
    NSDocumentController *dc = [NSDocumentController sharedDocumentController];
    NSDocument *open = url ? [dc documentForURL:url] : nil;
    if (open) {
        [open restoreDocumentWindowWithIdentifier:identifier state:state completionHandler:completionHandler];
        return;
    }
    [dc reopenDocumentForURL:url withContentsOfURL:contents display:NO
           completionHandler:^(NSDocument *doc, BOOL wasOpen, NSError *error) {
               NSString *name = [state decodeObjectForKey:@"FinchDocumentName"];
               if (doc && !url && [name length])
                   [doc setDisplayName:name];
               if (doc)
                   [doc restoreDocumentWindowWithIdentifier:identifier state:state completionHandler:completionHandler];
               else if (completionHandler)
                   completionHandler(nil, error);
           }];
}

- (void)beginOpenPanel:(NSOpenPanel *)openPanel forTypes:(NSArray<NSString *> *)types
     completionHandler:(void (^)(NSInteger))completionHandler
{
    if ([types count])
        [openPanel setAllowedFileTypes:types];
    [openPanel beginWithCompletionHandler:^(NSModalResponse r) {
        if (completionHandler)
            completionHandler(r);
    }];
}

- (void)presentError:(NSError *)error modalForWindow:(NSWindow *)window delegate:(id)delegate
    didPresentSelector:(SEL)didPresentSelector contextInfo:(void *)contextInfo
{
    [NSApp presentError:[self willPresentError:error] modalForWindow:window delegate:delegate
        didPresentSelector:didPresentSelector contextInfo:contextInfo];
}

- (BOOL)validateMenuItem:(NSMenuItem *)item
{
    /* as Apple's: a document that keeps versions shows Revert To, a submenu of its last
       saved version and the version browser, in place of Revert to Saved */
    enum { kLastSavedTag = 0x52564c53 };
    if ([item action] == @selector(revertDocumentToSaved:) && ![item submenu] && [item tag] != kLastSavedTag &&
        [[self class] preservesVersions]) {
        NSMenu *sub = [[[NSMenu alloc] initWithTitle:@"Revert To"] autorelease];
        [[sub addItemWithTitle:@"Last Saved Version" action:@selector(revertDocumentToSaved:) keyEquivalent:@""]
            setTag:kLastSavedTag];
        [sub addItem:[NSMenuItem separatorItem]];
        [sub addItemWithTitle:@"Browse All Versions…" action:@selector(browseDocumentVersions:) keyEquivalent:@""];
        [item setTitle:@"Revert To"];
        [item setAction:NULL];
        [item setSubmenu:sub];
        return [self fileURL] != nil;
    }
    if ([item action] == @selector(browseDocumentVersions:))
        return [self fileURL] != nil;
    return [self validateUserInterfaceItem:item];
}

@end
