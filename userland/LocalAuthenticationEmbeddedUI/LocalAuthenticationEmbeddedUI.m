/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * LocalAuthenticationEmbeddedUI: a view an app puts in its own window, that shows a Touch ID
 * or Watch symbol while the context it's paired with evaluates a policy. Finch has neither, so
 * its contexts refuse at once (LocalAuthentication.m) and the view stays empty, as Apple's does
 * until an evaluation begins.
 *
 * Not here: LARight's method for a prompt in a window (there's no LARight), and Apple's private
 * sheet and its constants.
 */
#import <AppKit/AppKit.h>
#import <LocalAuthentication/LocalAuthentication.h>
#import <LocalAuthenticationEmbeddedUI/LAAuthenticationView.h>

@implementation LAAuthenticationView {
    LAContext *_context;
}
@synthesize controlSize = _controlSize;

- (instancetype)initWithContext:(LAContext *)context
{
    return [self initWithContext:context controlSize:NSControlSizeRegular];
}

- (instancetype)initWithContext:(LAContext *)context controlSize:(NSControlSize)controlSize
{
    if ((self = [super initWithFrame:NSZeroRect])) {
        _context = context;
        _controlSize = controlSize;
        CGFloat width = controlSize == NSControlSizeSmall ? 32 : controlSize == NSControlSizeMini ? 16 : controlSize == NSControlSizeLarge ? 128 : 64;
        self.translatesAutoresizingMaskIntoConstraints = NO;
        [NSLayoutConstraint activateConstraints:@[
            [self.widthAnchor constraintEqualToConstant:width], [self.heightAnchor constraintEqualToAnchor:self.widthAnchor]
        ]];
    }
    return self;
}

- (LAContext *)context
{
    return _context;
}

@end
