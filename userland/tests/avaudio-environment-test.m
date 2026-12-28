/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* finch-avaudio-environment-test: AVAudioEnvironmentNode, rendered offline (nothing is heard), against Apple's and Finch's (tools/host-tests.sh). */
#import <AVFAudio/AVFAudio.h>
#include <math.h>
#include <stdio.h>

typedef void (^Setup)(AVAudioEnvironmentNode *, AVAudioPlayerNode *);

/* How loud a tone is on both sides once everything has settled (0 Hz: a constant). */
static void heard(const char *name, double hertz, AVAudioChannelCount channels, Setup setup)
{
	@autoreleasepool {
		AVAudioEngine *e = [AVAudioEngine new]; AVAudioEnvironmentNode *v = [AVAudioEnvironmentNode new]; AVAudioPlayerNode *p = [AVAudioPlayerNode new];
		AVAudioFormat *f = [[AVAudioFormat alloc] initStandardFormatWithSampleRate:44100 channels:channels], *stereo = [[AVAudioFormat alloc] initStandardFormatWithSampleRate:44100 channels:2];
		[e attachNode:v]; [e connect:v to:e.mainMixerNode format:nil]; [e attachNode:p]; [e connect:p to:v format:f]; [e enableManualRenderingMode:AVAudioEngineManualRenderingModeOffline format:stereo maximumFrameCount:512 error:NULL];
		p.position = AVAudioMake3DPoint(0, 0, -1); setup(v, p); [e startAndReturnError:NULL];
		AVAudioPCMBuffer *b = [[AVAudioPCMBuffer alloc] initWithPCMFormat:f frameCapacity:44100], *o = [[AVAudioPCMBuffer alloc] initWithPCMFormat:stereo frameCapacity:512]; b.frameLength = 44100;
		for (AVAudioChannelCount c = 0; c < channels; c++) for (int i = 0; i < 44100; i++) b.floatChannelData[c][i] = (hertz ? sin(2 * M_PI * hertz * i / 44100) : 1) * (c ? .5 : 1);
		[p scheduleBuffer:b atTime:nil options:AVAudioPlayerNodeBufferLoops completionHandler:nil]; [p play];
		double sum[2] = { 0, 0 };
		for (int i = 0; i < 127; i++) { [e renderOffline:512 toBuffer:o error:NULL]; if (i >= 40) for (int c = 0; c < 2; c++) for (int j = 0; j < 512; j++) sum[c] += o.floatChannelData[c][j] * o.floatChannelData[c][j]; }
		printf("%s, %g Hz: %.3f %.3f\n", name, hertz, sqrt(sum[0] / 87 / 512 * (hertz ? 2 : 1)), sqrt(sum[1] / 87 / 512 * (hertz ? 2 : 1)));
	}
}
static void turned(AVAudioEnvironmentNode *v)
{
	AVAudio3DVectorOrientation o = v.listenerVectorOrientation; AVAudio3DAngularOrientation a = v.listenerAngularOrientation;
	printf("front %.3f %.3f %.3f up %.3f %.3f %.3f: %.2f %.2f %.2f\n", o.forward.x + 0., o.forward.y + 0., o.forward.z + 0., o.up.x + 0., o.up.y + 0., o.up.z + 0., a.yaw, a.pitch, a.roll);
}

int main(void)
{
	@autoreleasepool {
		AVAudioEnvironmentNode *v = [AVAudioEnvironmentNode new]; AVAudioEnvironmentDistanceAttenuationParameters *d = v.distanceAttenuationParameters; AVAudioEnvironmentReverbParameters *r = v.reverbParameters; AVAudioUnitEQFilterParameters *q = r.filterParameters;
		printf("volume %g next %lu in %lu out %lu kind %ld tracks %d\n", v.outputVolume, (unsigned long)v.nextAvailableInputBus, (unsigned long)v.numberOfInputs, (unsigned long)v.numberOfOutputs, (long)v.outputType, v.listenerHeadTrackingEnabled);
		printf("distance %ld %g %g %g\n", (long)d.distanceAttenuationModel, d.referenceDistance, d.maximumDistance, d.rolloffFactor); printf("reverb %d %g filter %ld %g %g %g %d\n", r.enable, r.level, (long)q.filterType, q.frequency, q.bandwidth, q.gain, q.bypass);
		turned(v); v.listenerAngularOrientation = AVAudioMake3DAngularOrientation(30, 20, 10); turned(v); v.listenerVectorOrientation = AVAudioMake3DVectorOrientation(AVAudioMake3DVector(2, 0, -2), AVAudioMake3DVector(0, 1, 0)); turned(v);
		AVAudioEngine *e = [AVAudioEngine new]; AVAudioPlayerNode *p = [AVAudioPlayerNode new]; [e attachNode:v]; [e attachNode:p]; [e connect:p to:v format:[[AVAudioFormat alloc] initStandardFormatWithSampleRate:44100 channels:1]]; printf("next %lu, destination %d\n", (unsigned long)v.nextAvailableInputBus, [p destinationForMixer:v bus:0] != nil);
	}
	char name[80]; char *n = name;
	for (int a = 0; a < 360; a += 15) if (a % 90 != 45) { snprintf(name, 80, "at %d degrees", a); heard(n, 0, 1, ^(AVAudioEnvironmentNode *v, AVAudioPlayerNode *p) { p.position = AVAudioMake3DPoint(sin(a * M_PI / 180), .2, -cos(a * M_PI / 180)); }); }
	for (int model = 1; model <= 3; model++) for (int own = 0; own < 2; own++) for (double far = .5; far < 100; far *= 2.7) {
		snprintf(name, 80, "model %d%s, %.2f away", model, own ? " with its own values" : "", far);
		heard(n, 0, 1, ^(AVAudioEnvironmentNode *v, AVAudioPlayerNode *p) { AVAudioEnvironmentDistanceAttenuationParameters *d = v.distanceAttenuationParameters; d.distanceAttenuationModel = model; if (own) { d.rolloffFactor = .5; d.referenceDistance = 2; d.maximumDistance = 20; } v.listenerPosition = AVAudioMake3DPoint(1, 2, 3); p.position = AVAudioMake3DPoint(1, 2, 3 - far); });
	}
	heard("a turned listener", 0, 1, ^(AVAudioEnvironmentNode *v, AVAudioPlayerNode *p) { v.listenerAngularOrientation = AVAudioMake3DAngularOrientation(20, 0, 0); });
	heard("a rolled listener", 0, 1, ^(AVAudioEnvironmentNode *v, AVAudioPlayerNode *p) { v.listenerAngularOrientation = AVAudioMake3DAngularOrientation(20, 30, 40); });
	for (int k = 0; k < 6; k++) { double hertz = (double[]){ 0, 300, 1000, 3000, 8000, 16000 }[k];
		heard("obstruction", hertz, 1, ^(AVAudioEnvironmentNode *v, AVAudioPlayerNode *p) { p.obstruction = -5; }); heard("occlusion", hertz, 1, ^(AVAudioEnvironmentNode *v, AVAudioPlayerNode *p) { p.occlusion = -40; }); heard("both", hertz, 1, ^(AVAudioEnvironmentNode *v, AVAudioPlayerNode *p) { p.occlusion = -10; p.obstruction = -10; }); }
	heard("volumes", 1000, 1, ^(AVAudioEnvironmentNode *v, AVAudioPlayerNode *p) { p.volume = .5; v.outputVolume = .8; v.volume = .6; });
	heard("pan", 0, 1, ^(AVAudioEnvironmentNode *v, AVAudioPlayerNode *p) { p.pan = 1; });
	heard("stereo", 0, 2, ^(AVAudioEnvironmentNode *v, AVAudioPlayerNode *p) { p.position = AVAudioMake3DPoint(3, 0, 0); });
	for (int mode = 0; mode < 4; mode++) for (int c = 1; c <= 2; c++) { snprintf(name, 80, "source mode %d, %d channels", mode, c); heard(n, 0, c, ^(AVAudioEnvironmentNode *v, AVAudioPlayerNode *p) { p.sourceMode = mode; p.position = AVAudioMake3DPoint(3, 0, 0); }); }
	heard("passed through", 0, 1, ^(AVAudioEnvironmentNode *v, AVAudioPlayerNode *p) { p.renderingAlgorithm = AVAudio3DMixingRenderingAlgorithmStereoPassThrough; p.position = AVAudioMake3DPoint(3, 0, 0); });
	heard("a blend without a reverb", 1000, 1, ^(AVAudioEnvironmentNode *v, AVAudioPlayerNode *p) { p.reverbBlend = .5; });
	heard("twice as fast", 1000, 1, ^(AVAudioEnvironmentNode *v, AVAudioPlayerNode *p) { p.rate = 2; });
	return 0;
}
