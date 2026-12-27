/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * SpriteKit's scenes: what they and their view tell each other, events, constraints,
 * labels' sizes, and archives. To compare Apple's framework and Finch's. No window.
 */
#import <Metal/Metal.h>
#import <SpriteKit/SpriteKit.h>
#include <dlfcn.h>

#define P(format, ...) printf("%s\n", [NSString stringWithFormat:format, ##__VA_ARGS__].UTF8String)

@interface Told : SKSpriteNode
@end
@implementation Told
- (void)say:(const char *)what event:(NSEvent *)e
{
	CGPoint p = [e locationInNode:self];
	P(@"  %@ %s %.2f %.2f", self.name, what, p.x, p.y);
}
- (void)mouseDown:(NSEvent *)e { [self say:"down" event:e]; }
- (void)mouseDragged:(NSEvent *)e { [self say:"dragged" event:e]; }
- (void)mouseUp:(NSEvent *)e { [self say:"up" event:e]; }
- (void)rightMouseDown:(NSEvent *)e { [self say:"right" event:e]; }
@end

@interface TestScene : SKScene
@end
@implementation TestScene {
	CGSize _known;
}
- (void)sceneDidLoad { printf("  loaded\n"); }
- (void)didMoveToView:(SKView *)view { P(@"  to a view: %d, its scene %d", view != nil, view.scene == self); }
- (void)willMoveFromView:(SKView *)view { P(@"  from a view: %d, still its scene %d", view != nil, view.scene == self); }
- (void)didChangeSize:(CGSize)old
{
	/* (Apple's says it twice when the view changes it) */
	if (CGSizeEqualToSize(self.size, _known)) return;
	_known = self.size;
	P(@"  size was %.0f %.0f, is %.0f %.0f", old.width, old.height, self.size.width, self.size.height);
}
- (void)mouseDown:(NSEvent *)e { P(@"  scene %@ down %.2f %.2f", self.name, [e locationInNode:self].x, [e locationInNode:self].y); }
- (void)keyDown:(NSEvent *)e { P(@"  scene %@ key %@", self.name, e.characters); }
@end

@interface Delegate : NSObject <SKSceneDelegate>
@end
@implementation Delegate
- (void)update:(NSTimeInterval)time forScene:(SKScene *)scene { P(@"  delegate: update %g", time); }
- (void)didFinishUpdateForScene:(SKScene *)scene { printf("  delegate: finished\n"); }
@end

static NSEvent *mouse(NSEventType type, CGFloat x, CGFloat y)
{
	return [NSEvent mouseEventWithType:type location:NSMakePoint(x, y) modifierFlags:0 timestamp:0 windowNumber:0 context:nil eventNumber:0 clickCount:1 pressure:1];
}

static void views(void)
{
	printf("== views\n");
	SKView *view = [[SKView alloc] initWithFrame:NSMakeRect(0, 0, 200, 100)];
	P(@"paused %d fps %d asynchronous %d transparent %d ignores %d culls %d rate %ld opaque %d flipped %d takes keys %d", view.paused, view.showsFPS, view.asynchronous, view.allowsTransparency,
	  view.ignoresSiblingOrder, view.shouldCullNonVisibleNodes, (long)view.preferredFramesPerSecond, view.opaque, view.flipped, view.acceptsFirstResponder);
	TestScene *one = [TestScene sceneWithSize:CGSizeMake(100, 100)], *two = [TestScene sceneWithSize:CGSizeMake(50, 50)];
	one.name = @"one";
	two.name = @"two";
	two.scaleMode = SKSceneScaleModeResizeFill;
	printf("present one\n");
	[view presentScene:one];
	printf("present it again\n");
	[view presentScene:one];
	printf("present two\n");
	[view presentScene:two];
	P(@"one's view %d, two's %d", one.view != nil, two.view == view);
	printf("a new size\n");
	view.frame = NSMakeRect(0, 0, 300, 100);
	P(@"two is %.0f %.0f", two.size.width, two.size.height);
	printf("present none\n");
	[view presentScene:nil];
	P(@"scene %@", view.scene);

	printf("== events\n");
	view.frame = NSMakeRect(0, 0, 200, 100);
	[view presentScene:one];
	for (int i = 0; i < 3; i++) {
		Told *t = [Told spriteNodeWithColor:NSColor.redColor size:CGSizeMake(40, 40)];
		t.name = @[ @"left", @"middle", @"deaf" ][i];
		t.position = CGPointMake(20 + 20 * i, 50);
		t.userInteractionEnabled = i < 2;
		[one addChild:t];
	}
	CGPoint places[] = { { 20, 50 }, { 70, 50 }, { 110, 50 }, { 190, 90 } };
	for (int i = 0; i < 4; i++) {
		P(@"at %.0f %.0f", places[i].x, places[i].y);
		[view mouseDown:mouse(NSEventTypeLeftMouseDown, places[i].x, places[i].y)];
		[view mouseDragged:mouse(NSEventTypeLeftMouseDragged, 190, 10)];
		[view mouseUp:mouse(NSEventTypeLeftMouseUp, 190, 10)];
		[view rightMouseDown:mouse(NSEventTypeRightMouseDown, places[i].x, places[i].y)];
	}
	[view keyDown:[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:0 timestamp:0 windowNumber:0 context:nil characters:@"k" charactersIgnoringModifiers:@"k" isARepeat:NO keyCode:40]];
}

static void constraints(void)
{
	printf("== constraints\n");
	SKRange *r = [SKRange rangeWithLowerLimit:10 upperLimit:20];
	SKNode *mark = [SKNode node], *box = [SKNode node];
	box.position = CGPointMake(100, 0);
	box.xScale = 2;
	mark.position = CGPointMake(30, 40);
	NSArray *all = @[
		@[ [SKConstraint positionX:r] ], @[ [SKConstraint positionY:r] ], @[ [SKConstraint positionX:r Y:[SKRange rangeWithConstantValue:-3]] ], @[ [SKConstraint distance:r toNode:mark] ],
		@[ [SKConstraint distance:[SKRange rangeWithUpperLimit:5] toPoint:CGPointMake(10, 10)] ], @[ [SKConstraint distance:[SKRange rangeWithLowerLimit:500] toPoint:CGPointMake(10, 10) inNode:box] ],
		@[ [SKConstraint zRotation:[SKRange rangeWithLowerLimit:0.5]] ], @[ [SKConstraint orientToNode:mark offset:[SKRange rangeWithConstantValue:0]] ],
		@[ [SKConstraint orientToPoint:CGPointMake(0, 100) offset:[SKRange rangeWithValue:0 variance:0.1]] ], @[ [SKConstraint orientToPoint:CGPointMake(0, 100) inNode:box offset:[SKRange rangeWithConstantValue:1]] ],
		@[ [SKConstraint positionX:r], [SKConstraint positionX:[SKRange rangeWithConstantValue:7]] ],
	];
	SKRenderer *renderer = [SKRenderer rendererWithDevice:MTLCreateSystemDefaultDevice()];
	double time = 100;
	int i = 0;
	for (NSArray *c in all) {
		SKScene *scene = [SKScene sceneWithSize:CGSizeMake(100, 100)];
		[mark removeFromParent];
		[box removeFromParent];
		[scene addChild:mark];
		[scene addChild:box];
		SKNode *a = [SKNode node], *b = [SKNode node];
		a.position = CGPointMake(1, 2);
		b.position = CGPointMake(3, 70);
		a.constraints = b.constraints = c;
		[scene addChild:a];
		[box addChild:b];
		renderer.scene = scene;
		[renderer updateAtTime:time++];
		P(@"%d: (%.2f, %.2f) %.3f; in a box (%.2f, %.2f) %.3f", i++, a.position.x, a.position.y, a.zRotation, b.position.x, b.position.y, b.zRotation);
	}
	SKConstraint *c = [SKConstraint positionX:r];
	P(@"enabled %d reference %@", c.enabled, c.referenceNode);
	SKReachConstraints *reach = [[SKReachConstraints alloc] initWithLowerAngleLimit:1 upperAngleLimit:2];
	P(@"reach %g %g; %g %g", reach.lowerAngleLimit, reach.upperAngleLimit, [[SKReachConstraints alloc] init].lowerAngleLimit, [[SKReachConstraints alloc] init].upperAngleLimit);

	printf("== a delegate\n");
	SKScene *scene = [SKScene sceneWithSize:CGSizeMake(100, 100)];
	Delegate *d = [[Delegate alloc] init];
	scene.delegate = d;
	renderer.scene = scene;
	[renderer updateAtTime:time++];
	scene.paused = YES;
	[renderer updateAtTime:time++];
	P(@"paused, delegate %d", scene.delegate == d);
}

static void archives(void)
{
	printf("== archives\n");
	SKScene *scene = [SKScene sceneWithSize:CGSizeMake(320, 200)];
	scene.anchorPoint = CGPointMake(0.5, 0.25);
	scene.backgroundColor = [NSColor colorWithSRGBRed:0.25 green:0.5 blue:0.75 alpha:1];
	scene.scaleMode = SKSceneScaleModeAspectFit;
	SKSpriteNode *s = [SKSpriteNode spriteNodeWithColor:NSColor.redColor size:CGSizeMake(8, 9)];
	s.name = @"sprite";
	s.position = CGPointMake(1.5, 2.5);
	s.zPosition = 4;
	s.zRotation = 0.5;
	s.xScale = 2;
	s.alpha = 0.25;
	s.hidden = YES;
	s.colorBlendFactor = 0.5;
	s.blendMode = SKBlendModeAdd;
	s.anchorPoint = CGPointMake(0, 1);
	s.userData = [@{ @"k" : @"v" } mutableCopy];
	s.constraints = @[ [SKConstraint zRotation:[SKRange rangeWithLowerLimit:1 upperLimit:2]] ];
	[s runAction:[SKAction sequence:@[ [SKAction moveByX:1 y:2 duration:3], [SKAction group:@[ [SKAction scaleTo:2 duration:1], [SKAction repeatActionForever:[SKAction rotateByAngle:1 duration:1]] ]] ]] withKey:@"act"];
	[scene addChild:s];
	SKLabelNode *l = [SKLabelNode labelNodeWithFontNamed:@"Helvetica"];
	l.text = @"text";
	l.fontSize = 20;
	l.horizontalAlignmentMode = SKLabelHorizontalAlignmentModeRight;
	[s addChild:l];
	SKCameraNode *camera = [SKCameraNode node];
	[scene addChild:camera];
	scene.camera = camera;
	NSError *error = nil;
	NSData *data = [NSKeyedArchiver archivedDataWithRootObject:scene requiringSecureCoding:NO error:&error];
	P(@"archived %d %@", data != nil, error);
	SKScene *back = [NSKeyedUnarchiver unarchivedObjectOfClass:SKScene.class fromData:data error:&error];
	P(@"%@ mode %ld background %.2f %.2f %.2f camera %d", back, (long)back.scaleMode, back.backgroundColor.redComponent, back.backgroundColor.greenComponent, back.backgroundColor.blueComponent, back.camera == back.children.lastObject);
	SKSpriteNode *t = (id)[back childNodeWithName:@"sprite"];
	P(@"%@ z %g alpha %g hidden %d blend %g %ld data %@ constraints %lu actions %d %g red %g", t, t.zPosition, t.alpha, t.hidden, t.colorBlendFactor, (long)t.blendMode, t.userData[@"k"], (unsigned long)t.constraints.count, t.hasActions,
	  [t actionForKey:@"act"].duration, t.color.redComponent);
	SKLabelNode *u = (id)t.children.firstObject;
	P(@"%@ size %g alignment %ld", u, u.fontSize, (long)u.horizontalAlignmentMode);
}

int main(int argc, char **argv)
{
	setvbuf(stdout, NULL, _IOLBF, 0);
	@autoreleasepool {
		Dl_info info = { 0 };
		dladdr((__bridge void *)SKScene.class, &info);
		printf("image %s\n", info.dli_fname);
		views();
		constraints();
		archives();
	}
	return 0;
}
