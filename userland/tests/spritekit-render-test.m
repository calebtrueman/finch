/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * What SpriteKit draws: nodes made into textures, and pixels of their pictures.
 * To compare Apple's framework and Finch's. No window. Apple's draws on the GPU
 * and Finch's may not, so edges are compared by their sums, not pixel by pixel.
 */
#import <SpriteKit/SpriteKit.h>
#include <dlfcn.h>

#define P(format, ...) printf("%s\n", [NSString stringWithFormat:format, ##__VA_ARGS__].UTF8String)
static SKView *view;
static NSString *folder;
static double coarse = 1;

/* The picture's bytes: RGBA, premultiplied, the top row first. */
static uint8_t *pixels(CGImageRef image, size_t *w, size_t *h)
{
	*w = CGImageGetWidth(image);
	*h = CGImageGetHeight(image);
	uint8_t *data = calloc(*w * *h, 4);
	CGColorSpaceRef space = CGImageGetColorSpace(image);
	if (CGColorSpaceGetModel(space) != kCGColorSpaceModelRGB) space = NULL;
	CGColorSpaceRef own = space ? CGColorSpaceRetain(space) : CGColorSpaceCreateDeviceRGB();
	CGContextRef c = CGBitmapContextCreate(data, *w, *h, 8, *w * 4, own, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
	CGContextSetBlendMode(c, kCGBlendModeCopy);
	CGContextDrawImage(c, CGRectMake(0, 0, *w, *h), image);
	CGContextRelease(c);
	CGColorSpaceRelease(own);
	return data;
}

/* Colours at places (points from the lower left corner) and the alpha in all. */
static void show(const char *what, SKTexture *texture, int count, const CGPoint *places)
{
	if (texture == nil) {
		P(@"%s: no texture", what);
		return;
	}
	CGImageRef image = texture.CGImage;
	size_t w, h;
	uint8_t *data = pixels(image, &w, &h);
	/* (Apple's picture has the screen's scale; Finch's the scale of its own screen) */
	size_t scale = w / (size_t)ceil(texture.size.width - 1e-3);
	double sum = 0;
	for (size_t i = 0; i < w * h; i++) sum += data[i * 4 + 3];
	P(@"%s: %.0f by %.0f, whole scale %d, covers %.0f", what, texture.size.width, texture.size.height, scale >= 1 && w % scale == 0 && h % scale == 0, round(sum / 255 / (scale * scale) / 50) * 50);
	for (int i = 0; i < count; i++) {
		size_t x = (size_t)places[i].x * scale, y = h - ((size_t)places[i].y + 1) * scale;
		if (x + scale > w || ((size_t)places[i].y + 1) * scale > h) continue;
		double c[4] = { 0 }; /* the mean of the point's pixels */
		for (size_t j = 0; j < scale * scale; j++)
			for (int k = 0; k < 4; k++) c[k] += data[((y + j / scale) * w + x + j % scale) * 4 + k] / (double)(scale * scale);
		P(@"  (%.0f, %.0f): %.0f %.0f %.0f %.0f", places[i].x, places[i].y, c[0] / coarse, c[1] / coarse, c[2] / coarse, c[3] / coarse);
	}
	if (folder) {
		NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithCGImage:image];
		[[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:[folder stringByAppendingFormat:@"/%@.png", [@(what) stringByReplacingOccurrencesOfString:@" " withString:@"-"]] atomically:YES];
	}
	free(data);
	CGImageRelease(image);
}
#define SHOW(what, node, ...) do { const CGPoint places[] = { __VA_ARGS__ }; show(what, [view textureFromNode:node], sizeof(places) / sizeof(places[0]), places); } while (0)

static NSColor *rgb(CGFloat r, CGFloat g, CGFloat b, CGFloat a) { return [NSColor colorWithSRGBRed:r green:g blue:b alpha:a]; }

static SKTexture *checks(void)
{
	/* four pixels: red, green, blue, half white; the first row is the lowest */
	static const uint8_t data[] = { 255, 0, 0, 255, 0, 255, 0, 255, 0, 0, 255, 255, 128, 128, 128, 128 };
	SKTexture *t = [SKTexture textureWithData:[NSData dataWithBytes:data length:sizeof(data)] size:CGSizeMake(2, 2)];
	t.filteringMode = SKTextureFilteringNearest;
	return t;
}

static SKSpriteNode *sprite(NSColor *color, CGFloat x, CGFloat y, CGFloat w, CGFloat h, CGFloat z)
{
	SKSpriteNode *s = [SKSpriteNode spriteNodeWithColor:color size:CGSizeMake(w, h)];
	s.position = CGPointMake(x, y);
	s.zPosition = z;
	return s;
}

int main(int argc, char **argv)
{
	setvbuf(stdout, NULL, _IOLBF, 0);
	@autoreleasepool {
		if (argc > 1) folder = @(argv[1]);
		Dl_info info = { 0 };
		dladdr((__bridge void *)SKNode.class, &info);
		printf("image %s\n", info.dli_fname);
		view = [[SKView alloc] initWithFrame:NSMakeRect(0, 0, 100, 100)];

		printf("== colours\n");
		SHOW("plain", sprite(rgb(1, 0.5, 0.25, 1), 0, 0, 20, 10, 0), { 0, 0 }, { 10, 5 }, { 19, 9 });
		SHOW("half", sprite(rgb(1, 0.5, 0.25, 0.5), 0, 0, 20, 10, 0), { 10, 5 });
		SKSpriteNode *s = sprite(rgb(1, 0.5, 0.25, 0.5), 0, 0, 20, 10, 0);
		s.alpha = 0.5;
		SHOW("half of half", s, { 10, 5 });

		printf("== order\n");
		SKNode *n = [SKNode node];
		[n addChild:sprite(rgb(1, 0, 0, 1), 0, 0, 40, 40, 0)];
		[n addChild:sprite(rgb(0, 1, 0, 1), 20, 20, 40, 40, 0)];
		[n addChild:sprite(rgb(0, 0, 1, 0.5), 10, 10, 10, 10, 1)];
		[n addChild:sprite(rgb(1, 1, 1, 1), 10, 10, 60, 6, -1)];
		SHOW("siblings", n, { 30, 30 }, { 12, 12 }, { 50, 50 }, { 25, 25 }, { 35, 35 }, { 2, 58 }, { 1, 30 });
		SKNode *deep = sprite(rgb(0, 1, 1, 1), 0, 0, 10, 10, 5);
		[n.children[0] addChild:deep];
		n.children[0].zPosition = -3;
		SHOW("depth adds up", n, { 20, 20 }, { 5, 5 }, { 30, 30 });
		n.children[1].hidden = YES;
		SHOW("one hidden", n, { 30, 30 }, { 50, 50 });

		printf("== textures\n");
		SKTexture *t = checks();
		P(@"size %.0f %.0f rect %@ filter %ld mipmaps %d", t.size.width, t.size.height, NSStringFromRect(t.textureRect), (long)t.filteringMode, t.usesMipmaps);
		s = [SKSpriteNode spriteNodeWithTexture:t size:CGSizeMake(20, 20)];
		SHOW("checks", s, { 5, 5 }, { 15, 5 }, { 5, 15 }, { 15, 15 });
		s.color = rgb(1, 1, 0, 1);
		s.colorBlendFactor = 1;
		SHOW("checks in yellow", s, { 5, 5 }, { 15, 5 }, { 5, 15 }, { 15, 15 });
		s.colorBlendFactor = 0.5;
		s.color = rgb(0, 0.5, 1, 0.5);
		SHOW("checks half blended", s, { 5, 5 }, { 15, 5 }, { 5, 15 }, { 15, 15 });
		s.colorBlendFactor = 0;
		s.alpha = 0.5;
		SHOW("checks at half", s, { 5, 5 }, { 15, 5 }, { 5, 15 }, { 15, 15 });
		s.alpha = 1;
		s.xScale = -1;
		SHOW("checks mirrored", s, { 5, 5 }, { 15, 5 }, { 5, 15 }, { 15, 15 });
		s.xScale = 1;
		s.zRotation = M_PI_2;
		SHOW("checks turned", s, { 5, 5 }, { 15, 5 }, { 5, 15 }, { 15, 15 });
		s.zRotation = 0;
		SKTexture *part = [SKTexture textureWithRect:CGRectMake(0.5, 0, 0.5, 1) inTexture:t];
		P(@"part: size %.1f %.1f rect %@", part.size.width, part.size.height, NSStringFromRect(part.textureRect));
		s.texture = part;
		SHOW("a part", s, { 5, 5 }, { 15, 5 }, { 5, 15 }, { 15, 15 });
		t = checks();
		t.filteringMode = SKTextureFilteringLinear;
		s.texture = t;
		SHOW("linear", s, { 1, 1 }, { 18, 1 }, { 1, 18 });
		coarse = 16; /* (the places between texels aren't the same to the last bit) */
		SHOW("between the texels", s, { 10, 1 }, { 1, 10 }, { 7, 1 }, { 13, 13 });
		coarse = 1;
		uint8_t nine[9 * 4];
		for (int i = 0; i < 9; i++) { nine[i * 4] = i * 28; nine[i * 4 + 1] = 255 - i * 28; nine[i * 4 + 2] = 0; nine[i * 4 + 3] = 255; }
		t = [SKTexture textureWithData:[NSData dataWithBytes:nine length:36] size:CGSizeMake(3, 3)];
		t.filteringMode = SKTextureFilteringNearest;
		s = [SKSpriteNode spriteNodeWithTexture:t];
		P(@"natural size %.0f %.0f", s.size.width, s.size.height);
		s.centerRect = CGRectMake(1.0 / 3, 1.0 / 3, 1.0 / 3, 1.0 / 3);
		s.xScale = 10;
		s.yScale = 8;
		SHOW("nine parts", s, { 0, 0 }, { 2, 0 }, { 15, 0 }, { 29, 0 }, { 0, 10 }, { 15, 10 }, { 29, 10 }, { 0, 23 }, { 15, 23 }, { 29, 23 });

		printf("== blending\n");
		for (int mode = 0; mode < 8; mode++) {
			n = [SKNode node];
			[n addChild:sprite(rgb(0.8, 0.4, 0.2, 1), 0, 0, 30, 10, 0)];
			[n addChild:sprite(rgb(0.4, 0.4, 0.4, 0.5), 10, 0, 10, 10, 0)];
			s = sprite(rgb(0.2, 0.6, 0.9, 0.5), 5, 0, 30, 10, 1);
			s.blendMode = mode;
			[n addChild:s];
			P(@"mode %d", mode);
			SHOW("blended", n, { 2, 5 }, { 12, 5 }, { 25, 5 }, { 33, 5 });
		}

		printf("== edges\n");
		s = sprite(rgb(1, 1, 1, 1), 0, 0, 40, 40, 0);
		s.zRotation = M_PI / 6;
		SHOW("turned", s, { 27, 27 }, { 1, 1 }, { 53, 1 });
		s.zRotation = 0;
		s.xScale = 0.55;
		SHOW("half a pixel", s, { 10, 20 });

		printf("== shapes\n");
		SKShapeNode *h = [SKShapeNode shapeNodeWithRect:CGRectMake(0, 0, 40, 20)];
		h.fillColor = rgb(0, 0, 1, 1);
		h.strokeColor = rgb(1, 0, 0, 1);
		h.lineWidth = 4;
		SHOW("a box", h, { 23, 13 }, { 3, 13 }, { 23, 3 });
		h.fillColor = rgb(0, 0, 1, 0.6);
		h.strokeColor = NSColor.clearColor;
		SHOW("a box without a line", h, { 20, 10 });
		h = [SKShapeNode shapeNodeWithCircleOfRadius:20];
		h.fillColor = rgb(0, 1, 0, 1);
		h.lineWidth = 0;
		SHOW("a disc", h, { 20, 20 }, { 1, 1 }, { 20, 2 });
		CGPoint corners[] = { { 0, 0 }, { 40, 0 }, { 40, 40 }, { 20, 20 }, { 0, 40 }, { 0, 0 } };
		h = [SKShapeNode shapeNodeWithPoints:corners count:6];
		h.fillColor = rgb(1, 1, 0, 1);
		h.lineWidth = 0;
		SHOW("a crown", h, { 20, 10 }, { 20, 35 }, { 3, 33 });

		printf("== crops and effects\n");
		SKCropNode *c = [SKCropNode node];
		[c addChild:sprite(rgb(1, 0, 0, 1), 0, 0, 40, 40, 0)];
		c.maskNode = sprite(rgb(1, 1, 1, 1), 10, 0, 20, 20, 0);
		P(@"accumulated %@", NSStringFromRect([c calculateAccumulatedFrame]));
		SHOW("cropped", c, { 30, 20 }, { 5, 20 }, { 30, 35 });
		((SKSpriteNode *)c.maskNode).color = rgb(1, 1, 1, 0.5);
		SHOW("cropped by half", c, { 30, 20 });
		SKEffectNode *e = [SKEffectNode node];
		[e addChild:sprite(rgb(1, 0, 0, 1), 0, 0, 20, 20, 0)];
		[e addChild:sprite(rgb(0, 1, 0, 1), 10, 0, 20, 20, 0)];
		e.alpha = 0.5;
		SHOW("one picture at half", e, { 5, 10 }, { 15, 10 }, { 25, 10 });
		e.shouldEnableEffects = NO;
		SHOW("two pictures at half", e, { 5, 10 }, { 15, 10 }, { 25, 10 });

		printf("== a scene\n");
		SKScene *scene = [SKScene sceneWithSize:CGSizeMake(50, 40)];
		scene.backgroundColor = rgb(0.2, 0.4, 0.6, 1);
		[scene addChild:sprite(rgb(1, 1, 0, 1), 0, 0, 20, 20, 0)];
		SHOW("without its view", scene, { 5, 5 }, { 30, 30 });
		[view presentScene:scene];
		P(@"presented %d %d", view.scene == scene, scene.view == view);
		SHOW("in its view", scene, { 5, 5 }, { 30, 30 });
		CGPoint one[] = { { 5, 2 } };
		show("cropped to a part", [view textureFromNode:n crop:CGRectMake(0, 0, 10, 5)], 1, one);
		for (int mode = 0; mode < 4; mode++) {
			scene = [SKScene sceneWithSize:CGSizeMake(50, 40)];
			scene.scaleMode = mode;
			[view presentScene:scene];
			CGPoint a = [view convertPoint:CGPointMake(10, 20) toScene:scene], b = [view convertPoint:CGPointMake(10, 20) fromScene:scene];
			P(@"mode %d: size %.1f %.1f, to the scene %.2f %.2f, from it %.2f %.2f, %.2f", mode, scene.size.width, scene.size.height, a.x, a.y, b.x, b.y, [scene convertPointFromView:CGPointMake(10, 20)].y);
		}
		scene.anchorPoint = CGPointMake(0.5, 0.5);
		SKCameraNode *camera = [SKCameraNode node];
		camera.position = CGPointMake(7, 3);
		camera.xScale = camera.yScale = 2;
		[scene addChild:camera];
		scene.camera = camera;
		CGPoint a = [view convertPoint:CGPointMake(10, 20) toScene:scene];
		P(@"with a camera %.2f %.2f", a.x, a.y);
		s = sprite(rgb(1, 1, 1, 1), 0, 0, 10, 10, 0);
		SKSpriteNode *far = sprite(rgb(1, 1, 1, 1), 1000, 0, 10, 10, 0);
		[scene addChild:s];
		[scene addChild:far];
		P(@"the camera sees %d %d, %lu", [camera containsNode:s], [camera containsNode:far], (unsigned long)camera.containedNodeSet.count);
	}
	return 0;
}
