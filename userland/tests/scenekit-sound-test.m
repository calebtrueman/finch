/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* finch-scenekit-sound-test: SceneKit's sounds, against Apple's and Finch's (tools/host-tests.sh). The engine renders offline: nothing is heard. */
#include "scenekit-print.h"
#import <AVFAudio/AVFAudio.h>
#import <Metal/Metal.h>

/* A file that holds one value for so long. */
static NSURL *constant(double seconds, int channels)
{
	NSURL *url = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"finch-scenekit-sound-%d-%g-%d.wav", getpid(), seconds, channels]]];
	@autoreleasepool {	/* (it's written out with its end) */
	AVAudioFormat *f = [[AVAudioFormat alloc] initStandardFormatWithSampleRate:44100 channels:channels]; AVAudioFile *file = [[AVAudioFile alloc] initForWriting:url settings:f.settings error:NULL];
	AVAudioPCMBuffer *b = [[AVAudioPCMBuffer alloc] initWithPCMFormat:f frameCapacity:seconds * 44100]; b.frameLength = b.frameCapacity;
	for (int c = 0; c < channels; c++) for (AVAudioFrameCount i = 0; i < b.frameLength; i++) b.floatChannelData[c][i] = c ? .25 : .5;
	[file writeFromBuffer:b error:NULL];
	}
	return url;
}
static void about(const char *name, SCNAudioSource *s) { printf("%s: positional %d volume %g rate %g reverb %g loops %d streams %d\n", name, s.positional, s.volume, s.rate, s.reverbBlend, s.loops, s.shouldStream); }

static SCNRenderer *renderer; static AVAudioEngine *engine; static double now;
/* A frame, and what is heard after it. */
static void frame(BOOL shown)
{
	[SCNTransaction flush]; [renderer updateAtTime:now += .1]; [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.03]];
	AVAudioPCMBuffer *b = [[AVAudioPCMBuffer alloc] initWithPCMFormat:engine.manualRenderingFormat frameCapacity:4096]; [engine renderOffline:4096 toBuffer:b error:NULL];
	if (shown) printf(" %.2f/%.2f", fabs(b.floatChannelData[0][3000]), fabs(b.floatChannelData[1][3000]));
}
static void heard(const char *name, SCNNode *n, int frames) { printf("%s:", name); for (int i = 0; i < frames; i++) frame(YES); puts(""); }

int main(void)
{
	setvbuf(stdout, NULL, _IOLBF, 0);
	@autoreleasepool {
		NSURL *mono = constant(1, 1), *stereo = constant(1, 2), *brief = constant(.25, 1);
		SCNAudioSource *s = [[SCNAudioSource alloc] initWithURL:brief]; about("new", s); showArchive(s);
		printf("lasts %g and %g\n", [SCNAction playAudioSource:s waitForCompletion:YES].duration, [SCNAction playAudioSource:s waitForCompletion:NO].duration);
		s.rate = 2; printf("faster %g\n", [SCNAction playAudioSource:s waitForCompletion:YES].duration); s.positional = NO; s.volume = .5; s.reverbBlend = .25; s.loops = YES; s.shouldStream = YES; about("set", s); about("a copy", [s copy]); showArchive(s); about("again", again(s));
		printf("for ever %d\n", [SCNAction playAudioSource:s waitForCompletion:YES].duration == DBL_MAX);
		printf("no file %d, no name %d, the same %d\n", [[SCNAudioSource alloc] initWithURL:[NSURL fileURLWithPath:@"/nonexistent.wav"]] != nil, [[SCNAudioSource alloc] initWithFileNamed:@"nothing.wav"] != nil, [SCNAudioSource audioSourceNamed:@"nothing"] == [SCNAudioSource audioSourceNamed:@"nothing"]);
		showArchive([[SCNAudioSource alloc] initWithFileNamed:@"nothing.wav"]);
		SCNAction *a = [SCNAction playAudioSource:s waitForCompletion:YES]; showArchive(a); printf("reversed %d\n", a.reversedAction.duration == DBL_MAX);

		SCNAudioPlayer *p = [SCNAudioPlayer audioPlayerWithSource:s]; AVAudioPlayerNode *node = (AVAudioPlayerNode *)p.audioNode;
		printf("%s, its source %d, volume %g rate %g reverb %g\n", node.className.UTF8String, p.audioSource == s, node.volume, node.rate, node.reverbBlend);
		AVAudioPlayerNode *own = [AVAudioPlayerNode new]; p = [SCNAudioPlayer audioPlayerWithAVAudioNode:own]; printf("own %d, no source %d\n", p.audioNode == own, p.audioSource == nil);
		SCNNode *n = [SCNNode node]; printf("players %d", n.audioPlayers != nil); [n addAudioPlayer:p]; printf(" %lu", (unsigned long)n.audioPlayers.count); [SCNTransaction flush]; printf(" %lu, a clone's %lu", (unsigned long)n.audioPlayers.count, (unsigned long)[n clone].audioPlayers.count); [n removeAudioPlayer:p]; printf(" %lu", (unsigned long)n.audioPlayers.count); [SCNTransaction flush]; printf(" %lu\n", (unsigned long)n.audioPlayers.count);

		SCNScene *scene = [SCNScene scene]; SCNNode *eye = [SCNNode node]; eye.camera = [SCNCamera camera]; [scene.rootNode addChildNode:eye]; [scene.rootNode addChildNode:n];
		renderer = [SCNRenderer rendererWithDevice:MTLCreateSystemDefaultDevice() options:nil]; renderer.scene = scene; renderer.pointOfView = eye; engine = renderer.audioEngine; SCNRenderer *other = [SCNRenderer rendererWithDevice:MTLCreateSystemDefaultDevice() options:nil];
		printf("one engine %d, two environments %d, listener %d\n", other.audioEngine == engine, other.audioEnvironmentNode != renderer.audioEnvironmentNode, renderer.audioListener != nil);
		[engine stop]; NSError *error = nil; if (![engine enableManualRenderingMode:AVAudioEngineManualRenderingModeOffline format:[[AVAudioFormat alloc] initStandardFormatWithSampleRate:44100 channels:2] maximumFrameCount:4096 error:&error] || ![engine startAndReturnError:&error]) { puts(error.description.UTF8String); return 1; }

		frame(NO);
		SCNAudioSource *(^plays)(NSURL *, BOOL) = ^(NSURL *url, BOOL positional) { SCNAudioSource *q = [[SCNAudioSource alloc] initWithURL:url]; q.positional = positional; [q load]; return q; };
		void (^play)(const char *, SCNAudioSource *) = ^(const char *name, SCNAudioSource *q) { __block int begun = 0; SCNAudioPlayer *p = [SCNAudioPlayer audioPlayerWithSource:q]; p.willStartPlayback = ^{ begun++; }; [n addAudioPlayer:p]; heard(name, n, 4); printf("  began %d, players %lu\n", begun, (unsigned long)n.audioPlayers.count); };
		void (^quiet)(const char *) = ^(const char *name) { [n removeAllAudioPlayers]; heard(name, n, 2); };
		/* (the first one of all stays silent on macOS) */
		[n addAudioPlayer:[SCNAudioPlayer audioPlayerWithSource:plays(mono, NO)]]; frame(NO); [n removeAllAudioPlayers]; frame(NO);
		n.position = SCNVector3Make(2, 0, 0); play("everywhere", plays(mono, NO)); quiet("removed"); play("stereo", plays(stereo, NO)); quiet("removed");
		play("to the right", plays(mono, YES)); AVAudioPlayerNode *at = (AVAudioPlayerNode *)n.audioPlayers[0].audioNode; printf("at %g %g %g\n", at.position.x, at.position.y, at.position.z); n.position = SCNVector3Make(-4, 0, 0); frame(NO); heard("to the left", n, 2); eye.eulerAngles = SCNVector3Make(0, M_PI, 0); frame(NO); heard("the eye turned", n, 2);
		SCNNode *ear = [SCNNode node]; ear.position = SCNVector3Make(-4, 0, 1); [scene.rootNode addChildNode:ear]; renderer.audioListener = ear; frame(NO); heard("an ear", n, 2); AVAudio3DPoint l = renderer.audioEnvironmentNode.listenerPosition; printf("listens at %g %g %g\n", l.x, l.y, l.z); renderer.audioListener = nil; eye.eulerAngles = SCNVector3Zero; quiet("removed");
		play("stereo and a place", plays(stereo, YES)); [n removeFromParentNode]; heard("gone", n, 2); printf("players %lu\n", (unsigned long)n.audioPlayers.count); [scene.rootNode addChildNode:n]; quiet("back");
		s = plays(mono, NO); s.volume = .5; play("half as loud", s); s.volume = 1; heard("too late", n, 1); quiet("removed"); s = plays(brief, NO); s.loops = YES; play("again and again", s); heard("still", n, 3); quiet("removed");
		__block int done = 0; [n runAction:[SCNAction sequence:@[ [SCNAction playAudioSource:plays(mono, NO) waitForCompletion:YES], [SCNAction fadeOutWithDuration:0] ]] completionHandler:^{ done++; }]; heard("an action", n, 4); printf("done %d\n", done); now += 1; heard("and its end", n, 2); printf("done %d players %lu\n", done, (unsigned long)n.audioPlayers.count);
		[n runAction:[SCNAction playAudioSource:plays(mono, NO) waitForCompletion:NO] completionHandler:^{ done++; }]; heard("without waiting", n, 3); printf("done %d\n", done); quiet("removed");
		for (NSURL *u in @[ mono, stereo, brief ]) [NSFileManager.defaultManager removeItemAtURL:u error:NULL];
	}
	return 0;
}
