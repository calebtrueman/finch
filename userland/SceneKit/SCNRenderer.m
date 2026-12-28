/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* SceneKit: the renderer. So far its clock: what a frame does before anything is drawn. */
#import "SCN_Finch.h"
#import <Metal/Metal.h>

@implementation SCNRenderer { id<MTLDevice> _device; }
@synthesize scene = _scene, delegate = _delegate, sceneTime = _sceneTime, playing = _playing, loops = _loops, pointOfView = _pointOfView, audioListener = _audioListener, _finchEnvironment = _finchEnvironment, _finchPlaying = _finchPlaying;

+ (instancetype)rendererWithDevice:(id<MTLDevice>)device options:(NSDictionary *)options
{
    SCNRenderer *r = [[self alloc] init];
    r->_device = device;
    return r;
}
- (void)dealloc { [self _finchSilence]; }
- (id<MTLDevice>)device { return _device; }
- (void)updateAtTime:(CFTimeInterval)time
{
    SCNScene *scene = _scene;
    id<SCNSceneRendererDelegate> delegate = _delegate;
    if ([delegate respondsToSelector:@selector(renderer:updateAtTime:)]) [delegate renderer:self updateAtTime:time];
    FSCNLock();
    int quiet = FSCNQuiet(FSCNDepth());
    if (!scene.paused) [scene.rootNode _finchUpdate:time paused:NO];        /* the time of a pause counts afterwards, unlike a node's */
    FSCNCommitNow();
    FSCNFrameUpdate *update = [FSCNFrameUpdate new];
    update->time = time;
    update->sceneTime = _sceneTime;
    [scene _finchCollect:update];
    [update collect:scene.rootNode paused:NO];
    [update run];
    if (update->constrained.count) {
        [update->constrained sortUsingDescriptors:@[ [NSSortDescriptor sortDescriptorWithKey:@"_finchTurn" ascending:YES] ]];
        FSCNSolve(update->constrained, _pointOfView ?: FSCNFirstCamera(scene.rootNode), time);
    }
    if (update->sounding.count || _finchPlaying || _finchEnvironment) [self _finchSound:update->sounding eye:_audioListener ?: _pointOfView ?: FSCNFirstCamera(scene.rootNode)];
    FSCNQuiet(quiet);
    FSCNCommitNow();        /* what blocks and finished animations changed */
    FSCNUnlock();
    if ([delegate respondsToSelector:@selector(renderer:didApplyAnimationsAtTime:)]) [delegate renderer:self didApplyAnimationsAtTime:time];
}
@end
