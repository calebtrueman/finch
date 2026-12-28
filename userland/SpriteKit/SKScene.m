/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* Scenes, the views that show them, and the renderer without a view. */
#import "SK_Finch.h"
#import <QuartzCore/QuartzCore.h>

double SKNow(void) { return CACurrentMediaTime(); }

@implementation SKScene {
	CGSize _size;
	SKRGBA _background;
	double _clock, _last;
	BOOL _started;
	SKPhysicsWorld *_world;
}
/* What needs AVFoundation's engine comes later. */
@dynamic audioEngine, listener;
@synthesize scaleMode = _scaleMode, camera = _camera, delegate = _delegate, anchorPoint = _anchorPoint;

- (void)_defaults
{
	_background = (SKRGBA){ 0.15f, 0.15f, 0.15f, 1 };
	self.userInteractionEnabled = YES;
	self.shouldEnableEffects = NO;
}

- (instancetype)initWithSize:(CGSize)size
{
	if ((self = [super init])) {
		[self _defaults];
		_size = size;
		/* (as on macOS, where a scene from an archive, and a copy, keep the 1) */
		[self.physicsWorld _setBounce:0.1f];
		[self didChangeSize:size]; /* (it was that from the start, by what macOS says) */
		[self sceneDidLoad];
	}
	return self;
}

- (instancetype)init { return [self initWithSize:CGSizeMake(1, 1)]; }
+ (instancetype)sceneWithSize:(CGSize)size { return [[self alloc] initWithSize:size]; }

- (void)encodeWithCoder:(NSCoder *)c
{
	[super encodeWithCoder:c];
	[c encodeObject:[NSValue valueWithRect:NSMakeRect(0, 0, _size.width, _size.height)] forKey:@"Scene_bounds"];
	[c encodeObject:[NSValue valueWithPoint:_anchorPoint] forKey:@"_anchorPoint"];
	[c encodeObject:@(_background.r) forKey:@"_backgroundColorR"];
	[c encodeObject:@(_background.g) forKey:@"_backgroundColorG"];
	[c encodeObject:@(_background.b) forKey:@"_backgroundColorB"];
	[c encodeObject:@(_background.a) forKey:@"_backgroundColorA"];
	[c encodeObject:@(_scaleMode) forKey:@"_scaleMode"];
	[c encodeObject:self.camera forKey:@"_camera"];
	[c encodeObject:self.physicsWorld forKey:@"_physicsWorld"];
}

- (instancetype)initWithCoder:(NSCoder *)c
{
	/* (first: the nodes that are read next bring their bodies to it) */
	_world = [c decodeObjectOfClass:SKPhysicsWorld.class forKey:@"_physicsWorld"];
	if ((self = [super initWithCoder:c])) {
		_size = SKDecodeRect(c, @"Scene_bounds", CGRectMake(0, 0, 1, 1)).size;
		_anchorPoint = SKDecodePoint(c, @"_anchorPoint", CGPointZero);
		float v[4] = { 0.15f, 0.15f, 0.15f, 1 };
		NSArray *keys = @[ @"_backgroundColorR", @"_backgroundColorG", @"_backgroundColorB", @"_backgroundColorA" ];
		for (int i = 0; i < 4; i++) {
			NSNumber *n = [c decodeObjectOfClass:NSNumber.class forKey:keys[i]];
			if (n) v[i] = n.floatValue;
		}
		_background = (SKRGBA){ v[0], v[1], v[2], v[3] };
		_scaleMode = [[c decodeObjectOfClass:NSNumber.class forKey:@"_scaleMode"] integerValue];
		_camera = [c decodeObjectOfClass:SKCameraNode.class forKey:@"_camera"];
		self.userInteractionEnabled = YES;
		[self sceneDidLoad];
	}
	return self;
}

- (void)_copyFrom:(SKScene *)n
{
	[super _copyFrom:n];
	_size = n->_size;
	_anchorPoint = n->_anchorPoint;
	_background = n->_background;
	_scaleMode = n->_scaleMode;
	self.physicsWorld.gravity = n.physicsWorld.gravity;
	self.physicsWorld.speed = n.physicsWorld.speed;
}

- (SKPhysicsWorld *)physicsWorld
{
	if (_world == nil) _world = [[SKPhysicsWorld alloc] init];
	return _world;
}

- (CGSize)size { return _size; }
- (void)setSize:(CGSize)size
{
	CGSize old = _size;
	_size = size;
	[self didChangeSize:old];
}
- (NSColor *)backgroundColor { return SKColorFromRGBA(_background); }
- (void)setBackgroundColor:(NSColor *)c { _background = SKRGBAFromColor(c); }
- (SKView *)view { return _skView; }

- (CGRect)_content { return CGRectMake(-_anchorPoint.x * _size.width, -_anchorPoint.y * _size.height, _size.width, _size.height); }

- (CGRect)frame { return [self _content]; }
- (void)setPosition:(CGPoint)p { NSLog(@"SKScene: Setting the position of a SKScene has no effect."); }

- (void)sceneDidLoad { }
- (void)update:(NSTimeInterval)time { }
- (void)didEvaluateActions { }
- (void)didSimulatePhysics { }
- (void)didApplyConstraints { }
- (void)didFinishUpdate { }
- (void)didMoveToView:(SKView *)view { }
- (void)willMoveFromView:(SKView *)view { }
- (void)didChangeSize:(CGSize)old { }

- (void)_setView:(SKView *)view { _skView = view; }

/* A frame. The scene has a clock of its own, which stands still while it is paused. */
- (double)_time { return _clock; }

- (void)_updateAt:(double)time
{
	double passed = _started && !_resetsTime ? MAX(0, time - _last) : 0;
	_started = YES;
	_resetsTime = NO;
	_last = time;
	if (self.paused) return;
	_clock += passed;
	id<SKSceneDelegate> d = self.delegate;
	if ([d respondsToSelector:@selector(update:forScene:)]) [d update:time forScene:self];
	else [self update:time];
	[self _update:_clock speed:1 paused:NO];
	if ([d respondsToSelector:@selector(didEvaluateActionsForScene:)]) [d didEvaluateActionsForScene:self];
	else [self didEvaluateActions];
	/* (a first frame, or one at the time of the last, counts as a sixtieth) */
	if (!self.paused) [_world _step:passed > 0x1p-23 ? passed : (double)(1 / 60.0f)];
	if ([d respondsToSelector:@selector(didSimulatePhysicsForScene:)]) [d didSimulatePhysicsForScene:self];
	else [self didSimulatePhysics];
	[self _applyConstraints];
	if ([d respondsToSelector:@selector(didApplyConstraintsForScene:)]) [d didApplyConstraintsForScene:self];
	else [self didApplyConstraints];
	if ([d respondsToSelector:@selector(didFinishUpdateForScene:)]) [d didFinishUpdateForScene:self];
	else [self didFinishUpdate];
}

- (CGAffineTransform)_transformToSize:(CGSize)view
{
	CGAffineTransform t = CGAffineTransformIdentity;
	SKCameraNode *camera = self.camera;
	if (camera && camera.scene == self) {
		CGAffineTransform c = CGAffineTransformIdentity;
		for (SKNode *n = camera; n && n != self; n = n.parent) c = CGAffineTransformConcat(c, [n _transform]);
		if (fabs(c.a * c.d - c.b * c.c) > 1e-12) t = CGAffineTransformInvert(c);
	}
	t = CGAffineTransformConcat(t, CGAffineTransformMakeTranslation(_anchorPoint.x * _size.width, _anchorPoint.y * _size.height));
	double sx = _size.width > 0 ? view.width / _size.width : 1, sy = _size.height > 0 ? view.height / _size.height : 1;
	if (_scaleMode == SKSceneScaleModeAspectFill) sx = sy = MAX(sx, sy);
	if (_scaleMode == SKSceneScaleModeAspectFit) sx = sy = MIN(sx, sy);
	t = CGAffineTransformConcat(t, CGAffineTransformMakeScale(sx, sy));
	return CGAffineTransformConcat(t, CGAffineTransformMakeTranslation((view.width - _size.width * sx) / 2, (view.height - _size.height * sy) / 2));
}

- (void)_renderInto:(_SKPixels *)target size:(CGSize)size scale:(double)scale transparent:(BOOL)transparent
{
	float a = transparent ? _background.a : 1;
	uint8_t c[4] = { (uint8_t)(_background.r * a * 255), (uint8_t)(_background.g * a * 255), (uint8_t)(_background.b * a * 255), (uint8_t)(a * 255) };
	memset_pattern4(target->data, c, (size_t)target->width * target->height * 4);
	SKDrawing *drawing = [[SKDrawing alloc] init];
	drawing->scale = scale;
	CGAffineTransform t = [self _transformToSize:size];
	if (self.shouldEnableEffects) [self _addTo:drawing transform:t alpha:self.alpha z:0];
	else if (!self.hidden)
		for (SKNode *child in self.children) [drawing addNode:child transform:t alpha:self.alpha z:0];
	[drawing renderInto:target transform:CGAffineTransformMake(scale, 0, 0, -scale, 0, target->height)];
	if (_scaleMode == SKSceneScaleModeAspectFit) {
		/* the bars beside the scene are black */
		CGRect r = CGRectApplyAffineTransform(CGRectMake(0, 0, _size.width, _size.height), ({
			double s = MIN(size.width / _size.width, size.height / _size.height);
			CGAffineTransformMake(s, 0, 0, s, (size.width - _size.width * s) / 2, (size.height - _size.height * s) / 2);
		}));
		int x0 = (int)round(CGRectGetMinX(r) * scale), x1 = (int)round(CGRectGetMaxX(r) * scale), y0 = (int)round(CGRectGetMinY(r) * scale), y1 = (int)round(CGRectGetMaxY(r) * scale);
		uint8_t black[4] = { 0, 0, 0, transparent ? 0 : 255 };
		for (int y = 0; y < target->height; y++) {
			uint8_t *row = target->data + (size_t)y * target->width * 4;
			if (y < target->height - y1 || y >= target->height - y0) memset_pattern4(row, black, (size_t)target->width * 4);
			else {
				if (x0 > 0) memset_pattern4(row, black, (size_t)MIN(x0, target->width) * 4);
				if (x1 < target->width) memset_pattern4(row + (size_t)MAX(x1, 0) * 4, black, (size_t)(target->width - MAX(x1, 0)) * 4);
			}
		}
	}
}

- (CGPoint)convertPointFromView:(CGPoint)p { return _skView ? [_skView convertPoint:p toScene:self] : p; }
- (CGPoint)convertPointToView:(CGPoint)p { return _skView ? [_skView convertPoint:p fromScene:self] : p; }

- (NSString *)description
{
	return [NSString stringWithFormat:@"<%@> name:'%@' frame:%@ anchor:%@", self.class, _name, SKRectText(self.frame), SKPointText(_anchorPoint)];
}
@end

/* --- the view --- */

@implementation SKView {
	SKScene *_scene;
	NSTimer *_timer;
	double _lastFrame;
	/* a transition that runs */
	SKTransition *_transition;
	SKScene *_leaving;
	double _transitionStart;
	/* the node that was clicked gets the rest of the drag */
	NSResponder *_pressed[3];
	double _counted;
	int _frames, _fps;
	__weak NSObject<SKViewDelegate> *_viewDelegate;
	NSInteger _framesPerSecond;
}
/* (these show what isn't there yet) */
@dynamic showsPhysics, showsFields;
@synthesize paused = _paused, showsFPS = _showsFPS, showsDrawCount = _showsDrawCount, showsNodeCount = _showsNodeCount, showsQuadCount = _showsQuadCount, asynchronous = _asynchronous,
            allowsTransparency = _allowsTransparency, ignoresSiblingOrder = _ignoresSiblingOrder, shouldCullNonVisibleNodes = _shouldCullNonVisibleNodes, disableDepthStencilBuffer = _disableDepthStencilBuffer;

+ (BOOL)supportsSecureCoding { return YES; }

- (void)_setUp
{
	_asynchronous = _shouldCullNonVisibleNodes = YES;
	_framesPerSecond = 60;
	self.wantsLayer = YES;
	self.layerContentsRedrawPolicy = NSViewLayerContentsRedrawNever;
	self.layer.contentsGravity = kCAGravityResize;
}

- (instancetype)initWithFrame:(NSRect)frame
{
	if ((self = [super initWithFrame:frame])) [self _setUp];
	return self;
}

- (instancetype)initWithCoder:(NSCoder *)c
{
	if ((self = [super initWithCoder:c])) [self _setUp];
	return self;
}

- (void)dealloc { [_timer invalidate]; }

- (NSObject<SKViewDelegate> *)delegate { return _viewDelegate; }
- (void)setDelegate:(NSObject<SKViewDelegate> *)d { _viewDelegate = d; }
- (NSInteger)preferredFramesPerSecond { return _framesPerSecond; }
- (void)setPreferredFramesPerSecond:(NSInteger)n
{
	_framesPerSecond = n;
	[self _startOrStop:YES];
}
- (float)preferredFrameRate { return _framesPerSecond; }
- (void)setPreferredFrameRate:(float)r { self.preferredFramesPerSecond = r; }
- (NSInteger)frameInterval { return _framesPerSecond > 0 ? MAX(1, 60 / _framesPerSecond) : 1; }
- (void)setFrameInterval:(NSInteger)i { self.preferredFramesPerSecond = 60 / MAX(1, i); }

- (BOOL)isOpaque { return !_allowsTransparency; }
- (BOOL)acceptsFirstResponder { return YES; }
- (SKScene *)scene { return _scene; }

- (double)_scale
{
	double s = self.window ? self.window.backingScaleFactor : NSScreen.mainScreen.backingScaleFactor;
	return s > 0 ? s : 1;
}

/* --- frames --- */

/* Frames are made while there is a scene and a window to show it in. */
- (void)_startOrStop:(BOOL)again
{
	BOOL wanted = _scene != nil && self.window != nil;
	if (_timer && (!wanted || again)) {
		[_timer invalidate];
		_timer = nil;
	}
	if (!wanted || _timer) return;
	__weak SKView *view = self;
	_timer = [NSTimer timerWithTimeInterval:1.0 / (_framesPerSecond > 0 ? MIN(_framesPerSecond, 120) : 60) repeats:YES block:^(NSTimer *t) {
		SKView *me = view;
		if (me) [me _frame];
		else [t invalidate];
	}];
	[NSRunLoop.mainRunLoop addTimer:_timer forMode:NSRunLoopCommonModes];
}

- (void)viewDidMoveToWindow
{
	[super viewDidMoveToWindow];
	[self _startOrStop:NO];
}

- (void)setFrameSize:(NSSize)size
{
	[super setFrameSize:size];
	[self _fitScene];
}

- (void)_fitScene
{
	if (_scene.scaleMode == SKSceneScaleModeResizeFill && self.bounds.size.width > 0 && self.bounds.size.height > 0) _scene.size = self.bounds.size;
}

- (void)presentScene:(SKScene *)scene
{
	_transition = nil;
	_leaving = nil;
	[self _show:scene];
}

- (void)_show:(SKScene *)scene
{
	SKScene *old = _scene;
	if (old) {
		[old willMoveFromView:self];
		[old _setView:nil];
	}
	if (scene.view != self) [scene.view presentScene:nil];
	_scene = scene;
	[scene _setView:self];
	if (scene) scene->_resetsTime = YES;
	[self _fitScene];
	if (scene) [scene didMoveToView:self];
	else self.layer.contents = nil;
	[self _startOrStop:NO];
}

- (void)presentScene:(SKScene *)scene transition:(SKTransition *)transition
{
	SKScene *old = _scene;
	[self presentScene:scene];
	if (old == nil || scene == nil || old == scene || transition == nil || transition->_duration <= 0) return;
	_leaving = old;
	_transition = transition;
	_transitionStart = SKNow();
}

- (_SKPixels *)_pixels
{
	double scale = [self _scale];
	CGSize size = self.bounds.size;
	return [_SKPixels pixelsWithWidth:(int)ceil(size.width * scale) height:(int)ceil(size.height * scale)];
}

- (void)_frame
{
	double now = SKNow();
	SKScene *scene = _scene;
	if (scene == nil) return;
	if (_paused || self.hiddenOrHasHiddenAncestor) {
		scene->_resetsTime = YES;
		return;
	}
	NSObject<SKViewDelegate> *d = _viewDelegate;
	if ([d respondsToSelector:@selector(view:shouldRenderAtTime:)] && ![d view:self shouldRenderAtTime:now]) return;
	/* after a long time without frames the scene goes on from where it was */
	if (now - _lastFrame > 1) scene->_resetsTime = YES;
	_lastFrame = now;
	double ratio = _transition ? (now - _transitionStart) / _transition->_duration : 1;
	if (ratio >= 1 && _transition) {
		_transition = nil;
		_leaving = nil;
		scene->_resetsTime = YES;
	}
	if (_transition == nil || !_transition.pausesIncomingScene) [scene _updateAt:now];
	if (_transition && !_transition.pausesOutgoingScene) [_leaving _updateAt:now];
	if (_scene != scene) return; /* (the update showed another) */
	_SKPixels *target = [self _pixels];
	if (target == nil) return;
	CGSize size = self.bounds.size;
	double scale = [self _scale];
	if (_transition) {
		_SKPixels *a = [self _pixels], *b = [self _pixels];
		[_leaving _renderInto:a size:size scale:scale transparent:_allowsTransparency];
		[scene _renderInto:b size:size scale:scale transparent:_allowsTransparency];
		[_transition _drawFrom:[[SKTexture alloc] _initWithPixels:a size:size] to:[[SKTexture alloc] _initWithPixels:b size:size] ratio:ratio in:target];
	} else {
		[scene _renderInto:target size:size scale:scale transparent:_allowsTransparency];
	}
	_frames++;
	if (now - _counted >= 1) {
		_fps = (int)round(_frames / (now - _counted));
		_counted = now;
		_frames = 0;
	}
	if (_showsFPS || _showsNodeCount) [self _drawCountsIn:target scale:scale];
	CGImageRef image = [target copyImage];
	[CATransaction begin];
	CATransaction.disableActions = YES;
	self.layer.contentsScale = scale;
	self.layer.opaque = !_allowsTransparency;
	self.layer.contents = (__bridge id)image;
	[CATransaction commit];
	CGImageRelease(image);
}

static NSUInteger count(SKNode *n)
{
	NSUInteger all = 1;
	for (SKNode *child in n.children) all += count(child);
	return all;
}

- (void)_drawCountsIn:(_SKPixels *)target scale:(double)scale
{
	NSMutableArray *parts = [NSMutableArray array];
	if (_showsNodeCount) [parts addObject:[NSString stringWithFormat:@"nodes:%lu", (unsigned long)count(_scene) - 1]];
	if (_showsFPS) [parts addObject:[NSString stringWithFormat:@"%d.0 fps", _fps]];
	SKLabelNode *label = [SKLabelNode labelNodeWithText:[parts componentsJoinedByString:@"  "]];
	label.fontName = @"Helvetica";
	label.fontSize = 12;
	label.horizontalAlignmentMode = SKLabelHorizontalAlignmentModeRight;
	label.position = CGPointMake(self.bounds.size.width - 6, 6);
	SKDrawing *drawing = [[SKDrawing alloc] init];
	drawing->scale = scale;
	[drawing addNode:label transform:CGAffineTransformIdentity alpha:1 z:0];
	[drawing renderInto:target transform:CGAffineTransformMake(scale, 0, 0, -scale, 0, target->height)];
}

/* --- pictures of nodes --- */

- (SKTexture *)textureFromNode:(SKNode *)node { return [self textureFromNode:node crop:[node isKindOfClass:SKScene.class] ? CGRectMake(0, 0, ((SKScene *)node).size.width, ((SKScene *)node).size.height) : [node calculateAccumulatedFrame]]; }

- (SKTexture *)textureFromNode:(SKNode *)node crop:(CGRect)crop
{
	if (node == nil || CGRectIsEmpty(crop)) return nil;
	double scale = [self _scale];
	int w = (int)ceil(crop.size.width - 1e-3), h = (int)ceil(crop.size.height - 1e-3); /* (turned sizes are a little off) */
	_SKPixels *target = [_SKPixels pixelsWithWidth:(int)(w * scale) height:(int)(h * scale)];
	if (target == nil) return nil;
	if ([node isKindOfClass:SKScene.class]) {
		SKScene *scene = (SKScene *)node;
		_SKPixels *whole = [_SKPixels pixelsWithWidth:(int)ceil(scene.size.width * scale) height:(int)ceil(scene.size.height * scale)];
		if (whole == nil) return nil;
		[scene _renderInto:whole size:scene.size scale:scale transparent:YES];
		int ox = (int)(crop.origin.x * scale), oy = whole->height - (int)(crop.origin.y * scale) - target->height;
		for (int y = 0; y < target->height; y++)
			for (int x = 0; x < target->width; x++)
				if (x + ox >= 0 && x + ox < whole->width && y + oy >= 0 && y + oy < whole->height)
					memcpy(target->data + ((size_t)y * target->width + x) * 4, whole->data + ((size_t)(y + oy) * whole->width + x + ox) * 4, 4);
	} else {
		SKDrawing *drawing = [[SKDrawing alloc] init];
		drawing->scale = scale;
		[drawing addNode:node transform:CGAffineTransformIdentity alpha:1 z:0];
		[drawing renderInto:target transform:CGAffineTransformMake(scale, 0, 0, -scale, -crop.origin.x * scale, target->height + crop.origin.y * scale)];
	}
	SKTexture *t = [[SKTexture alloc] _initWithPixels:target size:crop.size];
	t->_isData = YES;
	return t;
}

- (CGPoint)convertPoint:(CGPoint)p toScene:(SKScene *)scene { return CGPointApplyAffineTransform(p, CGAffineTransformInvert([scene _transformToSize:self.bounds.size])); }
- (CGPoint)convertPoint:(CGPoint)p fromScene:(SKScene *)scene { return CGPointApplyAffineTransform(p, [scene _transformToSize:self.bounds.size]); }

/* --- events: to the node on top, or the nearest above it in the tree that takes them --- */

- (NSResponder *)_nodeFor:(NSEvent *)event
{
	SKScene *scene = _scene;
	if (scene == nil || _transition) return nil;
	CGPoint p = [self convertPoint:[self convertPoint:event.locationInWindow fromView:nil] toScene:scene];
	for (SKNode *n = [scene nodeAtPoint:p]; n; n = n.parent)
		if (n.userInteractionEnabled) return n;
	return nil;
}

- (void)mouseDown:(NSEvent *)e { [_pressed[0] = [self _nodeFor:e] mouseDown:e]; }
- (void)mouseDragged:(NSEvent *)e { [_pressed[0] mouseDragged:e]; }
- (void)mouseUp:(NSEvent *)e { NSResponder *n = _pressed[0]; _pressed[0] = nil; [n mouseUp:e]; }
- (void)rightMouseDown:(NSEvent *)e { [_pressed[1] = [self _nodeFor:e] rightMouseDown:e]; }
- (void)rightMouseDragged:(NSEvent *)e { [_pressed[1] rightMouseDragged:e]; }
- (void)rightMouseUp:(NSEvent *)e { NSResponder *n = _pressed[1]; _pressed[1] = nil; [n rightMouseUp:e]; }
- (void)otherMouseDown:(NSEvent *)e { [_pressed[2] = [self _nodeFor:e] otherMouseDown:e]; }
- (void)otherMouseDragged:(NSEvent *)e { [_pressed[2] otherMouseDragged:e]; }
- (void)otherMouseUp:(NSEvent *)e { NSResponder *n = _pressed[2]; _pressed[2] = nil; [n otherMouseUp:e]; }
- (void)mouseMoved:(NSEvent *)e { [[self _nodeFor:e] mouseMoved:e]; }
- (void)scrollWheel:(NSEvent *)e { [[self _nodeFor:e] scrollWheel:e]; }
- (void)keyDown:(NSEvent *)e { if (_scene) [_scene keyDown:e]; else [super keyDown:e]; }
- (void)keyUp:(NSEvent *)e { if (_scene) [_scene keyUp:e]; else [super keyUp:e]; }
- (void)flagsChanged:(NSEvent *)e { if (_scene) [_scene flagsChanged:e]; else [super flagsChanged:e]; }
@end

/* Steps a scene without a view. Drawing it into a Metal pass comes with the Metal backend. */
@implementation SKRenderer {
	SKScene *_scene;
}
@dynamic showsPhysics, showsFields;
@synthesize ignoresSiblingOrder = _ignoresSiblingOrder, shouldCullNonVisibleNodes = _shouldCullNonVisibleNodes, showsDrawCount = _showsDrawCount, showsNodeCount = _showsNodeCount, showsQuadCount = _showsQuadCount;

+ (SKRenderer *)rendererWithDevice:(id<MTLDevice>)device
{
	SKRenderer *r = [[self alloc] init];
	r->_shouldCullNonVisibleNodes = YES;
	return r;
}

- (SKScene *)scene { return _scene; }
- (void)setScene:(SKScene *)scene
{
	if (scene != _scene && scene) scene->_resetsTime = YES;
	_scene = scene;
}
- (void)updateAtTime:(NSTimeInterval)time { [_scene _updateAt:time > 0 ? time : SKNow()]; }
@end
