/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * SpriteKit's nodes: defaults, the tree, searching by name, geometry and
 * conversion, hit testing, copies and descriptions. Prints what it finds, to
 * compare Apple's framework and Finch's. No window, no GPU.
 */
#import <SpriteKit/SpriteKit.h>
#include <dlfcn.h>

static NSString *point(CGPoint p) { return [NSString stringWithFormat:@"(%.3f, %.3f)", p.x + 0.0, p.y + 0.0]; }
static NSString *rect(CGRect r)
{
	if (CGRectIsNull(r)) return @"null";
	if (CGRectIsInfinite(r)) return @"infinite";
	return [NSString stringWithFormat:@"(%.3f, %.3f, %.3f, %.3f)", r.origin.x + 0.0, r.origin.y + 0.0, r.size.width, r.size.height];
}
static NSString *names(NSArray<SKNode *> *nodes)
{
	NSMutableArray *a = [NSMutableArray array];
	for (SKNode *n in nodes) [a addObject:n.name ?: @"-"];
	return [a componentsJoinedByString:@" "];
}
static void attempt(const char *what, void (^block)(void))
{
	@try {
		block();
		printf("%s: fine\n", what);
	} @catch (NSException *e) {
		printf("%s: %s: %s\n", what, e.name.UTF8String, e.reason.UTF8String);
	}
}
#define P(format, ...) printf("%s\n", [NSString stringWithFormat:format, ##__VA_ARGS__].UTF8String)

static NSString *color(NSColor *c)
{
	c = [c colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
	return c ? [NSString stringWithFormat:@"%.3f %.3f %.3f %.3f", c.redComponent, c.greenComponent, c.blueComponent, c.alphaComponent] : @"none";
}

static void defaults(void)
{
	printf("== defaults\n");
	SKNode *n = [SKNode node];
	P(@"node: position %@ z %g rotation %g scale %g %g speed %g alpha %g paused %d hidden %d interaction %d name %@ data %@", point(n.position), n.zPosition,
	  n.zRotation, n.xScale, n.yScale, n.speed, n.alpha, n.paused, n.hidden, n.userInteractionEnabled, n.name, n.userData);
	P(@"  children %@ parent %@ scene %@ constraints %@ reach %@ frame %@ accumulated %@ actions %d", n.children, n.parent, n.scene,
	  n.constraints, n.reachConstraints, rect(n.frame), rect([n calculateAccumulatedFrame]), n.hasActions);
	SKSpriteNode *s = [[SKSpriteNode alloc] init];
	P(@"sprite: size %.1f %.1f anchor %@ texture %@ color %@ blend %g mode %ld center %@ frame %@", s.size.width, s.size.height, point(s.anchorPoint), s.texture,
	  color(s.color), s.colorBlendFactor, (long)s.blendMode, rect(s.centerRect), rect(s.frame));
	SKLabelNode *l = [SKLabelNode labelNodeWithText:@"Hi"];
	P(@"label: font %@ %g color %@ blend %g with %@ vertical %ld horizontal %ld lines %ld width %g break %ld mode %ld text %@ attributed %@", l.fontName, l.fontSize,
	  color(l.fontColor), l.colorBlendFactor, color(l.color), (long)l.verticalAlignmentMode, (long)l.horizontalAlignmentMode, (long)l.numberOfLines,
	  l.preferredMaxLayoutWidth, (long)l.lineBreakMode, (long)l.blendMode, l.text, l.attributedText);
	SKShapeNode *h = [SKShapeNode node];
	P(@"shape: path %d stroke %@ fill %@ width %g glow %g cap %d join %d miter %g smooth %d mode %ld frame %@", h.path != NULL, color(h.strokeColor),
	  color(h.fillColor), h.lineWidth, h.glowWidth, h.lineCap, h.lineJoin, h.miterLimit, h.antialiased, (long)h.blendMode, rect(h.frame));
	SKEffectNode *e = [SKEffectNode node];
	P(@"effect: filter %@ center %d enable %d rasterize %d mode %ld", e.filter, e.shouldCenterFilter, e.shouldEnableEffects, e.shouldRasterize, (long)e.blendMode);
	SKCropNode *c = [SKCropNode node];
	P(@"crop: mask %@", c.maskNode);
	SKScene *z = [SKScene sceneWithSize:CGSizeMake(320, 200)];
	P(@"scene: size %.1f %.1f anchor %@ mode %ld background %@ camera %@ delegate %@ view %@ frame %@ effects %d accumulated %@ speed %g paused %d interaction %d self %d", z.size.width, z.size.height,
	  point(z.anchorPoint), (long)z.scaleMode, color(z.backgroundColor), z.camera, z.delegate, z.view, rect(z.frame), z.shouldEnableEffects, rect([z calculateAccumulatedFrame]), z.speed, z.paused, z.userInteractionEnabled, z.scene == z);
	z = [[SKScene alloc] init];
	P(@"scene without a size: %.1f %.1f", z.size.width, z.size.height);
	SKCameraNode *a = [SKCameraNode node];
	P(@"camera: frame %@", rect(a.frame));
}

static void descriptions(void)
{
	printf("== descriptions\n");
	SKNode *n = [SKNode node];
	n.name = @"it";
	n.position = CGPointMake(1.5, -2.25);
	P(@"%@", n);
	[n addChild:[SKNode node]];
	P(@"%@", n);
	SKSpriteNode *s = [SKSpriteNode spriteNodeWithColor:NSColor.redColor size:CGSizeMake(10, 20)];
	P(@"%@", s);
	s.name = @"red";
	s.zRotation = 0.5;
	P(@"%@", s);
	SKLabelNode *l = [SKLabelNode labelNodeWithFontNamed:@"Helvetica"];
	l.text = @"words";
	P(@"%@", l);
	SKScene *z = [SKScene sceneWithSize:CGSizeMake(320, 200)];
	z.name = @"top";
	P(@"%@", z);
	SKEffectNode *e = [SKEffectNode node];
	P(@"%@", e);
	SKCropNode *c = [SKCropNode node];
	P(@"%@", c);
	SKShapeNode *h = [SKShapeNode shapeNodeWithRectOfSize:CGSizeMake(10, 20)];
	P(@"%@", h);
	P(@"%@", [SKCameraNode node]);
}

static SKNode *named(NSString *name, SKNode *parent)
{
	SKNode *n = [SKNode node];
	n.name = name;
	[parent addChild:n];
	return n;
}

static void tree(void)
{
	printf("== tree\n");
	SKNode *root = [SKNode node];
	SKNode *a = named(@"a", root), *b = named(@"b", root), *c = named(@"c", root);
	P(@"%@", names(root.children));
	SKNode *d = [SKNode node];
	d.name = @"d";
	[root insertChild:d atIndex:1];
	P(@"inserted: %@ (parent %d)", names(root.children), d.parent == root);
	attempt("a child that has a parent", ^{ [c addChild:d]; });
	attempt("itself", ^{ [d addChild:d]; });
	attempt("its own parent", ^{ [d addChild:root]; });
	attempt("nil", ^{ [d addChild:(id)nil]; });
	attempt("a scene as a child", ^{ [d addChild:[SKScene sceneWithSize:CGSizeMake(1, 1)]]; });
	P(@"after: %@", names(root.children));
	[root removeChildrenInArray:@[ b, [SKNode node] ]];
	P(@"without b: %@ (parent %@)", names(root.children), b.parent);
	[a removeFromParent];
	[a removeFromParent];
	P(@"without a: %@", names(root.children));
	a.position = CGPointMake(10, 0);
	[root addChild:a];
	d.position = CGPointMake(100, 50);
	d.zRotation = M_PI_2;
	d.xScale = 2;
	[a moveToParent:d];
	P(@"moved: parent %@ position %@ rotation %.3f scale %.3f %.3f", a.parent.name, point(a.position), a.zRotation, a.xScale, a.yScale);
	P(@"in hierarchy: %d %d %d", [a inParentHierarchy:root], [root inParentHierarchy:a], [a inParentHierarchy:a]);
	[root removeAllChildren];
	P(@"none: %lu, a's %@", (unsigned long)root.children.count, a.parent.name);
	SKNode *first = [SKNode node], *second = [SKNode node];
	P(@"equal nodes: %d %d %d", [first isEqualToNode:second], [first isEqualToNode:first], [first isEqual:second]);
	second.position = CGPointMake(1, 0);
	P(@"unequal: %d", [first isEqualToNode:second]);
}

static void search(void)
{
	printf("== searching\n");
	SKScene *root = [SKScene sceneWithSize:CGSizeMake(100, 100)];
	root.name = @"root";
	SKNode *hero = named(@"hero", root), *enemies = named(@"enemies", root);
	named(@"arm", hero);
	named(@"arm2", hero);
	SKNode *one = named(@"enemy1", enemies);
	named(@"enemy2", enemies);
	named(@"arm", one);
	named(@"hero", one);
	named(nil, root);
	named(@"a b", root);
	for (NSString *pattern in @[ @"hero", @"arm", @"enemy1", @"//arm", @"//hero", @"hero/arm", @"/hero", @"/hero/arm", @"//enemy*", @"enem*", @"*", @"//*", @"*/arm", @"*/*", @"..", @"hero/..",
	       @"hero/../enemies", @"//enemy[0-9]", @"//arm[0-9]", @"enemies/enemy[1]", @"//enemies/*/arm", @"//enemy1/arm", @".", @"./hero", @"/", @"//", @"a b", @"//.", @"h?ro", @"//arm/..", @"[eh]*", @"nothing" ]) {
		NSMutableArray *found = [NSMutableArray array];
		attempt([pattern stringByAppendingString:@" throws"].UTF8String, ^{
			[root enumerateChildNodesWithName:pattern usingBlock:^(SKNode *n, BOOL *stop) { [found addObject:n]; }];
		});
		P(@"  each: %@; first: %@; subscript: %lu", names(found), [root childNodeWithName:pattern].name, (unsigned long)[root objectForKeyedSubscript:pattern].count);
	}
	P(@"from inside, /: %@; //arm: %@; ..: %@", [one childNodeWithName:@"/hero"].name, names([one objectForKeyedSubscript:@"//arm"]), [one childNodeWithName:@".."].name);
	__block int count = 0;
	[root enumerateChildNodesWithName:@"//*" usingBlock:^(SKNode *n, BOOL *stop) { if (++count == 3) *stop = YES; }];
	P(@"stopped after %d", count);
}

static void geometry(void)
{
	printf("== geometry\n");
	SKScene *scene = [SKScene sceneWithSize:CGSizeMake(400, 300)];
	SKSpriteNode *s = [SKSpriteNode spriteNodeWithColor:NSColor.redColor size:CGSizeMake(40, 20)];
	s.name = @"s";
	s.position = CGPointMake(100, 100);
	[scene addChild:s];
	P(@"frame %@", rect(s.frame));
	s.zRotation = M_PI_4;
	P(@"turned %@", rect(s.frame));
	s.zRotation = 0;
	s.xScale = 2;
	s.yScale = -1;
	P(@"scaled %@ size %.1f %.1f", rect(s.frame), s.size.width, s.size.height);
	s.size = CGSizeMake(80, 30);
	P(@"size with a scale: %.1f %.1f frame %@", s.size.width, s.size.height, rect(s.frame));
	[s scaleToSize:CGSizeMake(80, 30)];
	P(@"scale to size: %.1f %.1f scale %.3f %.3f", s.size.width, s.size.height, s.xScale, s.yScale);
	[s setScale:1];
	s.size = CGSizeMake(40, 20);
	s.anchorPoint = CGPointMake(0, 1);
	P(@"another anchor %@", rect(s.frame));
	SKSpriteNode *f = [SKSpriteNode spriteNodeWithColor:NSColor.redColor size:CGSizeMake(43.30126953, 20.12345678)];
	f.position = CGPointMake(1.23456789, 0.0015);
	f.zRotation = 0.3;
	for (int i = 0; i < 2; i++) {
		CGRect r = i ? [f calculateAccumulatedFrame] : f.frame;
		P(@"in thousandths: %.9g %.9g %.9g %.9g", r.origin.x, r.origin.y, r.size.width, r.size.height);
	}
	SKSpriteNode *t = [SKSpriteNode spriteNodeWithColor:NSColor.blueColor size:CGSizeMake(10, 10)];
	t.name = @"t";
	t.position = CGPointMake(50, 5);
	t.zRotation = M_PI / 6;
	t.xScale = 3;
	[s addChild:t];
	P(@"accumulated %@ of t %@", rect([s calculateAccumulatedFrame]), rect([t calculateAccumulatedFrame]));
	SKNode *u = [SKNode node];
	u.name = @"u";
	u.position = CGPointMake(-3, 4);
	[t addChild:u];
	P(@"an empty node's accumulated %@", rect([u calculateAccumulatedFrame]));
	s.zRotation = -0.3;
	s.yScale = 0.5;
	P(@"from u to the scene %@ and back %@", point([u convertPoint:CGPointMake(1, 2) toNode:scene]), point([u convertPoint:CGPointMake(200, 90) fromNode:scene]));
	P(@"s to u %@", point([s convertPoint:CGPointMake(7, 7) toNode:u]));
	SKNode *stranger = [SKNode node];
	stranger.position = CGPointMake(5, 5);
	P(@"a stranger %@", point([u convertPoint:CGPointMake(1, 2) toNode:stranger]));
	P(@"accumulated turned %@", rect([s calculateAccumulatedFrame]));
	P(@"intersects %d %d", [s intersectsNode:t], [s intersectsNode:u]);

	printf("== hit testing\n");
	scene = [SKScene sceneWithSize:CGSizeMake(400, 300)];
	scene.name = @"scene";
	SKSpriteNode *back = [SKSpriteNode spriteNodeWithColor:NSColor.redColor size:CGSizeMake(100, 100)];
	back.name = @"back";
	back.position = CGPointMake(100, 100);
	[scene addChild:back];
	SKSpriteNode *front = [SKSpriteNode spriteNodeWithColor:NSColor.redColor size:CGSizeMake(50, 50)];
	front.name = @"front";
	front.position = CGPointMake(120, 100);
	[scene addChild:front];
	SKSpriteNode *child = [SKSpriteNode spriteNodeWithColor:NSColor.redColor size:CGSizeMake(20, 20)];
	child.name = @"child";
	child.position = CGPointMake(0, 45);
	[back addChild:child];
	CGPoint places[] = { { 100, 100 }, { 60, 60 }, { 5, 5 }, { 100, 148 }, { 100, 153 }, { 145, 125 }, { 145.01, 125 }, { 500, 500 }, { 50, 50 }, { 95, 75 } };
	for (int pass = 0; pass < 4; pass++) {
		if (pass == 1) back.zPosition = 1;
		if (pass == 2) { back.zPosition = 0; front.hidden = YES; child.zPosition = -5; }
		if (pass == 3) { front.hidden = NO; front.alpha = 0; back.userInteractionEnabled = YES; back.zRotation = M_PI_4; }
		printf("pass %d\n", pass);
		for (size_t i = 0; i < sizeof(places) / sizeof(places[0]); i++)
			P(@"  %@: %@ of %@; contains %d", point(places[i]), [scene nodeAtPoint:places[i]].name, names([scene nodesAtPoint:places[i]]), [back containsPoint:places[i]]);
	}
	P(@"from back: %@", [back nodeAtPoint:CGPointMake(0, 45)].name);
	P(@"nothing there: %@", [child nodeAtPoint:CGPointMake(900, 45)].name);
}

static void copies(void)
{
	printf("== copies\n");
	SKSpriteNode *s = [SKSpriteNode spriteNodeWithColor:NSColor.greenColor size:CGSizeMake(8, 9)];
	s.name = @"copied";
	s.position = CGPointMake(3, 4);
	s.userData = [@{ @"k" : @1 } mutableCopy];
	s.alpha = 0.5;
	named(@"inner", s);
	[s runAction:[SKAction moveByX:1 y:1 duration:1] withKey:@"go"];
	SKSpriteNode *c = [s copy];
	P(@"%@ %@ %.1f %.1f %@ %g data %@ children %@ (own %d) parent %@ actions %d", c.className, point(c.position), c.size.width, c.size.height, color(c.color), c.alpha, c.userData[@"k"],
	  names(c.children), c.children.firstObject != s.children.firstObject, c.parent, c.hasActions);
	P(@"equal %d", [c isEqualToNode:s]);
}

static void values(void)
{
	printf("== values\n");
	SKNode *n = [SKNode node];
	n.alpha = 3;
	P(@"alpha 3 is %g", n.alpha);
	n.alpha = -1;
	P(@"alpha -1 is %g", n.alpha);
	n.alpha = 0.3;
	P(@"alpha 0.3 is %.9f", n.alpha);
	n.zRotation = 7.1;
	P(@"rotation 7.1 is %.9f", n.zRotation);
	n.position = CGPointMake(0.1, 1e9 + 0.3);
	P(@"position %.9f %.9f", n.position.x, n.position.y);
	n.xScale = 0.1;
	P(@"scale 0.1 is %.9f", n.xScale);
	n.zPosition = 0.1;
	P(@"z 0.1 is %.9f", n.zPosition);
	n.speed = -2;
	P(@"speed %g", n.speed);
	attempt("a negative size", ^{ [SKSpriteNode spriteNodeWithColor:NSColor.redColor size:CGSizeMake(0.1, -5)]; });
	SKSpriteNode *s = [SKSpriteNode spriteNodeWithColor:NSColor.redColor size:CGSizeMake(0.1, 5)];
	attempt("a negative size later", ^{ s.size = CGSizeMake(-1, 5); });
	P(@"size %.9f %.9f frame %@", s.size.width, s.size.height, rect(s.frame));
	s.colorBlendFactor = 2;
	P(@"blend 2 is %g", s.colorBlendFactor);
	s.anchorPoint = CGPointMake(0.1, 2);
	P(@"anchor %.9f %.9f", s.anchorPoint.x, s.anchorPoint.y);
	P(@"responder: next %@, accepts first %d", n.nextResponder, n.acceptsFirstResponder);
	SKNode *parent = [SKNode node];
	[parent addChild:n];
	P(@"next is the parent %d", n.nextResponder == parent);
	n.paused = YES;
	parent.paused = YES;
	P(@"paused %d", n.paused);
	parent.paused = NO;
	P(@"paused with a parent that goes on: %d", n.paused);
	P(@"shape frames: %@", rect([SKShapeNode shapeNodeWithRect:CGRectMake(1, 2, 30, 40)].frame));
	SKShapeNode *h = [SKShapeNode shapeNodeWithCircleOfRadius:10];
	P(@"circle %@", rect(h.frame));
	h.lineWidth = 6;
	P(@"with a wide line %@", rect(h.frame));
	h.glowWidth = 3;
	P(@"with a glow %@", rect(h.frame));
	h.strokeColor = NSColor.clearColor;
	P(@"without a line %@", rect(h.frame));
	CGPoint line[] = { { 0, 0 }, { 30, 40 } };
	h = [SKShapeNode shapeNodeWithPoints:line count:2];
	P(@"points %@", rect(h.frame));
	P(@"rounded %@", rect([SKShapeNode shapeNodeWithRectOfSize:CGSizeMake(20, 10) cornerRadius:3].frame));
	P(@"ellipse %@", rect([SKShapeNode shapeNodeWithEllipseOfSize:CGSizeMake(20, 10)].frame));
	CGPathRef p = CGPathCreateWithRect(CGRectMake(10, 10, 5, 5), NULL);
	P(@"a path %@, centred %@", rect([SKShapeNode shapeNodeWithPath:p].frame), rect([SKShapeNode shapeNodeWithPath:p centered:YES].frame));
	CGPathRelease(p);
}

/* A label's frame by the text's own measures, so that it can be compared with other fonts there. */
static CGRect expected(SKLabelNode *l, int lines)
{
	NSString *text = lines == 1 ? [l.text stringByReplacingOccurrencesOfString:@"\n" withString:@""] : l.text;
	NSAttributedString *s = [[NSAttributedString alloc] initWithString:text attributes:@{ NSFontAttributeName : [NSFont fontWithName:l.fontName size:l.fontSize] }];
	CGRect r = CGRectZero;
	if (lines == 1) {
		CTLineRef line = CTLineCreateWithAttributedString((__bridge CFAttributedStringRef)s);
		r = CTLineGetBoundsWithOptions(line, kCTLineBoundsUseGlyphPathBounds);
		r = CGRectIsEmpty(r) ? CGRectZero : CGRectIntegral(r);
		CFRelease(line);
	} else {
		CTFramesetterRef setter = CTFramesetterCreateWithAttributedString((__bridge CFAttributedStringRef)s);
		CGSize size = CTFramesetterSuggestFrameSizeWithConstraints(setter, CFRangeMake(0, 0), NULL, CGSizeMake(l.preferredMaxLayoutWidth ?: 1e5, 1e5), NULL);
		r.size = CGSizeMake(ceil(size.width), ceil(size.height));
		CFRelease(setter);
	}
	double w = r.size.width + 2, h = r.size.height + 2;
	double x[] = { -floor(w / 2), 0, -w }, y[] = { r.origin.y, -floor(h / 2), -h, 0 };
	return CGRectMake(x[l.horizontalAlignmentMode], y[l.verticalAlignmentMode], w, h);
}

static void labels(void)
{
	printf("== labels\n");
	for (NSString *font in @[ @"Helvetica", @"Courier", @"HelveticaNeue" ])
		for (NSString *text in @[ @"Hello", @"gypsy", @"Score: 100", @"", @"one\ntwo", @"some words that go on for a while" ])
			for (int lines = 0; lines < 2; lines++) {
				if (lines == 0 && text.length == 0) continue;
				int right = 0, all = 0;
				for (int h = 0; h < 3; h++)
					for (int v = 0; v < 4; v++) {
						SKLabelNode *l = [SKLabelNode labelNodeWithFontNamed:font];
						l.text = text;
						l.fontSize = 20;
						l.numberOfLines = lines;
						if (text.length > 20) l.preferredMaxLayoutWidth = 150;
						l.horizontalAlignmentMode = h;
						l.verticalAlignmentMode = v;
						all++;
						if (CGRectEqualToRect(l.frame, expected(l, lines))) right++;
						else fprintf(stderr, "%s not %s\n", rect(l.frame).UTF8String, rect(expected(l, lines)).UTF8String);
					}
				P(@"%@ '%@', %d lines: %d of %d as measured", font, [text stringByReplacingOccurrencesOfString:@"\n" withString:@"/"], lines, right, all);
			}
}

int main(void)
{
	setvbuf(stdout, NULL, _IOLBF, 0);
	@autoreleasepool {
		Dl_info info = { 0 };
		dladdr((__bridge void *)SKNode.class, &info);
		printf("image %s\n", info.dli_fname);
		defaults();
		descriptions();
		tree();
		search();
		geometry();
		copies();
		values();
		labels();
	}
	return 0;
}
