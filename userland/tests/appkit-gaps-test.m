/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* Local AppKit values and APIs that do not need a screen, printer or Apple service. */
#import <AppKit/AppKit.h>
#import <CoreImage/CoreImage.h>
#import <objc/runtime.h>

static void
out(NSString *format, ...)
{
    va_list args;
    va_start(args, format);
    NSString *text = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);
    printf("%s\n", text.UTF8String);
}

static void
show_size(NSString *label, NSSize size)
{
    printf("  %s %.0f x %.0f\n", label.UTF8String, size.width, size.height);
}

static void
printing(void)
{
    out(@"printing:");
    show_size(@"letter", [NSPrintInfo sizeForPaperName:@"na-letter"]);
    show_size(@"a4", [NSPrintInfo sizeForPaperName:@"iso-a4"]);
    show_size(@"unknown", [NSPrintInfo sizeForPaperName:@"no-such-paper"]);

    NSPDFInfo *pdf = [NSPDFInfo new];
    pdf.URL = [NSURL fileURLWithPath:@"/Finch-test.pdf"];
    [pdf.attributes addEntriesFromDictionary:@{NSPrintCopies : @3, @"FinchTestAttribute" : @"kept"}];
    NSPrintInfo *info = [[NSPrintInfo alloc] init];
    [info takeSettingsFromPDFInfo:pdf];
    out(@"  PDF settings copies %ld custom %@", (long)[info.dictionary[NSPrintCopies] integerValue], info.dictionary[@"FinchTestAttribute"]);

    NSView *view = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 100, 40)];
    NSPrintOperation *operation = [NSPrintOperation printOperationWithView:view printInfo:info];
    NSView *accessory = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 20, 10)];
    operation.accessoryView = accessory;
    operation.jobStyleHint = @"FinchTestStyle";
    [operation setShowPanels:NO];
    out(@"  operation accessory %d style %@ old-panels %d print %d progress %d", operation.accessoryView == accessory,
           operation.jobStyleHint, operation.showPanels, operation.showsPrintPanel, operation.showsProgressPanel);

    NSPrintPanel *panel = [NSPrintPanel printPanel];
    panel.defaultButtonTitle = @"Continue";
    panel.accessoryView = accessory;
    panel.jobStyleHint = @"FinchTestStyle";
    [panel updateFromPrintInfo];
    [panel finalWritePrintInfo];
    out(@"  print panel title %@ accessory %d controllers %lu style %@", panel.defaultButtonTitle,
           panel.accessoryView == accessory, (unsigned long)panel.accessoryControllers.count, panel.jobStyleHint);

    NSPageLayout *layout = [NSPageLayout pageLayout];
    layout.accessoryView = accessory;
    [layout readPrintInfo];
    [layout writePrintInfo];
    out(@"  page layout accessory %d controllers %lu", layout.accessoryView == accessory, (unsigned long)layout.accessoryControllers.count);
}

static void
text_values(void)
{
    out(@"text values:");
    NSTextAlternatives *alternatives = [[NSTextAlternatives alloc] initWithPrimaryString:@"color" alternativeStrings:@[@"colour", @"hue"]];
    __block NSString *selected = nil;
    id observer = [[NSNotificationCenter defaultCenter] addObserverForName:NSTextAlternativesSelectedAlternativeStringNotification
                                                                     object:nil
                                                                      queue:nil
                                                                 usingBlock:^(NSNotification *note) {
        selected = [note.object isKindOfClass:[NSString class]]
                        ? note.object
                        : note.userInfo[@"NSAlternativeString"];
    }];
    [alternatives noteSelectedAlternativeString:@"colour"];
    out(@"  alternatives %@ %@ selected %@", alternatives.primaryString, [alternatives.alternativeStrings componentsJoinedByString:@","], selected);
    [[NSNotificationCenter defaultCenter] removeObserver:observer];

    NSFont *font = [NSFont fontWithName:@"Helvetica" size:12];
    NSGlyphInfo *glyph = [NSGlyphInfo glyphInfoWithGlyphName:@"A" forFont:font baseString:@"A"];
    NSGlyphInfo *character = [NSGlyphInfo glyphInfoWithCharacterIdentifier:65 collection:NSIdentityMappingCharacterCollection baseString:@"A"];
    out(@"  glyph %@ %u %@ name %@; character %lu collection %lu", glyph.baseString, glyph.glyphID, glyph.characterCollection == NSIdentityMappingCharacterCollection ? @"identity" : @"other",
           glyph.glyphName, (unsigned long)character.characterIdentifier, (unsigned long)character.characterCollection);

    NSTextList *list = [[NSTextList alloc] initWithMarkerFormat:NSTextListMarkerDecimal options:0];
    NSAttributedString *first = [[NSAttributedString alloc] initWithString:@"first"];
    NSAttributedString *second = [[NSAttributedString alloc] initWithString:@"second"];
    NSTextListElement *a = [NSTextListElement textListElementWithContents:first markerAttributes:nil textList:list childElements:nil];
    NSTextListElement *b = [NSTextListElement textListElementWithContents:second markerAttributes:nil textList:list childElements:nil];
    NSTextListElement *group = [NSTextListElement textListElementWithChildElements:@[a, b] textList:list nestingLevel:0];
    out(@"  list children %lu parent %d; content %@ display %@", (unsigned long)group.childElements.count,
           a.parentElement == group, a.contents.string, a.attributedString.string);

    NSCollectionViewUpdateItem *update = [[NSCollectionViewUpdateItem alloc] init];
    out(@"  collection update action %ld before %d after %d", (long)update.updateAction,
           update.indexPathBeforeUpdate != nil, update.indexPathAfterUpdate != nil);

    NSMutableAttributedString *edited = [[NSMutableAttributedString alloc] initWithString:@"ab\ncd"];
    [edited setAlignment:NSTextAlignmentCenter range:NSMakeRange(0, 2)];
    [edited superscriptRange:NSMakeRange(0, 1)];
    [edited subscriptRange:NSMakeRange(0, 1)];
    out(@"  edits align %ld script %ld", (long)[[edited attribute:NSParagraphStyleAttributeName atIndex:0 effectiveRange:NULL] alignment],
           (long)[[edited attribute:NSSuperscriptAttributeName atIndex:0 effectiveRange:NULL] integerValue]);
    [edited unscriptRange:NSMakeRange(0, 1)];
    out(@"  unscript %d", [edited attribute:NSSuperscriptAttributeName atIndex:0 effectiveRange:NULL] != nil);
    [edited applyFontTraits:NSBoldFontMask range:NSMakeRange(0, 1)];
    NSFont *bold = [edited attribute:NSFontAttributeName atIndex:0 effectiveRange:NULL];
    out(@"  bold trait %d", ([NSFontManager.sharedFontManager traitsOfFont:bold] & NSBoldFontMask) != 0);

    NSArray *fileTypes = [NSAttributedString textFileTypes];
    NSArray *pasteboardTypes = [NSAttributedString textPasteboardTypes];
    out(@"  text type counts %lu %lu; rtf %d; unfiltered pasteboard %@", (unsigned long)fileTypes.count,
        (unsigned long)pasteboardTypes.count, [fileTypes containsObject:@"rtf"],
        [[NSAttributedString textUnfilteredPasteboardTypes] componentsJoinedByString:@","]);

    NSData *htmlData = [@"<html><body><p>sample</p></body></html>" dataUsingEncoding:NSUTF8StringEncoding];
    NSAttributedString *html = [[NSAttributedString alloc] initWithHTML:htmlData documentAttributes:NULL];
    NSMutableAttributedString *plain = [[NSMutableAttributedString alloc] initWithString:@""];
    BOOL read = [plain readFromData:[@"plain text" dataUsingEncoding:NSUTF8StringEncoding]
                            options:@{NSDocumentTypeDocumentOption : NSPlainTextDocumentType}
                 documentAttributes:NULL
                              error:NULL];
    out(@"  document reads HTML '%@', plain %d '%@'", html.string, read, plain.string);
}

static void
appkit_additions(void)
{
    out(@"AppKit additions:");
    NSAttributedString *words = [[NSAttributedString alloc] initWithString:@"one two three"];
    NSMutableString *lineBreaks = [NSMutableString string];
    for (NSNumber *location in @[@0, @1, @3, @4, @5, @7, @8, @9, @13])
        [lineBreaks appendFormat:@"%lu,", (unsigned long)[words lineBreakBeforeIndex:location.unsignedIntegerValue
                                                                             withinRange:NSMakeRange(0, words.length)]];
    NSUInteger hyphenIndex = [[[NSAttributedString alloc] initWithString:@"cat"]
        lineBreakByHyphenatingBeforeIndex:3 withinRange:NSMakeRange(0, 3)];
    out(@"  line breaks %@ hyphen %lu", lineBreaks, (unsigned long)hyphenIndex);

    NSMutableAttributedString *oldRead = [[NSMutableAttributedString alloc] initWithString:@"old"];
    BOOL read = [oldRead readFromData:[@"new text" dataUsingEncoding:NSUTF8StringEncoding]
                              options:@{NSDocumentTypeDocumentOption : NSPlainTextDocumentType}
                   documentAttributes:NULL];
    out(@"  old document reader %d '%@'", read, oldRead.string);

    NSSpellChecker *checker = [NSSpellChecker sharedSpellChecker];
    [checker learnWord:@"FinchSpellTest"];
    BOOL learned = [checker hasLearnedWord:@"FinchSpellTest"];
    [checker forgetWord:@"FinchSpellTest"];
    BOOL forgotten = ![checker hasLearnedWord:@"FinchSpellTest"];
    out(@"  learned word %d forgotten %d autospace %d %d", learned, forgotten,
        [checker deletesAutospaceBetweenString:@"word " andString:@"." language:@"en"],
        [checker deletesAutospaceBetweenString:@"word " andString:@"next" language:@"en"]);
    NSMutableString *autospaceRules = [NSMutableString string];
    for (NSString *next in @[@",", @".", @";", @":", @"?", @"!", @")", @"]", @"}", @"(", @"[", @"@", @"'", @"\"", @"…", @"—"])
        [autospaceRules appendFormat:@"%d", [checker deletesAutospaceBetweenString:@"word " andString:next language:@"en"]];
    out(@"  autospace rules %@ no prior space %d", autospaceRules,
        [checker deletesAutospaceBetweenString:@"word" andString:@"." language:@"en"]);

    NSPrinter *printer = [[NSPrinter alloc] init];
    NSPrinter *missing = [NSPrinter printerWithName:@"Finch no such printer" domain:nil includeUnavailable:YES];
    out(@"  printer %@ %@ language %ld color %d table %ld paper %.0f %.0f missing %d %@ %@ %@",
        printer.name, printer.type, (long)printer.languageLevel, printer.isColor,
        (long)[printer statusForTable:@"Finch test table"],
        [printer pageSizeForPaper:@"na-letter"].width, [printer pageSizeForPaper:@"na-letter"].height,
        missing != nil, printer.domain, printer.host, printer.note);
    out(@"  printer table values %d %d %.0f %d %@ %@ binary %d font %d reverse %d image %.0f %.0f",
        [printer isKey:@"FinchKey" inTable:@"FinchTable"], [printer booleanForKey:@"FinchKey" inTable:@"FinchTable"],
        [printer floatForKey:@"FinchKey" inTable:@"FinchTable"], [printer intForKey:@"FinchKey" inTable:@"FinchTable"],
        [printer stringForKey:@"FinchKey" inTable:@"FinchTable"], [printer stringListForKey:@"FinchKey" inTable:@"FinchTable"],
        printer.acceptsBinary, [printer isFontAvailable:@"Finch Test Font"], printer.isOutputStackInReverseOrder,
        [printer imageRectForPaper:@"na-letter"].size.width, [printer imageRectForPaper:@"na-letter"].size.height);

    NSFileWrapper *wrapper = [[NSFileWrapper alloc] initRegularFileWithContents:[NSData data]];
    NSImage *icon = [[NSImage alloc] initWithSize:NSMakeSize(8, 8)];
    BOOL initiallyNoIcon = wrapper.icon == nil;
    wrapper.icon = icon;
    BOOL retainedIcon = wrapper.icon != nil && wrapper.icon.size.width == 8;
    wrapper.icon = nil;
    out(@"  file wrapper icon initially nil %d held %d cleared %d", initiallyNoIcon, retainedIcon, wrapper.icon == nil);

    NSItemProvider *provider = [[NSItemProvider alloc] init];
    out(@"  item provider frames %.0f %.0f %.0f %.0f size %.0f %.0f", provider.sourceFrame.origin.x,
        provider.sourceFrame.origin.y, provider.containerFrame.size.width, provider.containerFrame.size.height,
        provider.preferredPresentationSize.width, provider.preferredPresentationSize.height);

    NSItemBadge *zero = [NSItemBadge badgeWithCount:0];
    NSItemBadge *count = [NSItemBadge badgeWithCount:1234];
    NSItemBadge *negative = [NSItemBadge badgeWithCount:-4];
    NSItemBadge *indicator = [NSItemBadge indicatorBadge];
    NSMutableString *mutableText = [NSMutableString stringWithString:@"New"];
    NSItemBadge *textBadge = [NSItemBadge badgeWithText:mutableText];
    [mutableText appendString:@" item"];
    NSItemBadge *plainBadge = [[NSItemBadge alloc] init];
    NSToolbarItem *toolbarItem = [[NSToolbarItem alloc] initWithItemIdentifier:@"badge-test"];
    toolbarItem.badge = count;
    NSToolbarItem *toolbarCopy = [toolbarItem copy];
    out(@"  toolbar badges %@ %@ %@ indicator '%@' text '%@' init '%@' attached %d copy nil %d",
        zero.text, count.text, negative.text, indicator.text, textBadge.text, plainBadge.text,
        toolbarItem.badge == count, toolbarCopy.badge == nil);

    NSView *regionView = [[NSView alloc] initWithFrame:NSMakeRect(10, 20, 100, 60)];
    regionView.additionalSafeAreaInsets = NSEdgeInsetsMake(3, 4, 5, 6);
    NSViewLayoutRegion *safeRegion = [NSViewLayoutRegion safeAreaLayoutRegionWithCornerAdaptation:NSViewLayoutRegionAdaptivityAxisNone];
    NSViewLayoutRegion *wideRegion = [NSViewLayoutRegion safeAreaLayoutRegionWithCornerAdaptation:NSViewLayoutRegionAdaptivityAxisHorizontal];
    NSViewLayoutRegion *marginsRegion = [NSViewLayoutRegion marginsLayoutRegionWithCornerAdaptation:NSViewLayoutRegionAdaptivityAxisNone];
    NSEdgeInsets safeInsets = [regionView edgeInsetsForLayoutRegion:safeRegion];
    NSEdgeInsets marginsInsets = [regionView edgeInsetsForLayoutRegion:marginsRegion];
    out(@"  layout regions safe %.0f %.0f %.0f %.0f %@; margins %.0f %.0f %.0f %.0f %@; horizontal same %d guides %d %d",
        safeInsets.top, safeInsets.left, safeInsets.bottom, safeInsets.right,
        NSStringFromRect([regionView rectForLayoutRegion:safeRegion]),
        marginsInsets.top, marginsInsets.left, marginsInsets.bottom, marginsInsets.right,
        NSStringFromRect([regionView rectForLayoutRegion:marginsRegion]),
        NSEqualRects([regionView rectForLayoutRegion:safeRegion], [regionView rectForLayoutRegion:wideRegion]),
        [regionView layoutGuideForLayoutRegion:safeRegion] == regionView.safeAreaLayoutGuide,
        [regionView layoutGuideForLayoutRegion:marginsRegion] == regionView.safeAreaLayoutGuide);

    NSSharingCollaborationModeRestriction *copyRestriction =
        [[NSSharingCollaborationModeRestriction alloc] initWithDisabledMode:NSSharingCollaborationModeSendCopy];
    NSSharingCollaborationModeRestriction *messageRestriction =
        [[NSSharingCollaborationModeRestriction alloc] initWithDisabledMode:NSSharingCollaborationModeCollaborate
                                                                    alertTitle:@"Restricted"
                                                                  alertMessage:@"This account cannot share." ];
    NSSharingCollaborationModeRestriction *dismissRestriction =
        [[NSSharingCollaborationModeRestriction alloc] initWithDisabledMode:NSSharingCollaborationModeCollaborate
                                                                    alertTitle:@"Restricted"
                                                                  alertMessage:@"This account cannot share."
                                                   alertDismissButtonTitle:@"Close"];
    NSURL *recoveryURL = [NSURL URLWithString:@"https://example.invalid/recover"];
    NSSharingCollaborationModeRestriction *recoveryRestriction =
        [[NSSharingCollaborationModeRestriction alloc] initWithDisabledMode:NSSharingCollaborationModeCollaborate
                                                                    alertTitle:@"Restricted"
                                                                  alertMessage:@"This account cannot share."
                                                   alertDismissButtonTitle:@"Close"
                                           alertRecoverySuggestionButtonTitle:@"Review account"
                                     alertRecoverySuggestionButtonLaunchURL:recoveryURL];
    NSError *archiveError = nil;
    NSData *restrictionArchive = [NSKeyedArchiver archivedDataWithRootObject:recoveryRestriction
                                                       requiringSecureCoding:YES
                                                                       error:&archiveError];
    NSSharingCollaborationModeRestriction *decodedRestriction = restrictionArchive ?
        [NSKeyedUnarchiver unarchivedObjectOfClass:[NSSharingCollaborationModeRestriction class]
                                           fromData:restrictionArchive
                                              error:&archiveError] : nil;
    NSSharingCollaborationModeRestriction *restrictionCopy = [recoveryRestriction copy];
    out(@"  share restrictions modes %ld %ld default %@ %@; alert %@ %@ dismiss %@ recovery %@ %@ secure %d copy same %d archive %d",
        (long)copyRestriction.disabledMode, (long)messageRestriction.disabledMode,
        copyRestriction.alertTitle, copyRestriction.alertDismissButtonTitle,
        messageRestriction.alertTitle, messageRestriction.alertMessage,
        dismissRestriction.alertDismissButtonTitle,
        recoveryRestriction.alertRecoverySuggestionButtonTitle,
        recoveryRestriction.alertRecoverySuggestionButtonLaunchURL.absoluteString,
        [NSSharingCollaborationModeRestriction supportsSecureCoding], restrictionCopy == recoveryRestriction,
        decodedRestriction.disabledMode == recoveryRestriction.disabledMode &&
            [decodedRestriction.alertTitle isEqual:recoveryRestriction.alertTitle] &&
            [decodedRestriction.alertMessage isEqual:recoveryRestriction.alertMessage] &&
            [decodedRestriction.alertDismissButtonTitle isEqual:recoveryRestriction.alertDismissButtonTitle] &&
            [decodedRestriction.alertRecoverySuggestionButtonTitle isEqual:recoveryRestriction.alertRecoverySuggestionButtonTitle] &&
            [decodedRestriction.alertRecoverySuggestionButtonLaunchURL isEqual:recoveryRestriction.alertRecoverySuggestionButtonLaunchURL]);

    NSMutableDictionary *source = [NSMutableDictionary dictionaryWithDictionary:@{@"alpha" : @1, @"beta" : @2}];
    NSDictionaryController *controller = [[NSDictionaryController alloc] initWithContent:source];
    NSDictionaryControllerKeyValuePair *pair = [controller.arrangedObjects firstObject];
    controller.initialKey = @"gamma";
    controller.initialValue = @3;
    NSDictionaryControllerKeyValuePair *fresh = [controller newObject];
    out(@"  dictionary controller count %lu first %@=%@ localized %@ included %d new pair %d same content %d",
        (unsigned long)[controller.arrangedObjects count], pair.key, pair.value,
        pair.localizedKey, pair.isExplicitlyIncluded, [fresh isKindOfClass:[NSDictionaryControllerKeyValuePair class]],
        controller.content == source);
    controller.includedKeys = @[@"gamma"];
    controller.excludedKeys = @[@"beta"];
    controller.localizedKeyDictionary = @{@"alpha" : @"Alpha", @"gamma" : @"Gamma"};
    out(@"  included keys %@ pairs %@ excluded %d", [controller.includedKeys componentsJoinedByString:@","],
        [[controller.arrangedObjects valueForKey:@"localizedKey"] componentsJoinedByString:@","],
        [[controller.arrangedObjects filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"key == 'beta'"]] count] > 0);
    controller.includedKeys = @[];
    [controller addObject:fresh];
    out(@"  inserted dictionary %@ count %lu", controller.content, (unsigned long)[controller.arrangedObjects count]);
    NSDictionaryControllerKeyValuePair *edited = [controller.arrangedObjects firstObject];
    edited.value = @9;
    edited.key = @"renamed";
    out(@"  edited pair %@=%@ old key gone %d", edited.key, controller.content[@"renamed"], controller.content[@"alpha"] == nil);

    NSMenu *menu = [NSMenu new];
    BOOL handlesMenuChanged = [NSWindow respondsToSelector:@selector(menuChanged:)];
    if (handlesMenuChanged)
        [NSWindow menuChanged:menu];
    out(@"  deprecated window menu change %d", handlesMenuChanged);
}

static void
table_values(void)
{
    out(@"table diffable:");
    NSTableView *table = [[NSTableView alloc] initWithFrame:NSMakeRect(0, 0, 200, 100)];
    NSTableViewDiffableDataSource *source = [[NSTableViewDiffableDataSource alloc]
        initWithTableView:table
             cellProvider:^NSView *(NSTableView *view, NSTableColumn *column, NSInteger row, id identifier) {
                 return [[NSView alloc] initWithFrame:NSZeroRect];
             }];
    NSDiffableDataSourceSnapshot *snapshot = [NSDiffableDataSourceSnapshot new];
    [snapshot appendSectionsWithIdentifiers:@[@"one", @"two"]];
    [snapshot appendItemsWithIdentifiers:@[@"a", @"b"] intoSectionWithIdentifier:@"one"];
    [snapshot appendItemsWithIdentifiers:@[@"c"] intoSectionWithIdentifier:@"two"];
    __block BOOL completed = NO;
    [source applySnapshot:snapshot animatingDifferences:NO completion:^{ completed = YES; }];
    out(@"  rows %ld items %@ row-c %ld section-c %@ row-two %ld snapshot %ld/%ld completed %d animation %ld",
           (long)[source numberOfRowsInTableView:table], source.snapshot.itemIdentifiers,
           (long)[source rowForItemIdentifier:@"c"], [source sectionIdentifierForRow:2], (long)[source rowForSectionIdentifier:@"two"],
           (long)source.snapshot.numberOfSections, (long)source.snapshot.numberOfItems, completed, (long)source.defaultRowAnimation);
}

static void
pasteboard_values(void)
{
    out(@"pasteboard:");
    NSPasteboard *pasteboard = [NSPasteboard pasteboardWithName:@"Finch AppKit Gaps Test"];
    [pasteboard clearContents];
    NSPasteboardItem *one = [NSPasteboardItem new];
    NSPasteboardItem *two = [NSPasteboardItem new];
    [one setString:@"one" forType:NSPasteboardTypeString];
    [two setString:@"two" forType:NSPasteboardTypeString];
    [pasteboard writeObjects:@[one, two]];
    NSArray *items = pasteboard.pasteboardItems;
    out(@"  items %lu indices %lu %lu missing %lu", (unsigned long)items.count,
           (unsigned long)[pasteboard indexOfPasteboardItem:items[0]], (unsigned long)[pasteboard indexOfPasteboardItem:items[1]],
           (unsigned long)[pasteboard indexOfPasteboardItem:one]);

    NSFileWrapper *wrapper = [[NSFileWrapper alloc] initRegularFileWithContents:[@"file body" dataUsingEncoding:NSUTF8StringEncoding]];
    wrapper.preferredFilename = @"sample.txt";
    BOOL wrote = [pasteboard writeFileWrapper:wrapper];
    NSFileWrapper *read = [pasteboard readFileWrapper];
    NSString *contents = [[NSString alloc] initWithData:read.regularFileContents encoding:NSUTF8StringEncoding];
    out(@"  file wrapper wrote %d contents %@", wrote, contents);

    [pasteboard clearContents];
    NSURL *url = [NSURL fileURLWithPath:@"/Finch-test.txt"];
    [url writeToPasteboard:pasteboard];
    [pasteboard clearContents];
    [pasteboard setString:url.absoluteString forType:NSPasteboardTypeFileURL];
    NSArray *urlTypes = pasteboard.types;
    out(@"  URL %@ file-type %d raw %@", [NSURL URLFromPasteboard:pasteboard].absoluteString,
        [urlTypes containsObject:NSPasteboardTypeFileURL], [pasteboard stringForType:NSPasteboardTypeFileURL]);

    CIColor *ci = [CIColor colorWithRed:0.25 green:0.5 blue:0.75 alpha:1];
    NSColor *color = [NSColor colorWithCIColor:ci];
    [pasteboard clearContents];
    [color writeToPasteboard:pasteboard];
    [pasteboard clearContents];
    [pasteboard writeObjects:@[color]];
    NSColor *readColor = [NSColor colorFromPasteboard:pasteboard];
    NSData *colorData = [pasteboard dataForType:NSPasteboardTypeColor];
    out(@"  CI color %.2f %.2f %.2f data %d read %d %.2f %.2f %.2f", color.redComponent, color.greenComponent, color.blueComponent,
        colorData.length > 0, readColor != nil, readColor.redComponent, readColor.greenComponent, readColor.blueComponent);
}

static void
accessibility_values(void)
{
    out(@"accessibility:");
    NSObject *object = [NSObject new];
    out(@"  plain object optional methods %d %d %d", [object respondsToSelector:@selector(accessibilityHitTest:)],
        [object respondsToSelector:@selector(accessibilityFocusedUIElement)],
        [object respondsToSelector:@selector(accessibilityNotifiesWhenDestroyed)]);

    NSAccessibilityElement *root = [NSAccessibilityElement new];
    root.accessibilityFrame = NSMakeRect(0, 0, 100, 100);
    NSAccessibilityElement *child = [NSAccessibilityElement new];
    child.accessibilityFrame = NSMakeRect(10, 10, 20, 20);
    [root accessibilityAddChildElement:child];
    BOOL supportsHitTesting = [root respondsToSelector:@selector(accessibilityHitTest:)];
    BOOL supportsFocus = [root respondsToSelector:@selector(accessibilityFocusedUIElement)];
    BOOL supportsDestructionNotice = [root respondsToSelector:@selector(accessibilityNotifiesWhenDestroyed)];
    out(@"  element methods %d %d %d child hit %d outside self %d focus self %d destroyed notice %d",
        supportsHitTesting, supportsFocus, supportsDestructionNotice,
        supportsHitTesting && [root accessibilityHitTest:NSMakePoint(15, 15)] == child,
        supportsHitTesting && [root accessibilityHitTest:NSMakePoint(80, 80)] == root,
        supportsFocus && root.accessibilityFocusedUIElement == root,
        supportsDestructionNotice && root.accessibilityNotifiesWhenDestroyed);
}

static void
protocol_values(void)
{
    out(@"AppKit protocols:");
    Protocol *browserDelegate = @protocol(NSBrowserDelegate);
    Protocol *textFinderClient = @protocol(NSTextFinderClient);
    (void)browserDelegate;
    (void)textFinderClient;
    const char *names[] = {
        "NSWindowDelegate", "NSApplicationDelegate", "NSOutlineViewDelegate", "NSTableViewDelegate",
        "NSBrowserDelegate", "NSCollectionViewDelegate", "NSAccessibilityColor", "NSTextFinderClient",
    };
    NSUInteger found = 0;
    for (size_t i = 0; i < sizeof names / sizeof names[0]; i++)
        found += objc_getProtocol(names[i]) != nil;
    Protocol *window = objc_getProtocol("NSWindowDelegate");
    Protocol *app = objc_getProtocol("NSApplicationDelegate");
    Protocol *color = objc_getProtocol("NSAccessibilityColor");
    BOOL resize = protocol_getMethodDescription(window, sel_registerName("windowWillResize:toSize:"), NO, YES).name != NULL;
    BOOL terminate = protocol_getMethodDescription(app, sel_registerName("applicationShouldTerminate:"), NO, YES).name != NULL;
    BOOL colorName = protocol_getProperty(color, "accessibilityName", NO, YES) != NULL;
    out(@"  registered %lu/%lu methods %d %d color property %d", (unsigned long)found,
        (unsigned long)(sizeof names / sizeof names[0]), resize, terminate, colorName);
}

static void
text_insertion_indicator_values(void)
{
    out(@"text insertion indicator:");
    NSTextInsertionIndicator *indicator = [[NSTextInsertionIndicator alloc] initWithFrame:NSMakeRect(0, 0, 1, 16)];
    out(@"  defaults mode %ld options %ld default color %d", (long)indicator.displayMode,
        (long)indicator.automaticModeOptions, [indicator.color isEqual:[NSColor textInsertionPointColor]]);
    indicator.displayMode = NSTextInsertionIndicatorDisplayModeHidden;
    indicator.automaticModeOptions = NSTextInsertionIndicatorAutomaticModeOptionsShowWhileTracking;
    indicator.color = [NSColor redColor];
    __block BOOL inserted = NO;
    indicator.effectsViewInserter = ^(NSView *view) { inserted = view != nil; };
    indicator.effectsViewInserter([[NSView alloc] initWithFrame:NSZeroRect]);
    out(@"  changed mode %ld options %ld color red %.0f callback %d", (long)indicator.displayMode,
        (long)indicator.automaticModeOptions, indicator.color.redComponent, inserted);
}

/* Private classes WebKit uses, by name. */
@interface NSObject (KeyboardShortcut)
+ (id)shortcutWithKeyEquivalent:(NSString *)key modifierMask:(NSUInteger)mask;
+ (id)shortcutWithPreferencesEncoding:(NSString *)encoding;
- (NSString *)localizedDisplayName;
- (NSString *)preferencesEncoding;
- (NSString *)keyEquivalent;
- (NSUInteger)modifierMask;
- (BOOL)isEmpty;
- (BOOL)isFunctionKey;
- (id)initWithIdentifier:(NSString *)identifier text:(NSAttributedString *)text doCommit:(BOOL)commit;
- (NSAttributedString *)attributedStringValue;
- (BOOL)committed;
- (void)commit;
- (void)setNumberOfColumns:(NSUInteger)columns;
- (NSUInteger)numberOfRows;
- (void)setSwatchSize:(NSSize)size;
- (void)setColorList:(NSColorList *)list;
- (NSColor *)colorAtIndex:(NSUInteger)index;
@end

static void
webkit_classes(void)
{
    out(@"keyboard shortcuts:");
    Class shortcut = NSClassFromString(@"NSKeyboardShortcut");
    NSString *keys[] = {@"a", @"A", @"\u00e9", @"\u00df", @",", @" ", @"\r", @"\t", @"\b", @"\x7f", @"\x1b", @"\x03", @"\x19", @"ab", @"",
        @"\uF700", @"\uF701", @"\uF702", @"\uF703", @"\uF704", @"\uF70F", @"\uF72C", @"\uF72D", @"\uF729", @"\uF72B", @"\uF728",
        @"\uF727", @"\uF746"};
    NSUInteger all = NSEventModifierFlagCommand | NSEventModifierFlagShift | NSEventModifierFlagOption | NSEventModifierFlagControl;
    NSUInteger masks[] = {0, NSEventModifierFlagCommand, NSEventModifierFlagShift, all, all | NSEventModifierFlagFunction};
    for (size_t i = 0; i < sizeof keys / sizeof *keys; i++)
        for (size_t j = 0; j < sizeof masks / sizeof *masks; j++) {
            id s = [shortcut shortcutWithKeyEquivalent:keys[i] modifierMask:masks[j]];
            out(@"  %zu %zu %@ %@ empty %d function %d", i, j, [s localizedDisplayName], [s preferencesEncoding], [s isEmpty], [s isFunctionKey]);
        }
    for (NSString *text in @[@"@a", @"$@b", @"^~$@F", @"x", @"", @"@"]) {
        id s = [shortcut shortcutWithPreferencesEncoding:text];
        out(@"  from '%@': '%@' %lx", text, [s keyEquivalent], (unsigned long)[s modifierMask]);
    }
    out(@"  equal %d %d", [[shortcut shortcutWithKeyEquivalent:@"a" modifierMask:all] isEqual:[shortcut shortcutWithKeyEquivalent:@"a" modifierMask:all]],
        [[shortcut shortcutWithKeyEquivalent:@"a" modifierMask:all] isEqual:[shortcut shortcutWithKeyEquivalent:@"a" modifierMask:0]]);

    out(@"text placeholder:");
    id observer = [NSNotificationCenter.defaultCenter addObserverForName:@"NSTextPlaceholderWasCommittedNotification" object:nil queue:nil
        usingBlock:^(NSNotification *note) { out(@"  committed %@", note.userInfo[@"IMKTextPlaceholderIdentifier"]); }];
    id placeholder = [[NSClassFromString(@"NSTextPlaceholder") alloc] initWithIdentifier:@"one"
        text:[[NSAttributedString alloc] initWithString:@"text"] doCommit:NO];
    out(@"  %@ %d", [[placeholder attributedStringValue] string], [placeholder committed]);
    [placeholder commit];
    out(@"  committed %d", [placeholder committed]);
    [NSNotificationCenter.defaultCenter removeObserver:observer];

    out(@"colour matrix:");
    NSColorList *list = [[NSColorList alloc] init];
    for (NSUInteger i = 0; i < 14; i++)
        [list insertColor:[NSColor colorWithWhite:i / 14.0 alpha:1] key:[NSString stringWithFormat:@"%lu", (unsigned long)i] atIndex:i];
    NSView *matrix = [[NSClassFromString(@"NSColorPickerMatrixView") alloc] initWithFrame:NSMakeRect(0, 0, 200, 200)];
    [(id)matrix setColorList:list];
    for (NSUInteger columns = 5; columns <= 14; columns += 9) {
        [(id)matrix setNumberOfColumns:columns];
        [(id)matrix setSwatchSize:NSMakeSize(columns, 13)];
        out(@"  %lu columns, %lu rows", (unsigned long)columns, (unsigned long)[(id)matrix numberOfRows]);
        show_size(@"size", matrix.intrinsicContentSize);
    }
    out(@"  colour 7 %.2f", [[(id)matrix colorAtIndex:7] whiteComponent]);
    NSColorWell *well = [[NSClassFromString(@"NSPopoverColorWell") alloc] initWithFrame:NSMakeRect(0, 0, 40, 20)];
    out(@"  popover well %d", [well isKindOfClass:[NSColorWell class]]);
}

@interface NSView (Geometry)
- (id)_observerForChangesInGeometryInWindow:(void (^)(NSView *))block;
@end

/* What tells SwiftUI's hosting views where they are: at once, at each change, and never once it is let go. */
static void
geometry_observers(void)
{
    out(@"geometry observers");
    NSWindow *window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 100, 100) styleMask:0 backing:NSBackingStoreBuffered defer:YES];
    NSView *view = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 10, 10)];
    __block int calls = 0;
    __weak id over;
    @autoreleasepool {
        id observer = [view _observerForChangesInGeometryInWindow:^(NSView *v) { calls += v == view; }];
        over = observer;
        out(@"  asked %d", calls);
        [window.contentView addSubview:view];
        out(@"  added %d", calls);
        [view setFrameOrigin:NSMakePoint(5, 5)];
        out(@"  moved %d", calls);
        [view setFrame:NSMakeRect(1, 1, 20, 20)];
        out(@"  moved and resized %d", calls);
        [view setFrameSize:NSMakeSize(30, 30)];
        out(@"  resized %d", calls);
        [window.contentView setFrameOrigin:NSMakePoint(13, 30)];
        out(@"  superview moved %d", calls);
        [view removeFromSuperview];
        out(@"  removed %d", calls);
        observer = nil;
    }
    calls = 0;
    [view setFrameOrigin:NSMakePoint(9, 5)];
    out(@"  let go %d %d", over == nil, calls);
}

int
main(void)
{
    @autoreleasepool {
        [NSApplication sharedApplication];
        printing();
        accessibility_values();
        protocol_values();
        text_insertion_indicator_values();
        text_values();
        appkit_additions();
        table_values();
        pasteboard_values();
        webkit_classes();
        geometry_observers();
    }
    return 0;
}
