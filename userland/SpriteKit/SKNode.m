/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* SKNode: the tree, its geometry, searching by name, and what runs on it. */
#import "SK_Finch.h"
#include <fnmatch.h>

static BOOL inside(CGRect r, CGPoint p) { return p.x >= CGRectGetMinX(r) && p.x <= CGRectGetMaxX(r) && p.y >= CGRectGetMinY(r) && p.y <= CGRectGetMaxY(r); }

static NSValue *value(NSCoder *c, NSString *key, const char *type)
{
	if (![c containsValueForKey:key]) return nil;
	NSValue *v = [c decodeObjectOfClass:NSValue.class forKey:key];
	return [v isKindOfClass:NSValue.class] && strcmp(v.objCType, type) == 0 ? v : nil;
}

CGPoint SKDecodePoint(NSCoder *c, NSString *key, CGPoint otherwise)
{
	NSValue *v = value(c, key, @encode(NSPoint));
	return v ? v.pointValue : otherwise;
}

CGSize SKDecodeSize(NSCoder *c, NSString *key, CGSize otherwise)
{
	NSValue *v = value(c, key, @encode(NSSize));
	return v ? v.sizeValue : otherwise;
}

CGRect SKDecodeRect(NSCoder *c, NSString *key, CGRect otherwise)
{
	NSValue *v = value(c, key, @encode(NSRect));
	return v ? v.rectValue : otherwise;
}

static const int pointCounts[] = { 1, 1, 2, 3, 0 };

void SKEncodePathAs(NSCoder *c, NSString *key, CGPathRef path, double scale)
{
	NSMutableArray *elements = [NSMutableArray array];
	if (path)
		CGPathApplyWithBlock(path, ^(const CGPathElement *e) {
			NSMutableArray *points = [NSMutableArray array];
			for (int i = 0; i < pointCounts[e->type]; i++) [points addObject:[NSValue valueWithPoint:NSMakePoint(e->points[i].x * scale, e->points[i].y * scale)]];
			[elements addObject:[@{ @"type" : @(e->type), @"points" : points } mutableCopy]];
		});
	[c encodeObject:path ? elements : nil forKey:key];
}

void SKEncodePath(NSCoder *c, CGPathRef path) { SKEncodePathAs(c, @"_cgPath", path, 1); }
CGPathRef SKDecodePath(NSCoder *c) { return SKDecodePathAs(c, @"_cgPath", 1); }

/* (an archive may come from anywhere: what isn't a path's element is passed over) */
CGPathRef SKDecodePathAs(NSCoder *c, NSString *key, double scale)
{
	NSArray *elements = [c decodeObjectOfClasses:[NSSet setWithObjects:NSArray.class, NSDictionary.class, NSString.class, NSNumber.class, NSValue.class, nil] forKey:key];
	if (![elements isKindOfClass:NSArray.class]) return NULL;
	CGMutablePathRef path = CGPathCreateMutable();
	for (NSDictionary *e in elements) {
		if (![e isKindOfClass:NSDictionary.class] || ![e[@"type"] isKindOfClass:NSNumber.class] || ![e[@"points"] isKindOfClass:NSArray.class]) continue;
		int type = [e[@"type"] intValue];
		NSArray *points = e[@"points"];
		if (type < 0 || type > kCGPathElementCloseSubpath || (int)points.count != pointCounts[type] || (type != kCGPathElementMoveToPoint && CGPathIsEmpty(path))) continue;
		CGPoint p[3] = { { 0, 0 } };
		BOOL fine = YES;
		for (NSUInteger i = 0; i < points.count; i++) {
			if (![points[i] isKindOfClass:NSValue.class] || strcmp([points[i] objCType], @encode(NSPoint)) != 0) fine = NO;
			else p[i] = CGPointMake([points[i] pointValue].x * scale, [points[i] pointValue].y * scale);
		}
		if (!fine) continue;
		switch (type) {
		case kCGPathElementMoveToPoint: CGPathMoveToPoint(path, NULL, p[0].x, p[0].y); break;
		case kCGPathElementAddLineToPoint: CGPathAddLineToPoint(path, NULL, p[0].x, p[0].y); break;
		case kCGPathElementAddQuadCurveToPoint: CGPathAddQuadCurveToPoint(path, NULL, p[0].x, p[0].y, p[1].x, p[1].y); break;
		case kCGPathElementAddCurveToPoint: CGPathAddCurveToPoint(path, NULL, p[0].x, p[0].y, p[1].x, p[1].y, p[2].x, p[2].y); break;
		default: CGPathCloseSubpath(path);
		}
	}
	return path;
}

@implementation _SKRunning
@end

/* (@dynamic: so that nothing seems to work that doesn't) */
@implementation SKNode
@dynamic attributeValues;
@synthesize userInteractionEnabled = _userInteractionEnabled;

- (instancetype)init
{
	if ((self = [super init])) {
		_children = [NSMutableArray array];
		_scale = (SKVec2){ 1, 1 };
		_alpha = _speed = 1;
	}
	return self;
}

+ (instancetype)node { return [[self alloc] init]; }

+ (instancetype)nodeWithFileNamed:(NSString *)filename
{
	NSData *data = [self _dataOfFileNamed:filename];
	if (data == nil) return nil;
	NSKeyedUnarchiver *u = SKReader(data);
	u.requiresSecureCoding = NO;
	/* an archived scene can be read as the class it is asked of */
	if (self != SKNode.class) [u setClass:self forClassName:[self isSubclassOfClass:SKScene.class] ? @"SKScene" : @"SKNode"];
	id node = [u decodeObjectForKey:NSKeyedArchiveRootObjectKey];
	[u finishDecoding];
	return [node isKindOfClass:SKNode.class] ? node : nil;
}

+ (instancetype)nodeWithFileNamed:(NSString *)filename securelyWithClasses:(NSSet<Class> *)classes andError:(NSError **)error
{
	NSData *data = [self _dataOfFileNamed:filename];
	if (data == nil) {
		if (error) *error = [NSError errorWithDomain:NSCocoaErrorDomain code:NSFileReadNoSuchFileError userInfo:@{ NSFilePathErrorKey : filename ?: @"" }];
		return nil;
	}
	NSKeyedUnarchiver *u = SKReader(data);
	if (self != SKNode.class) [u setClass:self forClassName:[self isSubclassOfClass:SKScene.class] ? @"SKScene" : @"SKNode"];
	id node = [u decodeTopLevelObjectOfClasses:[classes setByAddingObject:self] forKey:NSKeyedArchiveRootObjectKey error:error];
	[u finishDecoding];
	if (u.error == nil && [node isKindOfClass:SKNode.class]) return node;
	if (error && *error == nil) *error = u.error;
	return nil;
}

+ (NSData *)_dataOfFileNamed:(NSString *)name
{
	if (name.length == 0) return nil;
	if (name.isAbsolutePath) return [NSData dataWithContentsOfFile:name];
	NSBundle *bundle = [NSBundle bundleForClass:self];
	NSString *path = nil;
	for (NSBundle *b in @[ NSBundle.mainBundle, bundle ]) {
		if (path == nil) path = [b pathForResource:name ofType:name.pathExtension.length ? nil : @"sks"];
		if (path == nil) path = [b pathForResource:name ofType:@"sks"];
	}
	return path ? [NSData dataWithContentsOfFile:path] : nil;
}

/* --- coding: macOS's keys, all of them objects --- */

+ (BOOL)supportsSecureCoding { return YES; }

- (void)encodeWithCoder:(NSCoder *)c
{
	[c encodeObject:NSStringFromClass(self.class) forKey:@"_originalClass"];
	[c encodeObject:_name forKey:@"_name"];
	[c encodeObject:@(_zPosition) forKey:@"_zPosition"];
	[c encodeObject:@(_zRotation) forKey:@"_zRotation"];
	[c encodeObject:@(_scale.x) forKey:@"_xScale"];
	[c encodeObject:@(_scale.y) forKey:@"_yScale"];
	[c encodeObject:@(_alpha) forKey:@"_opacity"];
	[c encodeObject:@(_paused) forKey:@"_paused"]; /* for older versions, */
	[c encodeObject:@(_paused) forKey:@"_skcPaused"]; /* and what is read */
	[c encodeObject:@(_hidden) forKey:@"_hidden"];
	[c encodeObject:_userData forKey:@"_userData"];
	[c encodeObject:_constraints forKey:@"_constraints"];
	[c encodeObject:_reachConstraints forKey:@"_reachConstraints"];
	[c encodeObject:[NSValue valueWithPoint:NSMakePoint(_position.x, _position.y)] forKey:@"_position"];
	[c encodeObject:@(_speed) forKey:@"_speed"];
	[c encodeBool:_userInteractionEnabled forKey:@"_userInteractionEnabled"];
	[c encodeObject:_physicsBody forKey:@"_PKPhysicsBody"];
	[c encodeObject:_children forKey:@"_children"];
	NSMutableArray *actions = [NSMutableArray array];
	NSMutableDictionary *keyed = [NSMutableDictionary dictionary];
	for (_SKRunning *r in _running) {
		[actions addObject:r->action];
		if (r->key) keyed[r->key] = r->action;
	}
	[c encodeObject:actions.count ? actions : nil forKey:@"_actions"];
	[c encodeObject:keyed.count ? keyed : nil forKey:@"_keyedActions"];
}

static float number(NSCoder *c, NSString *key, float otherwise)
{
	if (![c containsValueForKey:key]) return otherwise;
	id value = [c decodeObjectOfClass:NSNumber.class forKey:key];
	return value ? [value floatValue] : otherwise;
}

- (instancetype)initWithCoder:(NSCoder *)c
{
	Class custom = SKCustomClass(c, self.class);
	if (custom) return (id)[[custom alloc] initWithCoder:c];
	if ((self = [super init])) {
		_children = [NSMutableArray array];
		_name = [[c decodeObjectOfClass:NSString.class forKey:@"_name"] copy];
		_zPosition = number(c, @"_zPosition", 0);
		_zRotation = number(c, @"_zRotation", 0);
		_scale = (SKVec2){ number(c, @"_xScale", 1), number(c, @"_yScale", 1) };
		_alpha = number(c, @"_opacity", 1);
		_paused = number(c, @"_skcPaused", 0) != 0;
		_hidden = number(c, @"_hidden", 0) != 0;
		_speed = number(c, @"_speed", 1);
		NSSet *plain = [NSSet setWithObjects:NSDictionary.class, NSArray.class, NSString.class, NSNumber.class, NSData.class, NSDate.class, NSValue.class, NSColor.class, nil];
		_userData = [[c decodeObjectOfClasses:plain forKey:@"_userData"] mutableCopy];
		_constraints = [c decodeObjectOfClasses:[NSSet setWithObjects:NSArray.class, SKConstraint.class, nil] forKey:@"_constraints"];
		_reachConstraints = [c decodeObjectOfClass:SKReachConstraints.class forKey:@"_reachConstraints"];
		NSPoint p = SKDecodePoint(c, @"_position", CGPointZero);
		_position = (SKVec2){ p.x, p.y };
		_userInteractionEnabled = [c decodeBoolForKey:@"_userInteractionEnabled"];
		self.physicsBody = [c decodeObjectOfClass:SKPhysicsBody.class forKey:@"_PKPhysicsBody"];
		for (SKNode *child in [c decodeObjectOfClasses:[NSSet setWithObjects:NSArray.class, SKNode.class, nil] forKey:@"_children"])
			if ([child isKindOfClass:SKNode.class] && child->_parent == nil) [self addChild:child];
		NSDictionary *keyed = [c decodeObjectOfClasses:[NSSet setWithObjects:NSDictionary.class, NSString.class, SKAction.class, nil] forKey:@"_keyedActions"];
		for (SKAction *action in [c decodeObjectOfClasses:[NSSet setWithObjects:NSArray.class, SKAction.class, nil] forKey:@"_actions"])
			[self _run:action key:[keyed allKeysForObject:action].firstObject completion:nil];
	}
	return self;
}

- (id)copyWithZone:(NSZone *)zone
{
	SKNode *n = [[self.class allocWithZone:zone] init];
	[n _copyFrom:self];
	return n;
}

- (void)_copyFrom:(SKNode *)n
{
	_position = n->_position;
	_scale = n->_scale;
	_zPosition = n->_zPosition;
	_zRotation = n->_zRotation;
	_alpha = n->_alpha;
	_speed = n->_speed;
	_paused = n->_paused;
	_hidden = n->_hidden;
	_name = n->_name;
	_userData = [n->_userData mutableCopy];
	_userInteractionEnabled = n->_userInteractionEnabled;
	_constraints = n->_constraints;
	_reachConstraints = n->_reachConstraints;
	self.physicsBody = [n->_physicsBody copy];
	_bodyScale = n->_bodyScale;
	[self removeAllChildren];
	for (SKNode *child in n->_children) [self addChild:[child copy]];
	for (_SKRunning *r in n->_running) [self _run:r->action key:r->key completion:nil];
}

/* --- properties --- */

- (CGPoint)position { return CGPointMake(_position.x, _position.y); }
- (void)setPosition:(CGPoint)p { _position = (SKVec2){ p.x, p.y }; }
- (CGFloat)zPosition { return _zPosition; }
- (void)setZPosition:(CGFloat)z { _zPosition = z; }
- (CGFloat)zRotation { return _zRotation; }
- (void)setZRotation:(CGFloat)r { _zRotation = r; }
- (CGFloat)xScale { return _scale.x; }
- (void)setXScale:(CGFloat)s { _scale.x = s; }
- (CGFloat)yScale { return _scale.y; }
- (void)setYScale:(CGFloat)s { _scale.y = s; }
- (void)setScale:(CGFloat)s { self.xScale = s; self.yScale = s; }
- (CGFloat)speed { return _speed; }
- (void)setSpeed:(CGFloat)s { _speed = s; }
- (CGFloat)alpha { return _alpha; }
- (void)setAlpha:(CGFloat)a { _alpha = a; }
- (BOOL)isHidden { return _hidden; }
- (void)setHidden:(BOOL)h { _hidden = h; }
- (BOOL)isPaused { return _paused; }

/* Pausing is for the whole branch, as on macOS: a child that was paused goes on with its parent. */
- (void)setPaused:(BOOL)paused
{
	if (_paused == paused) return;
	_paused = paused;
	for (SKNode *child in [_children copy]) child.paused = paused;
}

- (NSString *)name { return _name; }
- (void)setName:(NSString *)name { _name = [name copy]; }
- (NSMutableDictionary *)userData { return _userData; }
- (void)setUserData:(NSMutableDictionary *)data { _userData = data; }
- (NSArray<SKConstraint *> *)constraints { return _constraints; }
- (void)setConstraints:(NSArray<SKConstraint *> *)c { _constraints = [c copy]; }
- (SKReachConstraints *)reachConstraints { return _reachConstraints; }
- (void)setReachConstraints:(SKReachConstraints *)r { _reachConstraints = [r copy]; }
- (SKNode *)parent { return _parent; }
- (NSArray<SKNode *> *)children { return [_children copy]; }

- (SKScene *)scene
{
	for (SKNode *n = self; n; n = n->_parent)
		if ([n isKindOfClass:SKScene.class]) return (SKScene *)n;
	return nil;
}

/* --- the tree --- */

- (void)addChild:(SKNode *)node { [self insertChild:node atIndex:_children.count]; }

- (void)insertChild:(SKNode *)node atIndex:(NSInteger)index
{
	if (node == nil) [NSException raise:@"Attemped to add nil node" format:@"Attemped to add nil node to parent: %@", self];
	if (node->_parent) [NSException raise:NSInvalidArgumentException format:@"Attemped to add a SKNode which already has a parent: %@", node];
	if ([self inParentHierarchy:node] || node == self) [NSException raise:NSInvalidArgumentException format:@"Setting this node as parent would create a loop: %@", node];
	if (index < 0 || index > (NSInteger)_children.count) [NSException raise:NSRangeException format:@"-[SKNode insertChild:atIndex:]: index %ld beyond bounds [0 .. %lu]", (long)index, (unsigned long)_children.count];
	[_children insertObject:node atIndex:index];
	node->_parent = self;
	SKScene *scene = self.scene;
	if (scene) [node _entered:scene];
}

/* --- the physics --- */

- (SKPhysicsBody *)physicsBody { return _physicsBody; }

- (void)setPhysicsBody:(SKPhysicsBody *)body
{
	if (body == _physicsBody) return;
	SKScene *scene = self.scene;
	if (_physicsBody) {
		if (scene) [scene.physicsWorld _removeBody:_physicsBody];
		if (_physicsBody.node == self) _physicsBody.node = nil;
	}
	_physicsBody = body;
	if (body == nil) return;
	body.node = self;
	_bodyScale = _scale;
	if (scene) [scene.physicsWorld _addBody:body];
}

- (void)_entered:(SKScene *)scene
{
	if (_physicsBody) [scene.physicsWorld _addBody:_physicsBody];
	for (SKNode *child in _children) [child _entered:scene];
}

- (void)_left:(SKScene *)scene
{
	if (_physicsBody) [scene.physicsWorld _removeBody:_physicsBody];
	for (SKNode *child in _children) [child _left:scene];
}

- (double)_worldAngle
{
	double a = 0;
	for (SKNode *n = self; n && ![n isKindOfClass:SKScene.class]; n = n->_parent) a += n->_zRotation;
	return a;
}

- (SKVec2)_worldScale
{
	SKVec2 s = { 1, 1 };
	for (SKNode *n = self; n && ![n isKindOfClass:SKScene.class]; n = n->_parent) s.x *= n->_scale.x, s.y *= n->_scale.y;
	return s;
}

- (void)dealloc
{
	for (SKNode *child in _children) child->_parent = nil;
}

- (void)removeFromParent
{
	SKNode *parent = _parent, *me = self; /* (the parent may hold the last reference) */
	if (parent == nil) return;
	SKScene *scene = self.scene;
	if (scene) [self _left:scene];
	_parent = nil;
	[parent->_children removeObjectIdenticalTo:me];
}

- (void)removeAllChildren
{
	for (SKNode *child in [_children copy]) [child removeFromParent];
}

- (void)removeChildrenInArray:(NSArray<SKNode *> *)nodes
{
	for (SKNode *n in [nodes copy])
		if (n->_parent == self) [n removeFromParent];
}

- (void)moveToParent:(SKNode *)parent
{
	CGPoint p = _parent ? [parent convertPoint:self.position fromNode:_parent] : self.position;
	SKNode *me = self;
	[me removeFromParent];
	[parent addChild:me];
	me.position = p;
}

- (BOOL)inParentHierarchy:(SKNode *)parent
{
	for (SKNode *n = _parent; n; n = n->_parent)
		if (n == parent) return YES;
	return NO;
}

/* --- searching: parts between slashes, each a pattern as the shell's --- */

/* Calls the block for each node that the parts after `at` lead to; NO to stop. */
- (BOOL)_match:(NSArray<NSString *> *)parts at:(NSUInteger)at deep:(BOOL)deep block:(BOOL (^)(SKNode *))block
{
	if (at == parts.count) return block(self);
	NSString *part = parts[at];
	if ([part isEqualToString:@"."]) {
		if (![self _match:parts at:at + 1 deep:NO block:block]) return NO;
	} else if ([part isEqualToString:@".."]) {
		if (![_parent ?: self _match:parts at:at + 1 deep:NO block:block]) return NO;
	} else {
		NSArray *children = [_children copy];
		for (SKNode *child in children)
			if (fnmatch(part.UTF8String, (child->_name ?: @"").UTF8String, 0) == 0 && ![child _match:parts at:at + 1 deep:NO block:block]) return NO;
	}
	if (deep)
		for (SKNode *child in [_children copy])
			if (![child _match:parts at:at deep:YES block:block]) return NO;
	return YES;
}

- (void)_search:(NSString *)name block:(BOOL (^)(SKNode *))block
{
	SKNode *start = self;
	BOOL deep = NO;
	if ([name hasPrefix:@"/"]) {
		while (start->_parent) start = start->_parent;
		deep = [name hasPrefix:@"//"];
		name = [name substringFromIndex:deep ? 2 : 1];
	}
	if (name.length == 0) return;
	[start _match:[name componentsSeparatedByString:@"/"] at:0 deep:deep block:block];
}

- (SKNode *)childNodeWithName:(NSString *)name
{
	__block SKNode *found = nil;
	[self _search:name block:^(SKNode *n) { found = n; return NO; }];
	return found;
}

- (void)enumerateChildNodesWithName:(NSString *)name usingBlock:(void (^)(SKNode *, BOOL *))block
{
	[self _search:name block:^(SKNode *n) {
		BOOL stop = NO;
		block(n, &stop);
		return (BOOL)!stop;
	}];
}

- (NSArray<SKNode *> *)objectForKeyedSubscript:(NSString *)name
{
	NSMutableArray *found = [NSMutableArray array];
	[self _search:name block:^(SKNode *n) { [found addObject:n]; return YES; }];
	return found;
}

/* --- geometry --- */

- (CGAffineTransform)_transform
{
	double c = cos(_zRotation), s = sin(_zRotation);
	return CGAffineTransformMake(c * _scale.x, s * _scale.x, -s * _scale.y, c * _scale.y, _position.x, _position.y);
}

- (CGAffineTransform)_worldTransform
{
	CGAffineTransform t = CGAffineTransformIdentity;
	for (SKNode *n = self; n; n = n->_parent) t = CGAffineTransformConcat(t, [n _transform]);
	return t;
}

- (CGRect)_content { return CGRectNull; }

/* Frames are told in whole thousandths, as floats. */
static double thousandths(double v) { return rintf((float)v * 1000) / 1000; }
static CGRect told(CGRect r) { return CGRectMake(thousandths(r.origin.x), thousandths(r.origin.y), thousandths(r.size.width), thousandths(r.size.height)); }

- (CGRect)frame
{
	CGRect r = [self _content];
	return told(CGRectIsNull(r) ? (CGRect){ self.position, { 0, 0 } } : CGRectApplyAffineTransform(r, [self _transform]));
}

/* (what has no size doesn't count) */
- (CGRect)_coveredBy:(CGAffineTransform)t
{
	t = CGAffineTransformConcat([self _transform], t);
	CGRect all = [self _content];
	all = CGRectIsEmpty(all) ? CGRectNull : CGRectApplyAffineTransform(all, t);
	for (SKNode *child in _children) all = CGRectUnion(all, [child _coveredBy:t]);
	return all;
}

- (NSData *)_copyImageData { return [[[[SKView alloc] initWithFrame:NSMakeRect(0, 0, 1, 1)] textureFromNode:self] _copyImageData]; }

- (CGRect)calculateAccumulatedFrame
{
	CGRect r = [self _coveredBy:CGAffineTransformIdentity];
	return told(CGRectIsNull(r) ? (CGRect){ self.position, { 0, 0 } } : r);
}

- (CGPoint)convertPoint:(CGPoint)point fromNode:(SKNode *)node
{
	point = CGPointApplyAffineTransform(point, [node _worldTransform]);
	return CGPointApplyAffineTransform(point, CGAffineTransformInvert([self _worldTransform]));
}

- (CGPoint)convertPoint:(CGPoint)point toNode:(SKNode *)node { return [node convertPoint:point fromNode:self]; }

- (BOOL)containsPoint:(CGPoint)p
{
	return inside([self calculateAccumulatedFrame], p);
}

- (BOOL)intersectsNode:(SKNode *)node
{
	SKNode *a = _parent, *b = node->_parent;
	CGRect r = [self calculateAccumulatedFrame], q = [node calculateAccumulatedFrame];
	if (a) r = CGRectApplyAffineTransform(r, [a _worldTransform]);
	if (b) q = CGRectApplyAffineTransform(q, [b _worldTransform]);
	return CGRectIntersectsRect(r, q) && !CGRectIsEmpty(CGRectIntersection(r, q));
}

/* The nodes below a point, the one that is drawn last first; those that are there only by what their children cover are last, as on macOS. The point is in the parent's coordinates. */
static void hits(SKNode *node, CGPoint p, double z, NSUInteger *order, NSMutableArray *found)
{
	if (node->_hidden || node->_alpha <= 0) return;
	z += node->_zPosition;
	if ([node containsPoint:p]) [found addObject:@[ @(z), @(*order), node, @(inside(node.frame, p)) ]];
	(*order)++;
	CGAffineTransform t = [node _transform];
	if (fabs(t.a * t.d - t.b * t.c) < 1e-12) return;
	p = CGPointApplyAffineTransform(p, CGAffineTransformInvert(t));
	for (SKNode *child in node->_children) hits(child, p, z, order, found);
}

- (NSArray<SKNode *> *)nodesAtPoint:(CGPoint)p
{
	NSMutableArray *found = [NSMutableArray array];
	NSUInteger order = 0;
	for (SKNode *child in _children) hits(child, p, 0, &order, found);
	[found sortUsingComparator:^(NSArray *a, NSArray *b) {
		NSComparisonResult r = [b[3] compare:a[3]] ?: [b[0] compare:a[0]];
		return r ?: [b[1] compare:a[1]];
	}];
	NSMutableArray *nodes = [NSMutableArray array];
	for (NSArray *a in found) [nodes addObject:a[2]];
	return nodes;
}

- (SKNode *)nodeAtPoint:(CGPoint)p { return [self nodesAtPoint:p].firstObject ?: self; }

- (BOOL)isEqualToNode:(SKNode *)n
{
	if (n == self) return YES;
	if (n.class != self.class || n->_children.count != _children.count) return NO;
	if (n->_position.x != _position.x || n->_position.y != _position.y || n->_scale.x != _scale.x || n->_scale.y != _scale.y || n->_zPosition != _zPosition || n->_zRotation != _zRotation ||
	    n->_alpha != _alpha || n->_hidden != _hidden || !(n->_name == _name || [n->_name isEqual:_name])) return NO;
	for (NSUInteger i = 0; i < _children.count; i++)
		if (![_children[i] isEqualToNode:n->_children[i]]) return NO;
	return YES;
}

/* --- actions --- */

- (void)_run:(SKAction *)action key:(NSString *)key completion:(void (^)(void))completion
{
	if (action == nil) return;
	if (key) [self removeActionForKey:key];
	_SKRunning *r = [[_SKRunning alloc] init];
	r->action = [action copy];
	[r->action _restart];
	r->key = [key copy];
	r->completion = [completion copy];
	if (_running == nil) _running = [NSMutableArray array];
	[_running addObject:r];
}

- (void)runAction:(SKAction *)action { [self _run:action key:nil completion:nil]; }
- (void)runAction:(SKAction *)action completion:(void (^)(void))block { [self _run:action key:nil completion:block]; }
- (void)runAction:(SKAction *)action withKey:(NSString *)key { [self _run:action key:key completion:nil]; }
- (BOOL)hasActions { return _running.count > 0; }

- (SKAction *)actionForKey:(NSString *)key
{
	for (_SKRunning *r in _running)
		if ([r->key isEqualToString:key]) return r->action;
	return nil;
}

- (void)removeActionForKey:(NSString *)key
{
	for (_SKRunning *r in [_running copy])
		if ([r->key isEqualToString:key]) {
			r->removed = YES;
			[_running removeObjectIdenticalTo:r];
		}
}

- (void)removeAllActions
{
	for (_SKRunning *r in _running) r->removed = YES;
	[_running removeAllObjects];
}

/* Children first, as on macOS. Paused branches are visited as well, so that no time passes for them. */
- (void)_update:(double)time speed:(float)speed paused:(BOOL)paused
{
	speed *= _speed;
	paused |= _paused;
	if (_children.count)
		for (SKNode *child in [_children copy]) [child _update:time speed:speed paused:paused];
	if (_running.count == 0) return;
	NSMutableArray<_SKRunning *> *ended = nil;
	for (_SKRunning *r in [_running copy]) {
		if (r->removed) continue;
		double passed = r->begun ? time - r->last : 0;
		if (paused) passed = 0;
		r->last = time;
		if (paused && !r->begun) continue;
		r->begun = YES;
		r->time += passed * speed;
		if (isfinite([r->action _step:r->time node:self]) && !r->removed) {
			if (ended == nil) ended = [NSMutableArray array];
			[ended addObject:r];
		}
	}
	for (_SKRunning *r in ended) {
		if (r->removed) continue;
		r->removed = YES;
		[_running removeObjectIdenticalTo:r];
		if (r->completion && ![r->action _endsSilently]) r->completion();
	}
}

- (void)_applyConstraints
{
	for (SKConstraint *c in _constraints) [c _applyTo:self];
	for (SKNode *child in [_children copy]) [child _applyConstraints];
}

- (void)_moveToScenePoint:(CGPoint)p
{
	if (_parent) p = CGPointApplyAffineTransform(p, CGAffineTransformInvert([_parent _worldTransform]));
	self.position = p;
}

/* --- drawing --- */

- (void)_addTo:(SKDrawing *)drawing transform:(CGAffineTransform)t alpha:(float)alpha z:(double)z { }
- (BOOL)_drawsChildren { return NO; }

- (NSString *)description
{
	CGRect r = [self calculateAccumulatedFrame];
	return [NSString stringWithFormat:@"<%@> name:'%@' position:%@ scale:{%.2f, %.2f} accumulatedFrame:%@", self.class, _name, SKPointText(self.position), _scale.x, _scale.y, SKRectText(r)];
}

- (NSResponder *)nextResponder { return [super nextResponder]; }
@end

@implementation NSEvent (SKNodeEvent)
- (CGPoint)locationInNode:(SKNode *)node
{
	SKScene *scene = node.scene;
	SKView *view = scene.view;
	if (view == nil) return CGPointZero;
	CGPoint p = [view convertPoint:[view convertPoint:self.locationInWindow fromView:nil] toScene:scene];
	return [scene convertPoint:p toNode:node];
}
@end
