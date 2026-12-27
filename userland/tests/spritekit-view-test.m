/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * An SKView in a window (which is never shown): frames, actions in real time, a
 * transition, pausing, and what the view's layer has. For Finch's framework, whose view
 * draws in its layer; Apple's draws with Metal.
 */
#import <QuartzCore/QuartzCore.h>
#import <SpriteKit/SpriteKit.h>
#include <dlfcn.h>

static int failures;
#define CHECK(what, ok) do { int fine = (ok); printf("%s: %s\n", what, fine ? "ok" : "FAILED"); failures += !fine; } while (0)

@interface Counting : SKScene
@property (nonatomic) int updates;
@end
@implementation Counting
- (void)update:(NSTimeInterval)time { _updates++; }
@end

static void wait_(double seconds) { [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:seconds]]; }

/* The colour at a point of the view, from its lower left corner. */
static BOOL shows(NSView *view, CGFloat x, CGFloat y, int r, int g, int b)
{
	CGImageRef image = (__bridge CGImageRef)view.layer.contents;
	if (image == NULL || CFGetTypeID(image) != CGImageGetTypeID()) return NO;
	double scale = CGImageGetWidth(image) / view.bounds.size.width;
	uint8_t p[4] = { 0 };
	CGColorSpaceRef space = CGImageGetColorSpace(image);
	CGContextRef c = CGBitmapContextCreate(p, 1, 1, 8, 4, space, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
	CGContextDrawImage(c, CGRectMake(-floor(x * scale), -floor(y * scale), CGImageGetWidth(image), CGImageGetHeight(image)), image);
	CGContextRelease(c);
	BOOL same = abs(p[0] - r) < 4 && abs(p[1] - g) < 4 && abs(p[2] - b) < 4;
	if (!same) printf("  (%d %d %d)\n", p[0], p[1], p[2]);
	return same;
}

int main(void)
{
	setvbuf(stdout, NULL, _IOLBF, 0);
	@autoreleasepool {
		Dl_info info = { 0 };
		dladdr((__bridge void *)SKView.class, &info);
		fprintf(stderr, "image %s\n", info.dli_fname);
		[NSApplication sharedApplication];
		NSWindow *window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 200, 100) styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:YES];
		SKView *view = [[SKView alloc] initWithFrame:NSMakeRect(0, 0, 200, 100)];
		Counting *one = [Counting sceneWithSize:CGSizeMake(200, 100)];
		one.backgroundColor = [NSColor colorWithSRGBRed:0 green:0 blue:1 alpha:1];
		SKSpriteNode *box = [SKSpriteNode spriteNodeWithColor:[NSColor colorWithSRGBRed:1 green:0 blue:0 alpha:1] size:CGSizeMake(20, 20)];
		box.position = CGPointMake(20, 50);
		[one addChild:box];
		[view presentScene:one];
		wait_(0.2);
		CHECK("no frames without a window", one.updates == 0);
		window.contentView = view;
		wait_(0.3);
		CHECK("frames in a window", one.updates > 2 && one.updates < 40);
		CHECK("the scene's colour", shows(view, 100, 50, 0, 0, 255));
		CHECK("the box", shows(view, 20, 50, 255, 0, 0));
		__block double took = 0;
		double start = CACurrentMediaTime();
		[box runAction:[SKAction moveToX:150 duration:0.4] completion:^{ took = CACurrentMediaTime() - start; }];
		wait_(0.9);
		CHECK("an action in real time", took >= 0.39 && took < 0.85);
		CHECK("the box has moved", box.position.x == 150 && shows(view, 150, 50, 255, 0, 0) && shows(view, 20, 50, 0, 0, 255));

		SKShapeNode *disc = [SKShapeNode shapeNodeWithCircleOfRadius:10];
		disc.fillColor = [NSColor colorWithSRGBRed:0 green:1 blue:0 alpha:1];
		disc.lineWidth = 0;
		disc.position = CGPointMake(60, 50);
		[one addChild:disc];
		wait_(0.2);
		CHECK("a shape", shows(view, 60, 50, 0, 255, 0));

		view.paused = YES;
		int before = one.updates;
		wait_(0.2);
		CHECK("a paused view", one.updates == before);
		view.paused = NO;
		one.paused = YES;
		wait_(0.1);
		before = one.updates;
		wait_(0.2);
		CHECK("a paused scene isn't updated", one.updates == before);
		one.paused = NO;

		Counting *two = [Counting sceneWithSize:CGSizeMake(100, 50)];
		two.backgroundColor = [NSColor colorWithSRGBRed:1 green:1 blue:0 alpha:1];
		[view presentScene:two transition:[SKTransition pushWithDirection:SKTransitionDirectionLeft duration:0.6]];
		CHECK("the new scene is there at once", view.scene == two && one.view == nil);
		wait_(0.3);
		CHECK("both during a push", shows(view, 2, 90, 0, 0, 255) && shows(view, 197, 90, 255, 255, 0));
		CHECK("the new one waits", two.updates == 0);
		wait_(0.6);
		CHECK("the new one after it", shows(view, 2, 90, 255, 255, 0) && two.updates > 0);
		[view presentScene:nil];
		before = two.updates;
		wait_(0.1);
		CHECK("nothing after the last scene", two.updates == before && view.layer.contents == nil);
		printf("%s\n", failures ? "FAIL" : "PASS");
	}
	return failures != 0;
}
