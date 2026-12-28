/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * SpriteKit's .sks files, to compare Apple's framework and Finch's: nodes, custom classes, actions
 * and tile sets by name. The names are looked for in the main bundle, so the test makes itself an
 * app in a temporary folder, with files that it writes as Xcode's editor does, and runs that.
 */
#import <SpriteKit/SpriteKit.h>
#import <mach-o/dyld.h>
#import <objc/runtime.h>
#import <spawn.h>
#import <sys/wait.h>

extern char **environ;
#define P(format, ...) printf("%s\n", [NSString stringWithFormat:format, ##__VA_ARGS__].UTF8String)

@interface Hero : SKSpriteNode { @public BOOL _awake; } @end
@implementation Hero
- (instancetype)initWithCoder:(NSCoder *)c
{
	if ((self = [super initWithCoder:c])) _awake = YES;
	return self;
}
@end
@interface Level : SKScene @end
@implementation Level @end
/* as Swift names it */
__attribute__((objc_runtime_name("_TtC10Files_Test5Enemy"))) @interface Enemy : SKSpriteNode @end
@implementation Enemy @end

/* Nodes with what the editor adds to them; they are archived under their superclass's name. */
@interface EditedScene : SKScene @end
@interface EditedSprite : SKSpriteNode { @public NSDictionary *_edited; } @end
@implementation EditedScene
- (void)encodeWithCoder:(NSCoder *)c
{
	[super encodeWithCoder:c];
	[c encodeObject:@{ @"_PB_previewSKNodeCustomClassName" : @"Level", @"_PB_previewSKEditorSceneSizeWidth" : @320, @"list" : @[ [SKCameraNode node] ] } forKey:@"_info"];
}
@end
@implementation EditedSprite
- (void)encodeWithCoder:(NSCoder *)c
{
	[super encodeWithCoder:c];
	[c encodeObject:_edited forKey:@"_info"];
}
@end

@interface NSObject (Editor) /* (an action by its name; the editor puts it into files) */
+ (SKAction *)referenceActionWithName:(NSString *)name duration:(NSTimeInterval)duration;
@end
static SKAction *reference(NSString *name, double duration) { return [NSClassFromString(@"SKReferencedAction") referenceActionWithName:name duration:duration]; }

static NSString *folder;
static void save(id root, NSString *name)
{
	NSKeyedArchiver *a = [[NSKeyedArchiver alloc] initRequiringSecureCoding:NO];
	[a setClassName:@"SKScene" forClass:EditedScene.class];
	[a setClassName:@"SKSpriteNode" forClass:EditedSprite.class];
	[a encodeObject:root forKey:NSKeyedArchiveRootObjectKey];
	[a.encodedData writeToFile:[folder stringByAppendingPathComponent:name] atomically:YES];
}
static EditedSprite *edited(NSString *name, NSString *class, NSString *module)
{
	EditedSprite *s = [EditedSprite spriteNodeWithColor:NSColor.redColor size:CGSizeMake(3, 4)];
	s.name = name;
	s->_edited = module ? @{ @"_PB_previewSKNodeCustomClassName" : class, @"_PB_previewSKNodeCustomModuleName" : module } : @{ @"_PB_previewSKNodeCustomClassName" : class };
	return s;
}

static void write_files(void)
{
	SKScene *scene = [EditedScene sceneWithSize:CGSizeMake(320, 200)];
	scene.name = @"level";
	[scene addChild:edited(@"hero", @"Hero", nil)];
	[scene addChild:edited(@"enemy", @"Enemy", @"Files_Test")];
	[scene addChild:edited(@"enemy of the app", @"Enemy", nil)];
	[scene addChild:edited(@"nobody", @"Nobody", nil)];
	[scene addChild:edited(@"not a node", @"NSString", nil)];
	SKNode *still = [SKNode node], *moves = [SKNode node];
	still.name = @"still";
	still.paused = YES;
	moves.name = @"moves";
	[moves runAction:reference(@"move", 1)];
	[scene addChild:still];
	[scene addChild:moves];
	save(scene, @"Level.sks");
	SKAction *all = [SKAction sequence:@[ [SKAction moveByX:10 y:0 duration:1], [SKAction group:@[ [SKAction rotateByAngle:1 duration:0.5], [SKAction waitForDuration:3] ]], [SKAction repeatAction:[SKAction scaleBy:2 duration:0.25] count:4] ]];
	save(@{ @"actions" : @{ @"all" : all, @"move" : [SKAction moveByX:8 y:-4 duration:2], @"hide" : [SKAction hide], @"other" : reference(@"move", 4), @"lost" : reference(@"nowhere", 2) } }, @"Actions.sks");
	SKTileSet *set = [SKTileSet tileSetWithTileGroups:@[ [SKTileGroup emptyTileGroup] ] tileSetType:SKTileSetTypeIsometric];
	set.name = @"ground";
	save(@[ set ], @"Tiles.sks");
	save(set, @"One.sks");
	[[@"rubbish" dataUsingEncoding:NSUTF8StringEncoding] writeToFile:[folder stringByAppendingPathComponent:@"Rubbish.sks"] atomically:YES];
}

static double now = 100;
static void follow(NSString *what, SKNode *node, SKScene *scene)
{
	SKRenderer *renderer = [SKRenderer rendererWithDevice:MTLCreateSystemDefaultDevice()];
	renderer.scene = scene;
	NSMutableString *line = [NSMutableString stringWithFormat:@"%@:", what];
	[renderer updateAtTime:now];
	for (int i = 0; i < 9; i++) {
		[renderer updateAtTime:now += 0.5];
		[line appendFormat:@" (%.2f %.2f %.2f %.2f%s)", node.position.x, node.position.y, node.zRotation, node.xScale, node.hidden ? " hidden" : ""];
	}
	P(@"%@", line);
}
static void act(NSString *what, SKAction *a)
{
	if (a == nil) {
		P(@"%@: none", what);
		return;
	}
	SKScene *scene = [SKScene sceneWithSize:CGSizeMake(10, 10)];
	SKNode *n = [SKNode node];
	[scene addChild:n];
	[n runAction:a];
	follow([NSString stringWithFormat:@"%@, %.2f s", what, a.duration], n, scene);
}

static void read_files(void)
{
	for (Class class in @[ SKNode.class, SKScene.class, Level.class ]) {
		SKNode *scene = [class nodeWithFileNamed:@"Level"];
		P(@"%s: %s %@", class_getName(class), class_getName(scene.class), scene);
		for (SKNode *n in scene.children) P(@"  %s %@ paused %d actions %d awake %d", class_getName(n.class), n, n.paused, n.hasActions, [n isKindOfClass:Hero.class] && ((Hero *)n)->_awake);
	}
	SKScene *level = [SKScene nodeWithFileNamed:@"Level.sks"];
	follow(@"an action by name", [level childNodeWithName:@"moves"], level);
	for (NSString *name in @[ @"Nothing", @"Rubbish" ]) P(@"%@: %@", name, [SKNode nodeWithFileNamed:name]);
	NSError *error = nil;
	SKNode *n = [SKScene nodeWithFileNamed:@"Level" securelyWithClasses:[NSSet setWithObjects:SKNode.class, nil] andError:&error];
	P(@"securely: %s %lu, error %ld", class_getName(n.class), n.children.count, (long)error.code);

	for (NSString *name in @[ @"all", @"move", @"hide", @"other", @"lost", @"nowhere", @"" ]) {
		act(name, [SKAction actionNamed:name]);
		/* (on macOS an action that is another's name is made shorter twice) */
		if (![@[ @"all", @"other" ] containsObject:name]) act([name stringByAppendingString:@" in 1 s"], [SKAction actionNamed:name duration:1]);
	}
	act(@"all in 2 s", [SKAction actionNamed:@"all" duration:2]);
	act(@"other, reversed", [[SKAction actionNamed:@"other"] reversedAction]);
	P(@"one for a name: %d", [SKAction actionNamed:@"all"] == [SKAction actionNamed:@"all"]);
	NSURL *url = [NSBundle.mainBundle URLForResource:@"Actions" withExtension:@"sks"];
	act(@"move from a URL", [SKAction actionNamed:@"move" fromURL:url]);
	act(@"nowhere from a URL", [SKAction actionNamed:@"nowhere" fromURL:url]);
	act(@"from a scene", [SKAction actionNamed:@"move" fromURL:[NSBundle.mainBundle URLForResource:@"Level" withExtension:@"sks"]]);
	act(@"from no file", [SKAction actionNamed:@"move" fromURL:[NSURL fileURLWithPath:@"/nowhere.sks"]]);

	P(@"tiles: %@ %lu, one %d", [SKTileSet tileSetNamed:@"ground"].name, [SKTileSet tileSetNamed:@"ground"].type, [SKTileSet tileSetNamed:@"ground"] == [SKTileSet tileSetNamed:@"ground"]);
	for (NSString *name in @[ @"Tiles", @"One", @"Actions", @"Rubbish" ]) P(@"tiles in %@: %@", name, [SKTileSet tileSetFromURL:[NSBundle.mainBundle URLForResource:name withExtension:@"sks"]].name);
}

int main(int argc, char **argv)
{
	setvbuf(stdout, NULL, _IOLBF, 0);
	@autoreleasepool {
		if (argc > 1) {
			read_files();
			return 0;
		}
		NSFileManager *files = NSFileManager.defaultManager;
		NSString *app = [NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"spritekit-files-%d.app", getpid()]];
		folder = [app stringByAppendingPathComponent:@"Contents/Resources"];
		NSString *programs = [app stringByAppendingPathComponent:@"Contents/MacOS"], *program = [programs stringByAppendingPathComponent:@"files"];
		[files createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:NULL];
		[files createDirectoryAtPath:programs withIntermediateDirectories:YES attributes:nil error:NULL];
		[@{ @"CFBundleName" : @"Files Test", @"CFBundleExecutable" : @"files", @"CFBundleIdentifier" : @"org.finch.files-test", @"CFBundlePackageType" : @"APPL" } writeToFile:[app stringByAppendingPathComponent:@"Contents/Info.plist"] atomically:YES];
		write_files();
		char own[4096];
		uint32_t size = sizeof own;
		_NSGetExecutablePath(own, &size);
		if (![files copyItemAtPath:@(own) toPath:program error:NULL]) printf("can't copy the program\n");
		char *arguments[] = { (char *)program.fileSystemRepresentation, "read", NULL };
		pid_t pid;
		int status = -1;
		if (posix_spawn(&pid, arguments[0], NULL, NULL, arguments, environ) == 0) waitpid(pid, &status, 0);
		printf("ended with %d\n", status);
		[files removeItemAtPath:app error:NULL];
	}
	return 0;
}
