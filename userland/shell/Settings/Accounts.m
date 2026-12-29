/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* The people who have an account here: one's own name and password, and accounts for others. */
#import "Settings.h"

enum { kShortest = 12 }; /* characters in a password (account_tools.h) */

#pragma mark - A question

/* A sheet with a form, which stays until what was typed is accepted or it's cancelled. */
@interface Question : NSObject <NSTextFieldDelegate>
@property (readonly) Form *form;
/* What is wrong with the answers, or nil; asked before `act`. */
@property (copy) NSString *(^check)(void);
@property (copy) void (^act)(Answer done);
@property (copy) void (^typed)(NSTextField *field);
@end

@implementation Question {
    NSWindow *_sheet;
    NSTextField *_said;
    NSButton *_yes, *_no;
    Question *_self; /* while it's open */
}

- (instancetype)initWithTitle:(NSString *)title verb:(NSString *)verb
{
    if ((self = [super init])) {
        _form = [[Form alloc] initWithFrame:NSMakeRect(0, 0, 480, 100)];
        [_form heading:title];
        _said = [NSTextField wrappingLabelWithString:@""];
        _said.font = [NSFont systemFontOfSize:11];
        _said.selectable = NO;
        _yes = [NSButton buttonWithTitle:verb target:self action:@selector(accept:)];
        _yes.keyEquivalent = @"\r";
        _no = [NSButton buttonWithTitle:@"Cancel" target:self action:@selector(cancel:)];
        _no.keyEquivalent = @"\e";
    }
    return self;
}

- (void)askOn:(NSWindow *)window
{
    enum { foot = 53, width = 480 };
    [_form settle];
    CGFloat height = NSHeight(_form.frame);
    _sheet = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, width, height + foot) styleMask:NSWindowStyleMaskTitled backing:NSBackingStoreBuffered defer:NO];
    _sheet.releasedWhenClosed = NO;
    NSView *all = _sheet.contentView;
    _form.frame = NSMakeRect(0, foot, width, height);
    _said.frame = NSMakeRect(28, 10, width - 28 - 222, 32);
    _no.frame = NSMakeRect(width - 216, 10, 92, 32);
    _yes.frame = NSMakeRect(width - 118, 10, 92, 32);
    for (NSView *v in @[ _form, _said, _no, _yes ])
        [all addSubview:v];
    [_sheet recalculateKeyViewLoop];
    for (NSView *v in _form.subviews)
        if ([v isKindOfClass:[NSTextField class]] && ((NSTextField *)v).editable) {
            _sheet.initialFirstResponder = v;
            break;
        }
    _self = self;
    [window beginSheet:_sheet completionHandler:^(NSModalResponse r) { self->_self = nil; }];
}

- (void)say:(NSString *)text
{
    _said.stringValue = text;
    if (text.length)
        NSAccessibilityPostNotificationWithUserInfo(NSApp, NSAccessibilityAnnouncementRequestedNotification, @{NSAccessibilityAnnouncementKey : text});
}

- (void)controlTextDidChange:(NSNotification *)n
{
    [self say:@""];
    if (_typed)
        _typed(n.object);
}

- (void)accept:(id)sender
{
    dispatch_async(dispatch_get_main_queue(), ^{ [self accept]; }); /* (once Return is done with the field) */
}

- (void)accept
{
    if (!_yes.enabled)
        return;
    NSString *wrong = _check();
    if (wrong) {
        [self say:wrong];
        return;
    }
    _yes.enabled = _no.enabled = NO;
    _act(^(NSString *wrong, NSString *but) {
        self->_yes.enabled = self->_no.enabled = YES;
        if (wrong)
            return [self say:wrong];
        NSWindow *window = self->_sheet.sheetParent;
        [self cancel:nil];
        if (but) { /* (it's done, so there's nothing to try again here) */
            NSAlert *a = [NSAlert new];
            a.messageText = but;
            [a beginSheetModalForWindow:window completionHandler:nil];
        }
    });
}

- (void)cancel:(id)sender
{
    NSWindow *sheet = _sheet; /* (ending it may let go of this object) */
    [sheet.sheetParent endSheet:sheet];
    [sheet orderOut:nil];
}

@end

static NSTextField *
secret(NSString *says, id delegate)
{
    NSSecureTextField *f = [[NSSecureTextField alloc] initWithFrame:NSMakeRect(0, 0, 260, 24)];
    f.delegate = delegate;
    [f setAccessibilityLabel:says];
    return f;
}

/* What is wrong with a new password, typed twice. */
static NSString *
wrong_password(NSTextField *once, NSTextField *again)
{
    if (once.stringValue.length < kShortest)
        return [NSString stringWithFormat:@"A password has %d characters or more.", kShortest];
    return [once.stringValue isEqualToString:again.stringValue] ? nil : @"The two new passwords aren’t the same.";
}

static NSString *
trimmed(NSTextField *f)
{
    return [f.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
}

/* (the account files have a place for commas and colons of their own) */
static NSString *
wrong_name(NSString *full)
{
    if (!full.length)
        return @"A name is needed.";
    return [full rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@",:"]].length ? @"A name can’t have a comma or a colon." : nil;
}

#pragma mark - The pane

@interface AccountsPane () <NSTableViewDataSource, NSTableViewDelegate>
@end

@implementation AccountsPane {
    NSTextField *_full, *_account;
    PaneTable *_list;
    NSArray<Person *> *_people;
}

- (NSString *)key { return @"accounts"; }
- (NSString *)name { return @"Accounts"; }
- (NSString *)symbol { return @"person.2"; }

static NSView *
pair(NSButton *a, NSButton *b)
{
    NSView *v = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 300, 32)];
    [a sizeToFit];
    [b sizeToFit];
    a.frame = NSMakeRect(-2, 0, NSWidth(a.frame) + 8, 32);
    b.frame = NSMakeRect(NSMaxX(a.frame) + 6, 0, NSWidth(b.frame) + 8, 32);
    [v addSubview:a];
    [v addSubview:b];
    return v;
}

- (void)fill:(Form *)f
{
    _full = [NSTextField labelWithString:@""];
    _account = [NSTextField labelWithString:@""];
    _account.font = technical_font(12);
    _full.frame = _account.frame = NSMakeRect(0, 0, 260, 17);
    [f heading:@"You"];
    [f row:@"Name" control:_full wide:YES];
    [f row:@"Account" control:_account wide:YES];
    [f row:@"" control:pair([NSButton buttonWithTitle:@"Change Name…" target:self action:@selector(changeName:)],
                            [NSButton buttonWithTitle:@"Change Password…" target:self action:@selector(changePassword:)]) wide:NO];
    _list = [[PaneTable alloc] initWithFrame:NSMakeRect(0, 0, 260, 150)];
    NSTableColumn *c = [[NSTableColumn alloc] initWithIdentifier:@"person"];
    c.width = 250;
    [_list addTableColumn:c];
    _list.headerView = nil;
    _list.rowHeight = 24;
    _list.columnAutoresizingStyle = NSTableViewLastColumnOnlyAutoresizingStyle;
    _list.backgroundColor = NSColor.clearColor;
    _list.dataSource = self;
    _list.delegate = self;
    [_list setAccessibilityLabel:@"People with an account"];
    [f heading:@"Everyone"];
    [f row:@"Accounts" control:[[ListFrame alloc] initWithFrame:NSMakeRect(0, 0, 260, 154) list:_list back:NSColor.controlBackgroundColor border:YES] wide:YES];
    NSButton *add = [NSButton buttonWithTitle:@"Add Account…" target:self action:@selector(add:)];
    [add sizeToFit];
    [f row:@"" control:add wide:NO];
    [f note:@"Adding one takes an administrator’s password."];
}

- (Person *)me
{
    for (Person *p in _people)
        if (p.me)
            return p;
    return nil;
}

- (void)refresh
{
    _people = people();
    Person *me = self.me;
    _full.stringValue = me.full ?: @"";
    _account.stringValue = me.name ?: @"";
    [_list reloadData];
}

- (NSInteger)numberOfRowsInTableView:(NSTableView *)t { return (NSInteger)_people.count; }

- (NSView *)tableView:(NSTableView *)t viewForTableColumn:(NSTableColumn *)c row:(NSInteger)row
{
    Person *p = _people[(NSUInteger)row];
    NSTableCellView *v = [[NSTableCellView alloc] initWithFrame:NSMakeRect(0, 0, 240, 24)];
    NSTextField *f = [NSTextField labelWithString:p.administrator ? [p.full stringByAppendingString:@", administrator"] : p.full];
    f.frame = NSMakeRect(2, 3, 236, 17);
    f.autoresizingMask = NSViewWidthSizable;
    f.lineBreakMode = NSLineBreakByTruncatingTail;
    [v addSubview:f];
    v.textField = f;
    return v;
}

- (void)changeName:(id)sender
{
    Question *q = [[Question alloc] initWithTitle:@"Your name" verb:@"Change"];
    NSTextField *full = field(@"Name", q), *password = secret(@"Your password", q);
    full.stringValue = self.me.full ?: @"";
    [q.form row:@"Name" control:full wide:NO];
    [q.form row:@"Your password" control:password wide:NO];
    q.check = ^{ return wrong_name(trimmed(full)); };
    q.act = ^(Answer done) {
        change_full_name(trimmed(full), password.stringValue, ^(NSString *wrong, NSString *but) {
            [self refresh];
            done(wrong, but);
        });
    };
    [q askOn:self.form.window];
}

- (void)changePassword:(id)sender
{
    Question *q = [[Question alloc] initWithTitle:@"Your password" verb:@"Change"];
    NSTextField *old = secret(@"Password now", q), *once = secret(@"New password", q), *again = secret(@"New password again", q);
    [q.form row:@"Password now" control:old wide:NO];
    [q.form row:@"New password" control:once wide:NO];
    [q.form row:@"Again" control:again wide:NO];
    [q.form note:[NSString stringWithFormat:@"%d characters or more.", kShortest]];
    q.check = ^{ return wrong_password(once, again); };
    q.act = ^(Answer done) { change_password(old.stringValue, once.stringValue, done); };
    [q askOn:self.form.window];
}

/* An account's name made of a full one, as the first account's is: "Ada Lovelace", adalovelace. */
static NSString *
suggested(NSString *full)
{
    NSMutableString *s = [NSMutableString string];
    NSString *plain = [full stringByApplyingTransform:NSStringTransformToLatin reverse:NO] ?: full;
    plain = [[plain stringByApplyingTransform:NSStringTransformStripDiacritics reverse:NO] ?: plain lowercaseString];
    for (NSUInteger i = 0; i < plain.length && s.length < 31; i++) {
        unichar c = [plain characterAtIndex:i];
        if ((c >= 'a' && c <= 'z') || (s.length && c >= '0' && c <= '9'))
            [s appendFormat:@"%C", c];
    }
    return s;
}

- (void)add:(id)sender
{
    Question *q = [[Question alloc] initWithTitle:@"A new account" verb:@"Add"];
    NSTextField *full = field(@"Name", q), *account = field(@"Account", q), *once = secret(@"Password", q), *again = secret(@"Password again", q);
    account.font = technical_font(12);
    NSButton *administrator = [NSButton checkboxWithTitle:@"Administrator" target:nil action:nil];
    [q.form row:@"Name" control:full wide:NO];
    [q.form row:@"Account" control:account wide:NO];
    [q.form row:@"Password" control:once wide:NO];
    [q.form row:@"Again" control:again wide:NO];
    [q.form row:@"" control:administrator wide:NO];
    [q.form note:[NSString stringWithFormat:@"The account’s name is also its home folder’s, and stays as it is. A password has %d characters or more.", kShortest]];
    __block BOOL own = NO; /* (typed, not suggested) */
    q.typed = ^(NSTextField *f) {
        if (f == account)
            own = account.stringValue.length > 0;
        else if (f == full && !own)
            account.stringValue = suggested(full.stringValue);
    };
    q.check = ^NSString * {
        NSString *wrong = wrong_name(trimmed(full));
        if (!wrong && [account.stringValue rangeOfString:@"^[a-z_][a-z0-9_.-]{0,30}$" options:NSRegularExpressionSearch].location == NSNotFound)
            wrong = @"The account’s name is small letters and digits, and starts with a letter or “_”.";
        return wrong ?: wrong_password(once, again);
    };
    q.act = ^(Answer done) {
        Person *p = [Person new];
        p.full = trimmed(full), p.name = account.stringValue, p.administrator = administrator.state == NSControlStateValueOn;
        add_person(p, once.stringValue, ^(NSString *wrong, NSString *but) {
            [self refresh];
            done(wrong, but);
        });
    };
    [q askOn:self.form.window];
}

@end
