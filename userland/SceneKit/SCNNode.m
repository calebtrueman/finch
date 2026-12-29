/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* SceneKit: nodes, their transforms and their hierarchy. */
#import "SCN_Finch.h"

NSString *const SCNModelTransform = @"kModelTransform";
NSString *const SCNViewTransform = @"kViewTransform";
NSString *const SCNProjectionTransform = @"kProjectionTransform";
NSString *const SCNNormalTransform = @"kNormalTransform";
NSString *const SCNModelViewTransform = @"kModelViewTransform";
NSString *const SCNModelViewProjectionTransform = @"kModelViewProjectionTransform";

/* What a presentation node has of its own. */
typedef struct {
    FSCNTransform transform;
    simd_float4x4 pivot;
    float opacity;
    BOOL hidden, hasPivot;
} FSCNNodeState;

static const FSCNNodeState FSCNNodeStateNew = {
    .transform = { .scale = { 1, 1, 1 }, .rotation = { 0, 0, 0, 1 }, .kind = FSCNQuaternion },
    .pivot = { { { 1, 0, 0, 0 }, { 0, 1, 0, 0 }, { 0, 0, 1, 0 }, { 0, 0, 0, 1 } } },
    .opacity = 1,
};

/* Parts of a node's state. */
enum { FSCNPositionPart = 1, FSCNScalePart = 2, FSCNRotationPart = 4, FSCNTransformParts = 7, FSCNOtherParts = 8, FSCNMatrixPart = 16 };

@implementation SCNNode {
    FSCNNodeState _own, _committed, _shown;     /* the app's, what the last transaction left, and that with what moves */
    BOOL _moved;                                /* the last two differ */
    int _changed;                               /* the parts of _own that the next commit is about */
    int _driven;                                /* the parts that an animation moves in this frame */
    FSCNTransform _free;                        /* where it is without the constraints that start again with each frame */
    BOOL _hasFree, _hiddenAbove;
    uint64_t _finchTurn;
    FSCNAnimations *_animations;
    NSMutableArray<SCNNode *> *_children;
    __weak SCNNode *_parent;
    SCNNode *_presentation;             /* a node's, made when it is asked for */
    __weak SCNNode *_model;             /* a presentation node's */
    BOOL _isPresentation;
    NSMutableDictionary<NSString *, id> *_attributes;
    BOOL _hasBox;
    SCNVector3 _boxMin, _boxMax;
    BOOL _depthPrePass;
    SCNNodeFocusBehavior _focusBehavior;
    NSArray<SCNConstraint *> *_constraints;
    FSCNActions *_actions;
    NSMutableArray<SCNAudioPlayer *> *_players;
    NSArray<SCNAudioPlayer *> *_audioPlayers;           /* what the last transaction left of them */
}
@synthesize name = _name, light = _light, camera = _camera, geometry = _geometry, skinner = _skinner, morpher = _morpher;
@synthesize renderingOrder = _renderingOrder, castsShadow = _castsShadow, movabilityHint = _movabilityHint;
@synthesize physicsBody = _physicsBody, physicsField = _physicsField, filters = _filters, paused = _paused;
@synthesize rendererDelegate = _rendererDelegate, categoryBitMask = _categoryBitMask, _finchTurn = _finchTurn;

+ (instancetype)node { return [[self alloc] init]; }
+ (SCNNode *)nodeWithGeometry:(SCNGeometry *)geometry
{
    SCNNode *n = [[self alloc] init];
    n.geometry = geometry;
    return n;
}

- (instancetype)init
{
    if ((self = [super init])) {
        _own = _committed = _shown = FSCNNodeStateNew;
        _children = [NSMutableArray new];
        _castsShadow = YES;
        _categoryBitMask = 1;
    }
    return self;
}

/* The node that has the parts that are the same in both. */
#define MODEL() (_isPresentation ? (_model ?: self) : self)

#pragma mark - Actions

- (void)_finchRun:(SCNAction *)action key:(NSString *)key completion:(void (^)(void))block
{
    if (_isPresentation) return;
    if (!_actions) _actions = [FSCNActions new];
    [_actions run:action key:key completion:block];
}
- (void)runAction:(SCNAction *)action { [self _finchRun:action key:nil completion:nil]; }
- (void)runAction:(SCNAction *)action completionHandler:(void (^)(void))block { [self _finchRun:action key:nil completion:block]; }
- (void)runAction:(SCNAction *)action forKey:(NSString *)key { [self _finchRun:action key:key completion:nil]; }
- (void)runAction:(SCNAction *)action forKey:(NSString *)key completionHandler:(void (^)(void))block { [self _finchRun:action key:key completion:block]; }
- (BOOL)hasActions { return MODEL()->_actions.count > 0; }
- (SCNAction *)actionForKey:(NSString *)key { return [MODEL()->_actions actionForKey:key]; }
- (void)removeActionForKey:(NSString *)key { if (key) [_actions removeKey:key]; }
- (void)removeAllActions { [_actions removeKey:nil]; }
- (NSArray<NSString *> *)actionKeys { return MODEL()->_actions.keys ?: @[]; }

- (void)_finchUpdate:(double)time paused:(BOOL)paused
{
    paused |= _paused;
    [_actions updateNode:self time:time paused:paused];
    for (SCNNode *child in [_children copy]) [child _finchUpdate:time paused:paused];
}

#pragma mark - Animations

- (FSCNAnimations *)_finchAnimations:(BOOL)create
{
    if (_isPresentation) return [_model _finchAnimations:create];
    if (!_animations && create) _animations = [FSCNAnimations new];
    return _animations;
}
FSCN_ANIMATABLE_METHODS
/* A node to write the values into: only what a presentation node has of its own is taken from it. */
- (id)_finchShownCopy
{
    SCNNode *n = [[SCNNode alloc] init];
    n->_own = _committed;
    n->_attributes = [_attributes mutableCopy];
    return n;
}
- (void)_finchCollect:(FSCNFrameUpdate *)update paused:(BOOL)paused
{
    paused |= _paused;
    BOOL acts = NO;
    for (SCNConstraint *each in _constraints) acts |= FSCNActs(each);
    if (acts && _hasFree) {
        _committed.transform = _free;
        _hasFree = NO;
        _moved = YES;
    }
    if (_moved) _shown = _committed;
    _moved = NO;
    _driven = 0;
    if (_audioPlayers.count) [update->sounding addObject:self];
    if (acts && !_hiddenAbove && !_committed.hidden) [update->constrained addObject:self];
    for (id part in @[ _light ?: (id)NSNull.null, _camera ?: (id)NSNull.null, _geometry ?: (id)NSNull.null, _morpher ?: (id)NSNull.null ])
        if (part != NSNull.null) [update collect:part paused:paused];
    for (SCNConstraint *each in _constraints) [update collect:each paused:paused];
    if (paused) [update add:self paused:YES];     /* (before anyone says it goes on) */
    for (SCNNode *child in [_children copy]) {
        child->_hiddenAbove = _hiddenAbove || _committed.hidden;
        [update collect:child paused:paused];
    }
}
- (void)_finchCompose
{
    SCNNode *work = _animations->shown;
    _animations->shown = nil;
    if (!work) return;
    _shown = work->_own;
    _moved = YES;
    const FSCNTransform *is = &_shown.transform, *was = &_committed.transform;
    if (!simd_equal(is->position, was->position)) _driven |= FSCNPositionPart;
    if (!simd_equal(is->scale, was->scale)) _driven |= FSCNScalePart;
    if (is->kind != was->kind || !simd_equal(is->rotation, was->rotation)) _driven |= FSCNRotationPart;
}
static void Take(FSCNTransform *to, const FSCNTransform *from, int parts)
{
    if (parts & FSCNPositionPart) to->position = from->position;
    if (parts & FSCNScalePart) to->scale = from->scale;
    if (parts & FSCNRotationPart) {
        to->rotation = from->rotation;
        to->kind = from->kind;
    }
    to->hasMatrix = (parts & FSCNMatrixPart) && from->hasMatrix;
    to->matrix = from->matrix;
}
- (FSCNTransform)_finchShownTransform { return _shown.transform; }
- (void)_finchShow:(FSCNTransform)t keep:(BOOL)keep
{
    if (keep) _hasFree = NO;
    else if (!_hasFree) {
        _free = _committed.transform;
        _hasFree = YES;
    }
    _shown.transform = t;
    Take(&_committed.transform, &t, FSCNTransformParts & ~_driven);     /* an animation goes on by itself */
    _moved = YES;
}

#pragma mark - What is shown

- (void)_finchCommit
{
    /* only what was changed, for a constraint may have moved the rest */
    if (_changed & FSCNTransformParts) {
        Take(&_committed.transform, &_own.transform, _changed);
        if (_hasFree) Take(&_free, &_own.transform, _changed);
    }
    if (_changed & FSCNOtherParts) {
        _committed.pivot = _own.pivot;
        _committed.hasPivot = _own.hasPivot;
        _committed.opacity = _own.opacity;
        _committed.hidden = _own.hidden;
    }
    _changed = 0;
    if (_players) _audioPlayers = [_players copy];
    if (!_moved && !_animations.changing) _shown = _committed;  /* else with the next frame */
}

/* A node that shows another: what is set on it stays without effect, as on macOS. */
- (SCNNode *)presentationNode
{
    if (_isPresentation) return self;
    FSCNLock();
    if (!_presentation) {
        _presentation = [[SCNNode alloc] init];
        _presentation->_isPresentation = YES;
        _presentation->_model = self;
    }
    SCNNode *p = _presentation;
    FSCNUnlock();
    return p;
}

static FSCNNodeState State(SCNNode *n)
{
    if (!n->_isPresentation) return n->_own;
    SCNNode *model = n->_model;
    if (!model) return n->_own;
    FSCNLock();
    FSCNNodeState s = model->_shown;
    FSCNUnlock();
    return s;
}

/* Ends the setter for a presentation node, and has the change shown with the transaction for others. */
#define CHANGE() do { if (_isPresentation) return; FSCNTouch(self); } while (0)

#define CHANGES(key, part) do { CHANGE(); FSCNWillChange(self, key); _changed |= part; } while (0)

#define PART(type, getter, setter, ivar) \
    - (type)getter { return MODEL()->ivar; } \
    - (void)setter:(type)value { CHANGE(); ivar = value; }
/* The same for what can be animated itself: a presentation node has what shows of it. */
#define MOVING(type, getter, setter, ivar) \
    - (type)getter { return !_isPresentation ? ivar : _model->ivar ? FSCNPresented(_model->ivar) : nil; } \
    - (void)setter:(type)value { CHANGE(); ivar = value; }

MOVING(SCNLight *, light, setLight, _light)
MOVING(SCNCamera *, camera, setCamera, _camera)
MOVING(SCNGeometry *, geometry, setGeometry, _geometry)
MOVING(SCNMorpher *, morpher, setMorpher, _morpher)
PART(SCNSkinner *, skinner, setSkinner, _skinner)
PART(NSInteger, renderingOrder, setRenderingOrder, _renderingOrder)
PART(BOOL, castsShadow, setCastsShadow, _castsShadow)
PART(SCNMovabilityHint, movabilityHint, setMovabilityHint, _movabilityHint)
PART(SCNPhysicsBody *, physicsBody, setPhysicsBody, _physicsBody)
PART(SCNPhysicsField *, physicsField, setPhysicsField, _physicsField)
PART(BOOL, isPaused, setPaused, _paused)
PART(id<SCNNodeRendererDelegate>, rendererDelegate, setRendererDelegate, _rendererDelegate)
PART(NSUInteger, categoryBitMask, setCategoryBitMask, _categoryBitMask)
PART(SCNNodeFocusBehavior, focusBehavior, setFocusBehavior, _focusBehavior)

- (NSString *)name { return MODEL()->_name; }
- (void)setName:(NSString *)name { CHANGE(); _name = [name copy]; }
- (NSArray<CIFilter *> *)filters { return MODEL()->_filters; }
- (void)setFilters:(NSArray<CIFilter *> *)filters { CHANGE(); _filters = [filters copy]; }
- (NSArray<SCNConstraint *> *)constraints { return MODEL()->_constraints; }
- (void)setConstraints:(NSArray<SCNConstraint *> *)constraints { CHANGE(); static _Atomic uint64_t turns; _finchTurn = ++turns; _constraints = [constraints copy]; }

- (BOOL)isHidden { return State(self).hidden; }
- (void)setHidden:(BOOL)hidden { CHANGES(@"hidden", FSCNOtherParts); _own.hidden = hidden; }
- (CGFloat)opacity { return State(self).opacity; }
- (void)setOpacity:(CGFloat)opacity { CHANGES(@"opacity", FSCNOtherParts); _own.opacity = (float)fmin(fmax(opacity, 0), 1); }

#pragma mark - The transform

- (simd_float4x4)simdTransform
{
    FSCNNodeState s = State(self);
    return FSCNTransformMatrix(&s.transform);
}
- (void)setSimdTransform:(simd_float4x4)m { if (!_isPresentation && simd_equal(m, self.simdTransform)) return; CHANGES(@"transform", FSCNTransformParts | FSCNMatrixPart); FSCNTransformSetMatrix(&_own.transform, m); }
- (SCNMatrix4)transform { return SCNMatrix4FromMat4(self.simdTransform); }
- (void)setTransform:(SCNMatrix4)m { self.simdTransform = SCNMatrix4ToMat4(m); }

- (simd_float3)simdPosition { return State(self).transform.position; }
- (void)setSimdPosition:(simd_float3)p { if (!_isPresentation && simd_equal(p, _own.transform.position)) return; CHANGES(@"position", FSCNPositionPart); _own.transform.position = p; _own.transform.hasMatrix = NO; }
- (SCNVector3)position { return V3(self.simdPosition); }
- (void)setPosition:(SCNVector3)p { self.simdPosition = F3(p); }

- (simd_float3)simdScale { return State(self).transform.scale; }
- (void)setSimdScale:(simd_float3)s { if (!_isPresentation && simd_equal(s, _own.transform.scale)) return; CHANGES(@"scale", FSCNScalePart); _own.transform.scale = s; _own.transform.hasMatrix = NO; }
- (SCNVector3)scale { return V3(self.simdScale); }
- (void)setScale:(SCNVector3)s { self.simdScale = F3(s); }

- (void)_finchSetRotation:(simd_float4)r kind:(FSCNRotationKind)kind
{
    if (_isPresentation) return;
    const FSCNTransform *t = &_own.transform;
    simd_float4 is = kind == FSCNEuler ? simd_make_float4(FSCNTransformEuler(t), 0) : kind == FSCNAxisAngle ? FSCNTransformAxisAngle(t) : FSCNTransformQuaternion(t);
    if (!simd_equal(is, r)) CHANGES((@[ @"orientation", @"eulerAngles", @"rotation" ][kind]), FSCNRotationPart);
    _own.transform.rotation = r;
    _own.transform.kind = kind;
    _own.transform.hasMatrix = NO;
}
- (simd_float4)simdRotation
{
    FSCNNodeState s = State(self);
    return FSCNTransformAxisAngle(&s.transform);
}
- (void)setSimdRotation:(simd_float4)r { [self _finchSetRotation:r kind:FSCNAxisAngle]; }
- (SCNVector4)rotation { return V4(self.simdRotation); }
- (void)setRotation:(SCNVector4)r { self.simdRotation = F4(r); }
- (simd_quatf)simdOrientation
{
    FSCNNodeState s = State(self);
    return simd_quaternion(FSCNTransformQuaternion(&s.transform));
}
- (void)setSimdOrientation:(simd_quatf)q { [self _finchSetRotation:q.vector kind:FSCNQuaternion]; }
- (SCNQuaternion)orientation { return V4(self.simdOrientation.vector); }
- (void)setOrientation:(SCNQuaternion)q { self.simdOrientation = simd_quaternion(F4(q)); }
- (simd_float3)simdEulerAngles
{
    FSCNNodeState s = State(self);
    return FSCNTransformEuler(&s.transform);
}
- (void)setSimdEulerAngles:(simd_float3)e { [self _finchSetRotation:simd_make_float4(e, 0) kind:FSCNEuler]; }
- (SCNVector3)eulerAngles { return V3(self.simdEulerAngles); }
- (void)setEulerAngles:(SCNVector3)e { self.simdEulerAngles = F3(e); }

- (simd_float4x4)simdPivot { return State(self).pivot; }
- (void)setSimdPivot:(simd_float4x4)m
{
    CHANGES(@"pivot", FSCNOtherParts);
    _own.pivot = m;
    _own.hasPivot = !simd_equal(m, matrix_identity_float4x4);
}
- (SCNMatrix4)pivot { return SCNMatrix4FromMat4(self.simdPivot); }
- (void)setPivot:(SCNMatrix4)m { self.simdPivot = SCNMatrix4ToMat4(m); }

- (simd_float4x4)_finchLocal
{
    FSCNNodeState s = State(self);
    simd_float4x4 m = FSCNTransformMatrix(&s.transform);
    return s.hasPivot ? simd_mul(simd_inverse(s.pivot), m) : m;
}

#pragma mark - In the world

- (simd_float4x4)_finchWorld
{
    simd_float4x4 m = [self _finchLocal];
    for (SCNNode *p = self.parentNode; p; p = p.parentNode) m = simd_mul([p _finchLocal], m);
    return m;
}
/* From the world into the parent's space. */
- (simd_float4x4)_finchToParent
{
    SCNNode *parent = self.parentNode;
    return parent ? simd_inverse([parent _finchWorld]) : matrix_identity_float4x4;
}
- (simd_float4x4)simdWorldTransform { return [self _finchWorld]; }
- (void)setSimdWorldTransform:(simd_float4x4)m { self.simdTransform = simd_mul([self _finchToParent], m); }
- (SCNMatrix4)worldTransform { return SCNMatrix4FromMat4([self _finchWorld]); }
- (void)setWorldTransform:(SCNMatrix4)m { self.simdWorldTransform = SCNMatrix4ToMat4(m); }
- (simd_float3)simdWorldPosition { return [self _finchWorld].columns[3].xyz; }
- (void)setSimdWorldPosition:(simd_float3)p { self.simdPosition = simd_mul([self _finchToParent], simd_make_float4(p, 1)).xyz; }
- (SCNVector3)worldPosition { return V3(self.simdWorldPosition); }
- (void)setWorldPosition:(SCNVector3)p { self.simdWorldPosition = F3(p); }
- (simd_quatf)simdWorldOrientation { return simd_quaternion(FSCNMatrixQuaternion([self _finchWorld])); }
- (void)setSimdWorldOrientation:(simd_quatf)q
{
    SCNNode *parent = self.parentNode;
    if (parent) q = simd_mul(simd_quaternion(FSCNMatrixQuaternion([self _finchToParent])), q);
    self.simdOrientation = q;
}
- (SCNQuaternion)worldOrientation { return V4(self.simdWorldOrientation.vector); }
- (void)setWorldOrientation:(SCNQuaternion)q { self.simdWorldOrientation = simd_quaternion(F4(q)); }

+ (simd_float3)simdLocalUp { return simd_make_float3(0, 1, 0); }
+ (simd_float3)simdLocalRight { return simd_make_float3(1, 0, 0); }
+ (simd_float3)simdLocalFront { return simd_make_float3(0, 0, -1); }
+ (SCNVector3)localUp { return V3(self.simdLocalUp); }
+ (SCNVector3)localRight { return V3(self.simdLocalRight); }
+ (SCNVector3)localFront { return V3(self.simdLocalFront); }
- (simd_float3)simdWorldUp { return FSCNQuaternionMatrix(self.simdWorldOrientation.vector).columns[1]; }
- (simd_float3)simdWorldRight { return FSCNQuaternionMatrix(self.simdWorldOrientation.vector).columns[0]; }
- (simd_float3)simdWorldFront { return -FSCNQuaternionMatrix(self.simdWorldOrientation.vector).columns[2]; }
- (SCNVector3)worldUp { return V3(self.simdWorldUp); }
- (SCNVector3)worldRight { return V3(self.simdWorldRight); }
- (SCNVector3)worldFront { return V3(self.simdWorldFront); }

/* From one node's space to another's; nil is the world. */
static simd_float4x4 Between(SCNNode *from, SCNNode *to)
{
    simd_float4x4 m = from ? [from _finchWorld] : matrix_identity_float4x4;
    return to ? simd_mul(simd_inverse([to _finchWorld]), m) : m;
}
- (simd_float3)simdConvertPosition:(simd_float3)p toNode:(SCNNode *)node { return simd_mul(Between(self, node), simd_make_float4(p, 1)).xyz; }
- (simd_float3)simdConvertPosition:(simd_float3)p fromNode:(SCNNode *)node { return simd_mul(Between(node, self), simd_make_float4(p, 1)).xyz; }
- (simd_float3)simdConvertVector:(simd_float3)v toNode:(SCNNode *)node { return simd_mul(Between(self, node), simd_make_float4(v, 0)).xyz; }
- (simd_float3)simdConvertVector:(simd_float3)v fromNode:(SCNNode *)node { return simd_mul(Between(node, self), simd_make_float4(v, 0)).xyz; }
- (simd_float4x4)simdConvertTransform:(simd_float4x4)m toNode:(SCNNode *)node { return simd_mul(Between(self, node), m); }
- (simd_float4x4)simdConvertTransform:(simd_float4x4)m fromNode:(SCNNode *)node { return simd_mul(Between(node, self), m); }
- (SCNVector3)convertPosition:(SCNVector3)p toNode:(SCNNode *)node { return V3([self simdConvertPosition:F3(p) toNode:node]); }
- (SCNVector3)convertPosition:(SCNVector3)p fromNode:(SCNNode *)node { return V3([self simdConvertPosition:F3(p) fromNode:node]); }
- (SCNVector3)convertVector:(SCNVector3)v toNode:(SCNNode *)node { return V3([self simdConvertVector:F3(v) toNode:node]); }
- (SCNVector3)convertVector:(SCNVector3)v fromNode:(SCNNode *)node { return V3([self simdConvertVector:F3(v) fromNode:node]); }
- (SCNMatrix4)convertTransform:(SCNMatrix4)m toNode:(SCNNode *)node { return SCNMatrix4FromMat4([self simdConvertTransform:SCNMatrix4ToMat4(m) toNode:node]); }
- (SCNMatrix4)convertTransform:(SCNMatrix4)m fromNode:(SCNNode *)node { return SCNMatrix4FromMat4([self simdConvertTransform:SCNMatrix4ToMat4(m) fromNode:node]); }

- (void)simdLookAt:(simd_float3)target { [self simdLookAt:target up:self.simdWorldUp localFront:SCNNode.simdLocalFront]; }
- (void)simdLookAt:(simd_float3)target up:(simd_float3)up localFront:(simd_float3)front
{
    simd_float3 way = target - self.simdWorldPosition;
    if (!(simd_length(way) > 0) || !(simd_length(front) > 0)) return;
    way = simd_normalize(way);
    front = simd_normalize(front);
    simd_quatf turn;
    if (simd_dot(front, way) < -0.999999f) {
        /* the other way round: half a turn about whatever is across */
        simd_float3 across = simd_cross(front, fabsf(front.y) < 0.9f ? simd_make_float3(0, 1, 0) : simd_make_float3(1, 0, 0));
        turn = simd_quaternion((float)M_PI, simd_normalize(across));
    } else turn = simd_quaternion(front, way);
    /* then about the way itself, until up is as far up as it can be */
    simd_float3 is = simd_act(turn, SCNNode.simdLocalUp), should = up - simd_dot(up, way) * way;
    is -= simd_dot(is, way) * way;
    if (simd_length(should) > 1e-5f && simd_length(is) > 1e-5f) {
        float angle = atan2f(simd_dot(simd_cross(is, should), way), simd_dot(is, should));
        turn = simd_mul(simd_quaternion(angle, way), turn);
    }
    self.simdWorldOrientation = turn;
}
- (void)lookAt:(SCNVector3)target { [self simdLookAt:F3(target)]; }
- (void)lookAt:(SCNVector3)target up:(SCNVector3)up localFront:(SCNVector3)front { [self simdLookAt:F3(target) up:F3(up) localFront:F3(front)]; }
- (void)simdLocalTranslateBy:(simd_float3)t { self.simdPosition += simd_mul(FSCNQuaternionMatrix(self.simdOrientation.vector), t); }
- (void)simdLocalRotateBy:(simd_quatf)r { self.simdOrientation = simd_mul(self.simdOrientation, r); }
- (void)simdRotateBy:(simd_quatf)r aroundTarget:(simd_float3)target
{
    simd_float3 from = self.simdWorldPosition - target;
    simd_quatf was = self.simdWorldOrientation;
    self.simdWorldPosition = target + simd_mul(FSCNQuaternionMatrix(r.vector), from);
    self.simdWorldOrientation = simd_mul(r, was);
}
- (void)localTranslateBy:(SCNVector3)t { [self simdLocalTranslateBy:F3(t)]; }
- (void)localRotateBy:(SCNQuaternion)r { [self simdLocalRotateBy:simd_quaternion(F4(r))]; }
- (void)rotateBy:(SCNQuaternion)r aroundTarget:(SCNVector3)target { [self simdRotateBy:simd_quaternion(F4(r)) aroundTarget:F3(target)]; }

#pragma mark - The hierarchy

- (SCNNode *)parentNode { return _isPresentation ? _model.parentNode.presentationNode : _parent; }
- (NSArray<SCNNode *> *)childNodes
{
    if (!_isPresentation) return [_children copy];
    NSMutableArray *shown = [NSMutableArray new];
    for (SCNNode *n in _model.childNodes) [shown addObject:n.presentationNode];
    return shown;
}

/* A node can't be put below itself, a presentation node nowhere. */
- (BOOL)_finchMayHave:(SCNNode *)child
{
    if (!child || _isPresentation || child->_isPresentation) return NO;
    for (SCNNode *n = self; n; n = n->_parent) if (n == child) return NO;
    return YES;
}
- (void)addChildNode:(SCNNode *)child
{
    if (child && child->_parent == self) return;
    [self insertChildNode:child atIndex:_children.count];
}
- (void)insertChildNode:(SCNNode *)child atIndex:(NSUInteger)index
{
    if (![self _finchMayHave:child] || child->_parent == self) return;
    if (index > _children.count)
        [NSException raise:NSRangeException format:@"*** -[%@ %@]: index %lu beyond bounds [0 .. %lu]", self.class, NSStringFromSelector(_cmd),
                                                   (unsigned long)index, (unsigned long)_children.count];
    [child removeFromParentNode];
    [_children insertObject:child atIndex:index];
    child->_parent = self;
    FSCNTouch(self);
    FSCNTouch(child);
}
- (NSArray<SCNAudioPlayer *> *)audioPlayers { return MODEL()->_audioPlayers; }
- (void)addAudioPlayer:(SCNAudioPlayer *)player
{
    CHANGE();
    if (!player) return;
    FSCNLock();
    if (!_players) _players = [NSMutableArray new];
    if (![_players containsObject:player]) [_players addObject:player];
    FSCNUnlock();
}
- (void)removeAudioPlayer:(SCNAudioPlayer *)player
{
    CHANGE();
    FSCNLock();
    if (player) [_players removeObjectIdenticalTo:player];
    FSCNUnlock();
}
- (void)removeAllAudioPlayers
{
    CHANGE();
    FSCNLock();
    [_players removeAllObjects];
    FSCNUnlock();
}
/* Who leaves a scene is no longer heard. */
- (void)_finchHush
{
    if (_players.count) [self removeAllAudioPlayers];
    for (SCNNode *child in _children) [child _finchHush];
}
- (void)removeFromParentNode
{
    SCNNode *parent = _parent;
    if (!parent) return;
    [self _finchHush];
    _parent = nil;
    FSCNTouch(parent);
    [parent->_children removeObjectIdenticalTo:self];
}
- (void)replaceChildNode:(SCNNode *)old with:(SCNNode *)child
{
    if (!old || old->_parent != self || old == child || ![self _finchMayHave:child]) return;
    [child removeFromParentNode];
    NSUInteger index = [_children indexOfObjectIdenticalTo:old];
    [old removeFromParentNode];
    [self insertChildNode:child atIndex:index];
}

/* The node's own children come before theirs. */
- (SCNNode *)childNodeWithName:(NSString *)name recursively:(BOOL)recursively
{
    if (!name) return nil;
    NSArray<SCNNode *> *children = self.childNodes;
    for (SCNNode *n in children) if ([n.name isEqualToString:name]) return n;
    if (recursively)
        for (SCNNode *n in children) {
            SCNNode *found = [n childNodeWithName:name recursively:YES];
            if (found) return found;
        }
    return nil;
}
- (SCNNode *)_finchNodeNamed:(NSString *)name
{
    return [self.name isEqualToString:name] || [self._finchIdentifier isEqualToString:name] ? self : [self childNodeWithName:name recursively:YES] ?: [self _finchIdentified:name];
}
- (SCNNode *)_finchIdentified:(NSString *)name
{
    for (SCNNode *n in self.childNodes) {
        SCNNode *found = [n._finchIdentifier isEqualToString:name] ? n : [n _finchIdentified:name];
        if (found) return found;
    }
    return nil;
}
static BOOL Visit(SCNNode *node, void (NS_NOESCAPE ^block)(SCNNode *, BOOL *))
{
    BOOL stop = NO;
    for (SCNNode *n in node.childNodes) {
        block(n, &stop);
        if (stop || Visit(n, block)) return YES;
    }
    return NO;
}
- (void)enumerateChildNodesUsingBlock:(void (NS_NOESCAPE ^)(SCNNode *, BOOL *))block { Visit(self, block); }
- (void)enumerateHierarchyUsingBlock:(void (NS_NOESCAPE ^)(SCNNode *, BOOL *))block
{
    BOOL stop = NO;
    block(self, &stop);
    if (!stop) Visit(self, block);
}
- (NSArray<SCNNode *> *)childNodesPassingTest:(BOOL (NS_NOESCAPE ^)(SCNNode *, BOOL *))test
{
    NSMutableArray *found = [NSMutableArray new];
    Visit(self, ^(SCNNode *n, BOOL *stop) { if (test(n, stop)) [found addObject:n]; });
    return found;
}

#pragma mark - Copies

- (id)copyWithZone:(NSZone *)zone
{
    SCNNode *c = [[self.class alloc] init], *from = MODEL();
    c->_own = c->_committed = c->_shown = State(self);
    c->_name = from->_name;
    c._finchIdentifier = from._finchIdentifier;
    c->_light = from->_light;
    c->_camera = from->_camera;
    c->_geometry = from->_geometry;
    c->_skinner = [from->_skinner copy];
    c->_morpher = [from->_morpher copy];
    c->_renderingOrder = from->_renderingOrder;
    c->_castsShadow = from->_castsShadow;
    c->_movabilityHint = from->_movabilityHint;
    c->_physicsBody = [from->_physicsBody copy];
    c->_physicsField = [from->_physicsField copy];
    c->_constraints = from->_constraints;
    c->_filters = from->_filters;
    c->_rendererDelegate = from->_rendererDelegate;
    c->_categoryBitMask = from->_categoryBitMask;
    c->_focusBehavior = from->_focusBehavior;
    c->_depthPrePass = from->_depthPrePass;
    c->_attributes = [from->_attributes mutableCopy];
    if (from->_animations.keys.count) [from->_animations copyTo:[c _finchAnimations:YES]];
    return c;
}
- (instancetype)clone
{
    SCNNode *c = [self copy];
    for (SCNNode *n in self.childNodes) [c addChildNode:[n clone]];
    return c;
}

- (instancetype)flattenedClone { return FSCNFlatten(self); }

#pragma mark - Bounds

static void Widen(simd_float3 *lo, simd_float3 *hi, simd_float3 p)
{
    *lo = simd_min(*lo, p);
    *hi = simd_max(*hi, p);
}
- (BOOL)getBoundingBoxMin:(SCNVector3 *)min max:(SCNVector3 *)max
{
    if (self.hidden) return NO;
    SCNNode *own = MODEL();
    if (own->_hasBox) {
        if (min) *min = own->_boxMin;
        if (max) *max = own->_boxMax;
        return YES;
    }
    simd_float3 lo = { INFINITY, INFINITY, INFINITY }, hi = -lo;
    SCNVector3 a, b;
    BOOL any = [self.geometry getBoundingBoxMin:&a max:&b];
    if (any) {
        lo = F3(a);
        hi = F3(b);
    }
    for (SCNNode *n in self.childNodes) {
        if (![n getBoundingBoxMin:&a max:&b]) continue;
        simd_float4x4 m = [n _finchLocal];
        for (int i = 0; i < 8; i++)
            Widen(&lo, &hi, simd_mul(m, simd_make_float4((float)(i & 1 ? b.x : a.x), (float)(i & 2 ? b.y : a.y), (float)(i & 4 ? b.z : a.z), 1)).xyz);
        any = YES;
    }
    if (!any) return NO;
    if (min) *min = V3(lo);
    if (max) *max = V3(hi);
    return YES;
}
- (void)setBoundingBoxMin:(SCNVector3 *)min max:(SCNVector3 *)max
{
    if (_isPresentation) return;
    _hasBox = min && max;
    if (!_hasBox) return;
    _boxMin = *min;
    _boxMax = *max;
}
/* A sphere around two: the larger, if the other is in it. */
static void Join(simd_float3 *c, float *r, simd_float3 c2, float r2)
{
    float d = simd_distance(*c, c2);
    if (d + r2 <= *r) return;
    if (d + *r <= r2) {
        *c = c2;
        *r = r2;
        return;
    }
    float radius = (*r + r2 + d) / 2;
    *c += (c2 - *c) / d * (radius - *r);
    *r = radius;
}
/* Unlike the box it counts hidden nodes, and takes the pivot off before the transform, as on macOS. */
- (BOOL)getBoundingSphereCenter:(SCNVector3 *)center radius:(CGFloat *)radius
{
    SCNVector3 c;
    CGFloat r;
    simd_float3 middle = { 0, 0, 0 };
    float size = 0;
    BOOL any = [self.geometry getBoundingSphereCenter:&c radius:&r];
    if (any) {
        middle = F3(c);
        size = (float)r;
    }
    for (SCNNode *n in self.childNodes) {
        if (![n getBoundingSphereCenter:&c radius:&r]) continue;
        simd_float4x4 m = simd_mul(n.simdTransform, simd_inverse(n.simdPivot));
        simd_float3 at = simd_mul(m, simd_make_float4(F3(c), 1)).xyz;
        float most = simd_reduce_max(simd_make_float3(simd_length(m.columns[0].xyz), simd_length(m.columns[1].xyz), simd_length(m.columns[2].xyz)));
        if (any) Join(&middle, &size, at, (float)r * most);
        else {
            middle = at;
            size = (float)r * most;
        }
        any = YES;
    }
    if (!any) return NO;
    if (center) *center = V3(middle);
    if (radius) *radius = size;
    return YES;
}

#pragma mark - Attributes of the app's

- (id)valueForUndefinedKey:(NSString *)key { return MODEL()->_attributes[key]; }
- (void)setValue:(id)value forUndefinedKey:(NSString *)key
{
    if (_isPresentation) return;
    if (!_attributes) _attributes = [NSMutableDictionary new];
    _attributes[key] = value;
}

- (NSString *)description
{
    NSMutableString *s = [NSMutableString stringWithFormat:@"<%@: %p", self.class, self];
    if (self.name.length) [s appendFormat:@" '%@'", self.name];
    SCNVector3 p = self.position, k = self.scale;
    SCNVector4 r = self.rotation;
    if (p.x || p.y || p.z) [s appendFormat:@" pos(%f %f %f)", p.x, p.y, p.z];
    if (r.w) [s appendFormat:@" rot(%f %f %f %f)", r.x, r.y, r.z, r.w];
    if (k.x != 1 || k.y != 1 || k.z != 1) [s appendFormat:@" scale(%f %f %f)", k.x, k.y, k.z];
    NSMutableArray *parts = [NSMutableArray new];
    if (self.light) [parts addObject:[NSString stringWithFormat:@"light=%@", self.light]];
    if (self.camera) [parts addObject:[NSString stringWithFormat:@"camera=%@", self.camera]];
    if (self.geometry) [parts addObject:[NSString stringWithFormat:@"geometry=%@", self.geometry]];
    if (parts.count) [s appendFormat:@" | %@", [parts componentsJoinedByString:@" "]];
    NSUInteger children = self.childNodes.count;
    if (!children) [s appendString:@" | no child>"];
    else [s appendFormat:@" | %lu child%s>", (unsigned long)children, children == 1 ? "" : "ren"];
    return s;
}

#pragma mark - Archives

+ (BOOL)supportsSecureCoding { return YES; }
- (void)encodeWithCoder:(NSCoder *)c
{
    FSCNEncodeAnimations(c, self, nil);
    FSCNNodeState s = State(self);
    simd_float3 position = s.transform.position, scale = s.transform.scale, euler = s.transform.rotation.xyz;
    simd_float4 rotation = FSCNTransformAxisAngle(&s.transform), orientation = s.transform.rotation;
    if (MODEL()->_actions.count) {
        NSMutableDictionary *actions = [NSMutableDictionary new];
        NSArray *keys = self.actionKeys;
        for (NSString *key in keys) actions[key] = [self actionForKey:key];
        [c encodeObject:keys forKey:@"action-keys"];
        [c encodeObject:actions forKey:@"actions"];
    }
    if (self.name) [c encodeObject:self.name forKey:@"name"];
    FSCNEncodeFloats(c, @"position", (const float *)&position, 3);
    FSCNEncodeFloats(c, @"rotation", (const float *)&rotation, 4);
    if (s.transform.kind == FSCNEuler) FSCNEncodeFloats(c, @"eulerAngles", (const float *)&euler, 3);
    if (s.transform.kind == FSCNQuaternion) FSCNEncodeFloats(c, @"orientation", (const float *)&orientation, 4);
    FSCNEncodeFloats(c, @"scale", (const float *)&scale, 3);
    if (s.hasPivot) FSCNEncodeFloats(c, @"pivot", (const float *)&s.pivot, 16);
    [c encodeBool:s.hidden forKey:@"hidden"];
    [c encodeFloat:s.opacity forKey:@"opacity"];
    [c encodeInteger:self.renderingOrder forKey:@"renderingOrder"];
    [c encodeBool:self.castsShadow forKey:@"castsShadow"];
    [c encodeInteger:self.movabilityHint forKey:@"movabilityHint"];
    [c encodeBool:MODEL()->_depthPrePass forKey:@"depthPrePass"];
    [c encodeBool:self.paused forKey:@"paused"];
    [c encodeInteger:(NSInteger)self.categoryBitMask forKey:@"categoryBitMask"];
    if (self.focusBehavior) [c encodeInteger:self.focusBehavior forKey:@"focusBehavior"];
    if (MODEL()->_hasBox) {
        [c encodeObject:[NSValue valueWithSCNVector3:MODEL()->_boxMin] forKey:@"fixedBoundingBoxExtrema[0]"];
        [c encodeObject:[NSValue valueWithSCNVector3:MODEL()->_boxMax] forKey:@"fixedBoundingBoxExtrema[1]"];
    }
    if (self.light) [c encodeObject:self.light forKey:@"light"];
    if (self.camera) [c encodeObject:self.camera forKey:@"camera"];
    if (self.geometry) [c encodeObject:self.geometry forKey:@"geometry"];
    if (self.skinner) [c encodeObject:self.skinner forKey:@"skinner"];
    if (self.morpher) [c encodeObject:self.morpher forKey:@"morpher"];
    if (self.physicsBody) [c encodeObject:self.physicsBody forKey:@"physicsBody"];
    if (self.physicsField) [c encodeObject:self.physicsField forKey:@"physicsField"];
    if (self.constraints) [c encodeObject:self.constraints forKey:@"constraints"];
    if (self.filters) [c encodeObject:self.filters forKey:@"filters"];
    if ([self _finchArchivesChildren]) [c encodeObject:self.childNodes forKey:@"childNodes"];
    if (MODEL()->_attributes.count) [c encodeObject:MODEL()->_attributes forKey:@"clientAttributes"];
}
- (BOOL)_finchArchivesChildren { return YES; }

- (instancetype)initWithCoder:(NSCoder *)c
{
    if (!(self = [self init])) return nil;
    FSCNTransform *t = &_own.transform;
    simd_float3 three;
    simd_float4 four;
    if (FSCNDecodeFloats(c, @"position", (float *)&three, 3)) t->position = three;
    if (FSCNDecodeFloats(c, @"scale", (float *)&three, 3)) t->scale = three;
    if (FSCNDecodeFloats(c, @"orientation", (float *)&four, 4)) {
        t->rotation = four;
        t->kind = FSCNQuaternion;
    } else if (FSCNDecodeFloats(c, @"eulerAngles", (float *)&three, 3)) {
        t->rotation = simd_make_float4(three, 0);
        t->kind = FSCNEuler;
    } else if (FSCNDecodeFloats(c, @"rotation", (float *)&four, 4)) {
        t->rotation = four;
        t->kind = FSCNAxisAngle;
    }
    simd_float4x4 pivot;
    if (FSCNDecodeFloats(c, @"pivot", (float *)&pivot, 16)) self.simdPivot = pivot;
    _name = FSCNTake(c, NSString.class, @"name");
    _own.hidden = [c decodeBoolForKey:@"hidden"];
    if ([c containsValueForKey:@"opacity"]) self.opacity = [c decodeFloatForKey:@"opacity"];
    _renderingOrder = [c decodeIntegerForKey:@"renderingOrder"];
    if ([c containsValueForKey:@"castsShadow"]) _castsShadow = [c decodeBoolForKey:@"castsShadow"];
    _movabilityHint = [c decodeIntegerForKey:@"movabilityHint"];
    _depthPrePass = [c decodeBoolForKey:@"depthPrePass"];
    _paused = [c decodeBoolForKey:@"paused"];
    if ([c containsValueForKey:@"categoryBitMask"]) _categoryBitMask = (NSUInteger)[c decodeIntegerForKey:@"categoryBitMask"];
    _focusBehavior = [c decodeIntegerForKey:@"focusBehavior"];
    NSValue *lo = FSCNTake(c, NSValue.class, @"fixedBoundingBoxExtrema[0]");
    NSValue *hi = FSCNTake(c, NSValue.class, @"fixedBoundingBoxExtrema[1]");
    if (lo && hi) {
        SCNVector3 a = lo.SCNVector3Value, b = hi.SCNVector3Value;
        [self setBoundingBoxMin:&a max:&b];
    }
    _light = FSCNTake(c, SCNLight.class, @"light");
    _camera = FSCNTake(c, SCNCamera.class, @"camera");
    _geometry = FSCNTake(c, SCNGeometry.class, @"geometry");
    _skinner = FSCNTake(c, SCNSkinner.class, @"skinner");
    _morpher = FSCNTake(c, SCNMorpher.class, @"morpher");
    /* (not there until the physics is) */
    Class body = NSClassFromString(@"SCNPhysicsBody"), field = NSClassFromString(@"SCNPhysicsField");
    if (body) _physicsBody = FSCNTake(c, body, @"physicsBody");
    if (field) _physicsField = FSCNTake(c, field, @"physicsField");
    _constraints = FSCNTakeList(c, SCNConstraint.class, @"constraints");
    _filters = FSCNTakeList(c, CIFilter.class, @"filters");
    NSArray *children = FSCNTakeList(c, SCNNode.class, @"childNodes");
    if ([children isKindOfClass:NSArray.class])
        for (SCNNode *n in children) if ([n isKindOfClass:SCNNode.class]) [self addChildNode:n];
    NSDictionary *attributes = FSCNTakeAny(c, FSCNAttributeClasses(), @"clientAttributes");
    if ([attributes isKindOfClass:NSDictionary.class]) _attributes = [attributes mutableCopy];
    NSArray *keys = FSCNTakeAny(c, FSCNAttributeClasses(), @"action-keys");
    NSDictionary *actions = FSCNTakeAny(c, [NSSet setWithObjects:NSDictionary.class, NSString.class, SCNAction.class, nil], @"actions");
    if ([keys isKindOfClass:NSArray.class] && [actions isKindOfClass:NSDictionary.class])
        for (NSString *key in keys) {
            SCNAction *action = [key isKindOfClass:NSString.class] ? actions[key] : nil;
            if ([action isKindOfClass:SCNAction.class]) [self runAction:action forKey:key];
        }
    _shown = _committed = _own;
    FSCNDecodeAnimations(c, self, nil);
    return self;
}
@end
