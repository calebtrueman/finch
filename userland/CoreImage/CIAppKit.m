/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * What AppKit adds to Core Image: images made from bitmaps and drawn in the current
 * graphics context, and colours made from NSColors. AppKit is reached at run time (it
 * is there if anyone has an NSBitmapImageRep to give), so Core Image doesn't link it.
 */
#import <AppKit/AppKit.h>
#import <CoreImage/CoreImage.h>

@implementation CIImage (FinchAppKit)

- (instancetype)initWithBitmapImageRep:(NSBitmapImageRep *)rep
{
    CGImageRef image = [rep CGImage];
    if (!image) {
        [self release];
        return nil;
    }
    return [self initWithCGImage:image];
}

- (void)drawInRect:(NSRect)rect fromRect:(NSRect)from operation:(NSCompositingOperation)op fraction:(CGFloat)delta
{
    NSGraphicsContext *current = [NSClassFromString(@"NSGraphicsContext") currentContext];
    CGContextRef cg = [current CGContext];
    if (!cg || NSIsEmptyRect(rect) || NSIsEmptyRect(from))
        return;
    [current saveGraphicsState];
    [current setCompositingOperation:op];
    CGContextSetAlpha(cg, delta);
    [[CIContext contextWithCGContext:cg options:nil] drawImage:self inRect:NSRectToCGRect(rect) fromRect:NSRectToCGRect(from)];
    [current restoreGraphicsState];
}

- (void)drawAtPoint:(NSPoint)point fromRect:(NSRect)from operation:(NSCompositingOperation)op fraction:(CGFloat)delta
{
    [self drawInRect:(NSRect){point, from.size} fromRect:from operation:op fraction:delta];
}

@end

@implementation CIColor (FinchAppKit)
- (instancetype)initWithColor:(NSColor *)color { return [self initWithCGColor:[color CGColor]]; }
@end
