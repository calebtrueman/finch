/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * What size buttons are, by bezel, control size, font, title and image, and where layout takes their baselines.
 * Runs on Apple's AppKit and on Finch's; the output is compared. Titles are in Helvetica where their width counts,
 * whose stand-in on Finch is as wide.
 */
#import <AppKit/AppKit.h>
#include <dlfcn.h>
#include <stdio.h>

#define P(...) printf("%s\n", [[NSString stringWithFormat:__VA_ARGS__] UTF8String])

static NSString *Z(NSSize s) { return [NSString stringWithFormat:@"%g x %g", round(s.width * 10) / 10, s.height]; }
static NSFont *Helvetica(CGFloat size) { return [NSFont fontWithName:@"Helvetica" size:size]; }

static NSImage *Image(CGFloat w, CGFloat h)
{
    return [NSImage imageWithSize:NSMakeSize(w, h) flipped:NO drawingHandler:^BOOL(NSRect r) { (void)r; return YES; }];
}

/* Kinds: a bezel style, -1 without a border, -2 a checkbox, -3 a radio button. */
static NSButton *Button(NSString *title, int kind, int size, NSFont *font)
{
    NSButton *b = kind == -2   ? [NSButton checkboxWithTitle:title target:nil action:nil]
                  : kind == -3 ? [NSButton radioButtonWithTitle:title target:nil action:nil]
                               : [NSButton buttonWithTitle:title target:nil action:nil];
    if (kind >= -1) b.bordered = kind >= 0;
    if (kind >= 0) b.bezelStyle = kind;
    b.controlSize = size;
    b.font = font;
    return b;
}

int main(void)
{
    @autoreleasepool {
        [NSApplication sharedApplication];
        Dl_info i;
        dladdr((__bridge void *)[NSButton class], &i);
        fprintf(stderr, "AppKit: %s\n", i.dli_fname);
        static const int kinds[] = {-3, -2, -1, 0, 1, 2, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16};
        for (size_t k = 0; k < sizeof kinds / sizeof *kinds; k++)
            for (int size = 0; size < 5; size++) {
                int kind = kinds[k];
                NSMutableString *line = [NSMutableString stringWithFormat:@"kind %d size %d:", kind, size];
                for (int points = 9; points < 40; points += points < 15 ? 2 : 8) {
                    NSButton *b = Button(@"Hello", kind, size, Helvetica(points));
                    NSSize cell = b.cell.cellSize, outer = b.intrinsicContentSize;
                    [line appendFormat:@" %@", Z(cell)];
                    if (outer.width != cell.width || outer.height != cell.height) [line appendFormat:@" (%@)", Z(outer)];
                }
                P(@"%@", line);
                line = [NSMutableString stringWithString:@"   titles"];
                for (NSString *t in @[ @"", @"i", @"il", @"HHHH" ]) [line appendFormat:@" %@", Z(Button(t, kind, size, Helvetica(13)).cell.cellSize)];
                P(@"%@", line);
                line = [NSMutableString stringWithString:@"   baselines"];
                for (int points = 9; points < 40; points += points < 15 ? 2 : 8)
                    for (int system = 0; system < 2; system++) {
                        /* (a badge's in the system's font stays where 13 points have it; a small box is on half a point) */
                        if (system && (kind == 15 || (kind < -1 && points == 9))) continue;
                        NSButton *b = Button(@"Hello", kind, size, system ? [NSFont systemFontOfSize:points] : Helvetica(points));
                        [b sizeToFit];
                        [line appendFormat:@" %g/%g", b.firstBaselineOffsetFromTop, b.lastBaselineOffsetFromBottom];
                    }
                P(@"%@", line);
                if (kind < -1) continue;
                line = [NSMutableString stringWithString:@"   images"];
                NSButton *b = Button(@"", kind, size, Helvetica(13));
                static const CGFloat sizes[][2] = {{8, 8}, {16, 16}, {40, 30}};
                for (int s = 0; s < (kind == 11 ? 2 : 3); s++) { /* (the toolbar's isn't rounded up there) */
                    b.image = Image(sizes[s][0], sizes[s][1]);
                    b.imagePosition = NSImageOnly;
                    [line appendFormat:@" %@", Z(b.cell.cellSize)];
                }
                P(@"%@", line);
                line = [NSMutableString stringWithString:@"   both"];
                b.image = Image(16, 16);
                b.title = @"Hello";
                for (int p = 0; p < 9; p++) b.imagePosition = p, [line appendFormat:@" %@", Z(b.cell.cellSize)];
                b.title = @"", b.imagePosition = NSImageLeft;
                [line appendFormat:@" untitled %@", Z(b.cell.cellSize)];
                b.image = nil, b.title = @"Hello";
                [line appendFormat:@" imageless %@", Z(b.cell.cellSize)];
                P(@"%@", line);
            }
        for (int scaling = 0; scaling < 4; scaling++) {
            NSButton *b = Button(@"", 1, 0, Helvetica(13));
            b.image = Image(40, 30), b.imagePosition = NSImageOnly, b.imageScaling = scaling;
            P(@"scaling %d: %@", scaling, Z(b.cell.cellSize));
        }
        for (int size = 0; size < 5; size++) {
            NSPopUpButton *p = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(0, 0, 100, 24) pullsDown:NO];
            [p addItemWithTitle:@"Hello"];
            [p addItemWithTitle:@"Hello there"];
            NSMutableString *line = [NSMutableString stringWithFormat:@"pop-up size %d:", size];
            p.controlSize = size;
            for (int points = 9; points < 40; points += 9) p.font = Helvetica(points), [line appendFormat:@" %g", p.cell.cellSize.height];
            P(@"%@", line);
        }
    }
    return 0;
}
