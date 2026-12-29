/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * The network's services and the computer's name, as configd has them. An address, a mask and a router are only right
 * together, and an administrator is asked once for all of them: so here, alone among the panes, changes wait for
 * a button.
 */
#import "Settings.h"
#import <arpa/inet.h>

@interface NetworkPane () <NSTextFieldDelegate>
@end

@implementation NetworkPane {
    NSArray<Service *> *_services;
    NSString *_chosen, *_name;
    NSPopUpButton *_service, *_method;
    NSButton *_on, *_apply, *_back;
    NSTextField *_state, *_address, *_mask, *_router, *_servers, *_domains, *_computer, *_said;
    NSView *_foot;
    BOOL _changed, _busy;
}

- (NSString *)key { return @"network"; }
- (NSString *)name { return @"Network"; }
- (NSString *)symbol { return @"globe"; }
- (NSView *)foot { return _foot; }

- (void)fill:(Form *)f
{
    _service = popup(@"Service", self, @selector(choose:));
    _on = [NSButton checkboxWithTitle:@"In use" target:self action:@selector(edit:)];
    _method = popup(@"Address comes from", self, @selector(edit:));
    _address = field(@"Address", self), _mask = field(@"Subnet mask", self), _router = field(@"Router", self);
    _servers = field(@"Name servers", self), _domains = field(@"Search domains", self), _computer = field(@"Computer’s name", self);
    for (NSTextField *t in @[ _address, _mask, _router, _servers ])
        t.font = technical_font(12);
    [f heading:@"Service"];
    [f row:@"Service" control:_service wide:NO];
    [f row:@"" control:_on wide:NO];
    _state = [f note:@" "];
    [f heading:@"Address"];
    [f row:@"Comes from" control:_method wide:NO];
    [f row:@"Address" control:_address wide:NO];
    [f row:@"Subnet mask" control:_mask wide:NO];
    [f row:@"Router" control:_router wide:NO];
    [f heading:@"Names"];
    [f row:@"Name servers" control:_servers wide:YES];
    [f row:@"Search domains" control:_domains wide:YES];
    [f note:@"Several with commas between them. Without any, those the network gives are used."];
    [f heading:@"This computer"];
    [f row:@"Name" control:_computer wide:NO];
    _apply = [NSButton buttonWithTitle:@"Apply" target:self action:@selector(apply:)];
    _apply.keyEquivalent = @"\r";
    _back = [NSButton buttonWithTitle:@"Put Back" target:self action:@selector(putBack:)];
    _foot = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 480, 53)];
    NSBox *line = [[NSBox alloc] initWithFrame:NSMakeRect(0, 52, 480, 1)];
    line.boxType = NSBoxSeparator;
    line.autoresizingMask = NSViewWidthSizable;
    _said = [NSTextField wrappingLabelWithString:@""];
    _said.font = [NSFont systemFontOfSize:11];
    _said.selectable = NO;
    _said.frame = NSMakeRect(28, 10, 480 - 28 - 222, 32);
    _said.autoresizingMask = NSViewWidthSizable;
    _back.frame = NSMakeRect(480 - 216, 10, 92, 32);
    _apply.frame = NSMakeRect(480 - 118, 10, 92, 32);
    _back.autoresizingMask = _apply.autoresizingMask = NSViewMinXMargin;
    for (NSView *v in @[ line, _said, _back, _apply ])
        [_foot addSubview:v];
    __weak NetworkPane *me = self;
    watch_network(^{ [me refresh]; });
}

- (Service *)service
{
    for (Service *s in _services)
        if ([s.name isEqualToString:_chosen])
            return s;
    return _services.firstObject;
}

static NSString *
joined(NSArray *a)
{
    return [a componentsJoinedByString:@", "];
}

static NSArray<NSString *> *
parts(NSTextField *f)
{
    NSMutableArray *a = [NSMutableArray array];
    for (NSString *s in [f.stringValue componentsSeparatedByCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@", \t\n"]])
        if (s.length)
            [a addObject:s];
    return a;
}

- (void)refresh
{
    if (_changed || _busy) /* (not over what is being typed) */
        return;
    _services = network_services();
    _name = computer_name();
    Service *s = self.service;
    _chosen = s.name;
    [_service removeAllItems];
    for (Service *each in _services)
        [_service.menu addItemWithTitle:each.name action:nil keyEquivalent:@""];
    [_service selectItemAtIndex:s ? (NSInteger)[_services indexOfObject:s] : -1];
    [_method removeAllItems];
    [_method addItemsWithTitles:@[ @"The network", @"Here, by hand" ]];
    _method.itemArray[0].representedObject = @"DHCP";
    _method.itemArray[1].representedObject = @"Manual";
    NSInteger method = s ? [_method indexOfItemWithRepresentedObject:s.method] : 0;
    if (method < 0) { /* (as another program has set it; it can be kept) */
        [_method addItemWithTitle:s.method.length ? s.method : @"Nowhere"];
        _method.lastItem.representedObject = s.method;
        method = 2;
    }
    [_method selectItemAtIndex:method];
    _on.state = s.on ? NSControlStateValueOn : NSControlStateValueOff;
    _address.stringValue = s.address ?: @"";
    _mask.stringValue = s.mask ?: @"";
    _router.stringValue = s.router ?: @"";
    _servers.stringValue = joined(s.servers) ?: @"";
    _domains.stringValue = joined(s.domains) ?: @"";
    _servers.placeholderString = joined(s.givenServers);
    _domains.placeholderString = joined(s.givenDomains);
    _computer.stringValue = _name;
    _state.stringValue = !s ? @"This computer has no network service." : !s.on ? @"Not in use." : s.connected ? @"Connected." : @"Not connected.";
    [self enable];
}

- (BOOL)byHand { return [_method.selectedItem.representedObject isEqual:@"Manual"]; }

- (void)enable
{
    BOOL any = _services.count > 0 && !_busy;
    _service.enabled = any && !_changed;
    for (NSControl *c in @[ _on, _method, _servers, _domains ])
        c.enabled = any;
    for (NSControl *c in @[ _address, _mask, _router ])
        c.enabled = any && self.byHand;
    _computer.enabled = !_busy;
    _apply.enabled = _back.enabled = _changed && !_busy;
}

- (void)say:(NSString *)text
{
    if ([_said.stringValue isEqualToString:text])
        return;
    _said.stringValue = text;
    if (text.length)
        NSAccessibilityPostNotificationWithUserInfo(NSApp, NSAccessibilityAnnouncementRequestedNotification, @{NSAccessibilityAnnouncementKey : text});
}

- (void)choose:(id)sender
{
    _chosen = _service.titleOfSelectedItem;
    [self say:@""];
    [self refresh];
}

- (void)edit:(id)sender
{
    _changed = YES;
    [self say:@""];
    [self enable];
}

- (void)controlTextDidChange:(NSNotification *)n { [self edit:n.object]; }

- (void)putBack:(id)sender
{
    _changed = NO;
    [self say:@""];
    [self refresh];
}

static BOOL
is_address(NSString *s, BOOL six)
{
    struct in6_addr a;
    return inet_pton(AF_INET, s.UTF8String, &a) == 1 || (six && inet_pton(AF_INET6, s.UTF8String, &a) == 1);
}

static BOOL
is_mask(NSString *s)
{
    struct in_addr a;
    if (inet_pton(AF_INET, s.UTF8String, &a) != 1)
        return NO;
    uint32_t rest = ~ntohl(a.s_addr);
    return a.s_addr && !(rest & (rest + 1)); /* (ones, then zeros) */
}

/* networksetup's arguments for what is different, or what is wrong with it. */
- (NSArray *)runs:(NSString **)wrong
{
    NSMutableArray *runs = [NSMutableArray array];
    Service *s = self.service;
    if (s) {
        NSString *method = _method.selectedItem.representedObject;
        if (self.byHand) {
            if (!is_address(_address.stringValue, NO))
                *wrong = @"The address isn’t one: it’s four numbers up to 255, as in 192.0.2.10.";
            else if (!is_mask(_mask.stringValue))
                *wrong = @"The subnet mask isn’t one, as 255.255.255.0 is.";
            else if (!is_address(_router.stringValue, NO))
                *wrong = @"The router’s address isn’t one: it’s four numbers up to 255, as in 192.0.2.1.";
            else if (![s.method isEqualToString:method] || ![s.address isEqualToString:_address.stringValue] ||
                     ![s.mask isEqualToString:_mask.stringValue] || ![s.router isEqualToString:_router.stringValue])
                [runs addObject:@[ @"-setmanual", s.name, _address.stringValue, _mask.stringValue, _router.stringValue ]];
        } else if (![s.method isEqualToString:method])
            [runs addObject:@[ @"-setdhcp", s.name ]];
        NSArray *servers = parts(_servers), *domains = parts(_domains);
        for (NSString *a in servers)
            if (!is_address(a, YES))
                *wrong = [NSString stringWithFormat:@"“%@” isn’t the address of a name server.", a];
        if (![servers isEqualToArray:s.servers])
            [runs addObject:[@[ @"-setdnsservers", s.name ] arrayByAddingObjectsFromArray:servers.count ? servers : @[ @"Empty" ]]];
        if (![domains isEqualToArray:s.domains])
            [runs addObject:[@[ @"-setsearchdomains", s.name ] arrayByAddingObjectsFromArray:domains.count ? domains : @[ @"Empty" ]]];
        BOOL on = _on.state == NSControlStateValueOn;
        if (on != s.on)
            [runs addObject:@[ @"-setnetworkserviceenabled", s.name, on ? @"on" : @"off" ]];
    }
    NSString *name = [_computer.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    if (!name.length)
        *wrong = @"The computer needs a name.";
    else if (![name isEqualToString:_name])
        [runs addObject:@[ @"-setcomputername", name ]];
    return *wrong ? nil : runs;
}

/* (once Return, which may have asked for it, is done with the field it was typed in) */
- (void)apply:(id)sender
{
    dispatch_async(dispatch_get_main_queue(), ^{ [self apply]; });
}

- (void)apply
{
    if (_busy || !_changed)
        return;
    NSString *wrong = nil;
    NSArray *runs = [self runs:&wrong];
    if (wrong) {
        [self say:wrong];
        return;
    }
    if (!runs.count) {
        [self putBack:nil];
        return;
    }
    /* (what has the keyboard has it again afterwards) */
    id at = _foot.window.firstResponder;
    if ([at isKindOfClass:[NSTextView class]] && [at isFieldEditor])
        at = [at delegate];
    _busy = YES;
    [self enable];
    as_administrator(@"/usr/sbin/networksetup", runs, nil, ^(NSString *failed) {
        self->_busy = NO;
        if (failed) { /* (cancelled or refused: what was typed is still there) */
            [self enable];
            [self say:failed];
        } else
            [self putBack:nil];
        if ([at isKindOfClass:[NSControl class]] && [at isEnabled])
            [self->_foot.window makeFirstResponder:at];
    });
}

@end
