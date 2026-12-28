/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * What is in the .sks files that Xcode makes: scenes and other nodes, of the classes that were set
 * for them there, and actions with names. (Tile sets are read in SKTiles.m.)
 */
#import "SK_Finch.h"

/* --- classes set in the editor --- */

/* The names a Swift module's class is known by; without a module, that of the app. */
static Class classIn(NSString *module, NSString *name)
{
	if (name.length == 0) return Nil;
	Class c = NSClassFromString(name);
	if (c) return c;
	if (module.length == 0) module = [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleName"];
	if (![module isKindOfClass:NSString.class] || module.length == 0) return Nil;
	module = [[module componentsSeparatedByCharactersInSet:NSCharacterSet.alphanumericCharacterSet.invertedSet] componentsJoinedByString:@"_"];
	c = NSClassFromString([NSString stringWithFormat:@"%@.%@", module, name]);
	return c ?: NSClassFromString([NSString stringWithFormat:@"_TtC%lu%@%lu%@", strlen(module.UTF8String), module, strlen(name.UTF8String), name]);
}

/* A node's archive can name another class for it. */
Class SKCustomClass(NSCoder *c, Class own)
{
	if (![c containsValueForKey:@"_info"]) return Nil;
	NSMutableSet *classes = [NSMutableSet setWithObjects:NSDictionary.class, NSArray.class, NSString.class, NSNumber.class, NSData.class, NSDate.class, NSValue.class, NSColor.class, SKNode.class, SKAction.class, nil];
	if (c.allowedClasses) [classes unionSet:c.allowedClasses];
	NSDictionary *info = [c decodeObjectOfClasses:classes forKey:@"_info"];
	if (![info isKindOfClass:NSDictionary.class]) return Nil;
	NSString *name = info[@"_PB_previewSKNodeCustomClassName"], *module = info[@"_PB_previewSKNodeCustomModuleName"];
	if (![name isKindOfClass:NSString.class] || name.length == 0) return Nil;
	if (![module isKindOfClass:NSString.class]) module = nil;
	Class custom = classIn(module, name);
	if (custom == Nil) NSLog(@"Unable to load custom class '%@' from module '%@'", name, module);
	/* (one that isn't of this kind can't be made from the archive) */
	return custom != own && [custom isSubclassOfClass:own] ? custom : Nil;
}

/* Finds the classes that an archive has by the names of Swift's. */
@interface _SKClassFinder : NSObject <NSKeyedUnarchiverDelegate>
@end
@implementation _SKClassFinder
- (Class)unarchiver:(NSKeyedUnarchiver *)u cannotDecodeObjectOfClassName:(NSString *)name originalClasses:(NSArray<NSString *> *)names
{
	NSArray<NSString *> *parts = [name componentsSeparatedByString:@"."];
	return parts.count == 2 ? classIn(parts[0], parts[1]) ?: classIn(nil, parts[1]) : classIn(nil, name);
}
@end

NSKeyedUnarchiver *SKReader(NSData *data)
{
	static _SKClassFinder *finder;
	static dispatch_once_t once;
	dispatch_once(&once, ^{ finder = [_SKClassFinder new]; });
	NSKeyedUnarchiver *u = [[NSKeyedUnarchiver alloc] initForReadingFromData:data error:NULL];
	u.delegate = finder;
	return u;
}

/* --- actions with names --- */

/* The older form of a file of actions. */
@interface SKActionTable : NSObject <NSSecureCoding> { @public NSDictionary<NSString *, SKAction *> *_actions; } @end

static NSDictionary<NSString *, SKAction *> *named(NSDictionary *from)
{
	NSMutableDictionary *all = [NSMutableDictionary dictionary];
	if ([from isKindOfClass:NSDictionary.class])
		for (NSString *name in from)
			if ([name isKindOfClass:NSString.class] && [from[name] isKindOfClass:SKAction.class]) all[name] = from[name];
	return all;
}

@implementation SKActionTable
+ (BOOL)supportsSecureCoding { return YES; }
- (instancetype)initWithCoder:(NSCoder *)c
{
	if ((self = [super init])) _actions = named([c decodeObjectOfClasses:[NSSet setWithObjects:NSDictionary.class, NSString.class, SKAction.class, nil] forKey:@"_actionTableDict"]);
	return self;
}
- (void)encodeWithCoder:(NSCoder *)c { [c encodeObject:_actions forKey:@"_actionTableDict"]; }
@end

static NSDictionary<NSString *, SKAction *> *actionsIn(NSData *data)
{
	NSKeyedUnarchiver *u = data ? SKReader(data) : nil;
	id root = [u decodeObjectOfClasses:[NSSet setWithObjects:NSDictionary.class, NSString.class, SKAction.class, SKActionTable.class, nil] forKey:NSKeyedArchiveRootObjectKey];
	[u finishDecoding];
	if ([root isKindOfClass:SKActionTable.class]) return ((SKActionTable *)root)->_actions;
	return [root isKindOfClass:NSDictionary.class] ? named(root[@"actions"]) : nil;
}

/* Whether it is worth reading: a scene isn't made to look for actions. */
static BOOL hasActions(NSData *data)
{
	NSDictionary *archive = data ? [NSPropertyListSerialization propertyListWithData:data options:NSPropertyListImmutable format:NULL error:NULL] : nil;
	NSArray *objects = [archive isKindOfClass:NSDictionary.class] ? archive[@"$objects"] : nil;
	if (![objects isKindOfClass:NSArray.class] || objects.count < 3) return NO;
	/* (the root comes first, and then its first key) */
	if ([objects[1] isKindOfClass:NSDictionary.class] && objects[1][@"NS.keys"] && [objects[2] isEqual:@"actions"]) return YES;
	for (id o in objects)
		if ([o isKindOfClass:NSDictionary.class] && [o[@"$classname"] isEqual:@"SKActionTable"]) return YES;
	return NO;
}

/* What was read stays; of two with one name the last. */
static NSMutableDictionary<NSString *, SKAction *> *known;

static SKAction *find(NSString *name)
{
	if (name.length == 0) return nil;
	@synchronized(SKActionTable.class) {
		if (known == nil) known = [NSMutableDictionary dictionary];
		if (known[name]) return known[name];
		NSString *folder = NSBundle.mainBundle.bundlePath;
		for (NSString *file in [NSFileManager.defaultManager enumeratorAtPath:folder ?: @""]) {
			if ([file.pathExtension caseInsensitiveCompare:@"sks"] != NSOrderedSame) continue;
			NSData *data = [NSData dataWithContentsOfFile:[folder stringByAppendingPathComponent:file]];
			NSDictionary *actions = hasActions(data) ? actionsIn(data) : nil;
			if (actions[name] == nil) continue;
			[known addEntriesFromDictionary:actions];
			return known[name];
		}
	}
	return nil;
}

/* An action and those in it, as much faster or slower as the longest of them is to last that long. */
static void inAll(SKAction *a, void (^with)(SKAction *))
{
	with(a);
	for (SKAction *b in [a _inner]) inAll(b, with);
}
static SKAction *lasting(SKAction *a, double duration)
{
	if (a == nil) return nil;
	a = [a copy];
	__block double longest = 0;
	inAll(a, ^(SKAction *b) { longest = MAX(longest, b.duration); });
	if (longest > 0) inAll(a, ^(SKAction *b) { b.duration = duration * (b.duration / longest); });
	return a;
}

@implementation SKAction (SKFiles)
+ (SKAction *)actionNamed:(NSString *)name { return find(name); }
+ (SKAction *)actionNamed:(NSString *)name duration:(NSTimeInterval)duration { return lasting(find(name), duration); }
+ (SKAction *)actionNamed:(NSString *)name fromURL:(NSURL *)url
{
	NSDictionary *actions = name && url.isFileURL ? actionsIn([NSData dataWithContentsOfURL:url]) : nil;
	if (actions[name] == nil) return nil;
	@synchronized(SKActionTable.class) {
		if (known == nil) known = [NSMutableDictionary dictionary];
		[known addEntriesFromDictionary:actions];
	}
	return actions[name];
}
+ (SKAction *)actionNamed:(NSString *)name fromURL:(NSURL *)url duration:(NSTimeInterval)duration { return lasting([self actionNamed:name fromURL:url], duration); }
@end

/* An action of a file by its name, which the editor puts into others. It is looked for when it is needed; if there is none, it waits. */
@interface SKReferencedAction : SKAction
@end
@implementation SKReferencedAction {
	NSString *_name;
	SKAction *_found;
}
+ (instancetype)referenceActionWithName:(NSString *)name duration:(NSTimeInterval)duration
{
	SKReferencedAction *a = [[self alloc] init];
	a->_name = [name copy];
	a->_duration = duration;
	return a;
}
- (id)copyWithZone:(NSZone *)zone
{
	SKReferencedAction *a = [super copyWithZone:zone];
	a->_name = _name;
	return a;
}
- (void)encodeWithCoder:(NSCoder *)c
{
	[super encodeWithCoder:c];
	[c encodeObject:_name forKey:@"_referencedActionName"];
}
- (instancetype)initWithCoder:(NSCoder *)c
{
	if ((self = [super initWithCoder:c])) _name = [[c decodeObjectOfClass:NSString.class forKey:@"_referencedActionName"] copy];
	return self;
}
- (SKAction *)_action
{
	if (_found == nil) {
		_found = lasting(find(_name), _duration);
		if (_found == nil) {
			NSLog(@"SKAction: Error loading action named: \"%@\"", _name);
			_found = [SKAction waitForDuration:_duration];
		}
		if (_timingMode != SKActionTimingLinear) _found.timingMode = _timingMode;
		if (_timingFunction) _found.timingFunction = _timingFunction;
	}
	return _found;
}
- (void)setDuration:(NSTimeInterval)d { _duration = d, _found = nil; }
- (void)setTimingMode:(SKActionTimingMode)m { _timingMode = m, _found = nil; }
- (void)setTimingFunction:(SKActionTimingFunction)f { _timingFunction = [f copy], _found = nil; }
- (SKAction *)reversedAction { return [[self _action] reversedAction]; }
- (void)_restart
{
	[super _restart];
	[_found _restart];
}
- (double)_step:(double)time node:(SKNode *)node
{
	/* (one that leads back to itself does nothing) */
	static _Thread_local int depth;
	if (depth > 32) return 0;
	depth++;
	double end = [[self _action] _step:time * _speed node:node];
	depth--;
	return isfinite(end) && _speed > 0 ? end / _speed : end;
}
@end
