/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* Compare AVKit's view state and call the platform's PiP support query. */
#import <Foundation/Foundation.h>
#import <AppKit/AppKit.h>
#import <AVKit/AVKit.h>
#include <stdio.h>

int main(void)
{
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    puts("AVKit");
    AVPlayerView *playerView = [[AVPlayerView alloc] initWithFrame:NSMakeRect(0, 0, 320, 180)];
    playerView.controlsStyle = AVPlayerViewControlsStyleNone;
    playerView.showsFullScreenToggleButton = YES;
    printf("player=%d style=%ld fullscreen=%d ready=%d\n", playerView.player == nil,
           (long)playerView.controlsStyle, playerView.showsFullScreenToggleButton,
           playerView.isReadyForDisplay);

    for (AVPlaybackSpeed *speed in AVPlaybackSpeed.systemDefaultSpeeds)
        printf("speed %g %s %s\n", speed.rate, speed.localizedName.UTF8String, speed.localizedNumericName.UTF8String);
    const float rates[] = {0, -1, 0.333f, 10, 100.5f, 0.05f};
    for (int i = 0; i < 6; i++)
        printf("named %s\n", [[[[AVPlaybackSpeed alloc] initWithRate:rates[i] localizedName:@"N"] autorelease] localizedNumericName].UTF8String);
    AVPlaybackSpeed *other = [[[AVPlaybackSpeed alloc] initWithRate:3 localizedName:@"Three"] autorelease];
    printf("speeds %lu, selected %g", (unsigned long)playerView.speeds.count, playerView.selectedSpeed.rate);
    [playerView selectSpeed:playerView.speeds.lastObject];
    printf(" %g", playerView.selectedSpeed.rate);
    [playerView selectSpeed:other];
    printf(" %g", playerView.selectedSpeed.rate);
    playerView.speeds = (id _Nonnull)nil;
    printf(", none %d", playerView.selectedSpeed == nil);
    playerView.speeds = @[ other, AVPlaybackSpeed.systemDefaultSpeeds[3] ];
    printf(", again %g\n", playerView.selectedSpeed.rate);

    AVRoutePickerView *routePicker = [[AVRoutePickerView alloc] initWithFrame:NSMakeRect(0, 0, 32, 32)];
    printf("route-picker=%d bordered=%d\n", routePicker.player == nil,
           routePicker.isRoutePickerButtonBordered);
    (void)[AVPictureInPictureController isPictureInPictureSupported];
    puts("pip-support-query=called");

    [routePicker release]; [playerView release];
    [pool drain];
    return 0;
}
