/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* The devices sound goes out by and comes in by, and how loud, as the audio server has them. */
#import "Settings.h"
#import <CoreAudio/CoreAudio.h>

/* One direction's row of controls. */
@interface Way : NSObject
@property AudioObjectPropertyScope scope;
@property AudioObjectPropertySelector chosen;
@property NSPopUpButton *devices;
@property NSSlider *volume;
@property NSButton *mute;
@property AudioObjectID device;
@end
@implementation Way
@end

@implementation SoundPane {
    NSArray<Way *> *_ways;
    AudioObjectPropertyListenerBlock _heard;
}

- (NSString *)key { return @"sound"; }
- (NSString *)name { return @"Sound"; }
- (NSString *)symbol { return @"speaker.wave.2"; }

static AudioObjectPropertyAddress
at(AudioObjectPropertySelector what, AudioObjectPropertyScope scope)
{
    return (AudioObjectPropertyAddress){what, scope, kAudioObjectPropertyElementMain};
}

static UInt32
number(AudioObjectID o, AudioObjectPropertySelector what, AudioObjectPropertyScope scope)
{
    AudioObjectPropertyAddress a = at(what, scope);
    UInt32 v = 0, size = sizeof v;
    return AudioObjectGetPropertyData(o, &a, 0, NULL, &size, &v) ? 0 : v;
}

static BOOL
can_set(AudioObjectID o, AudioObjectPropertySelector what, AudioObjectPropertyScope scope)
{
    AudioObjectPropertyAddress a = at(what, scope);
    Boolean yes = false;
    return o && AudioObjectHasProperty(o, &a) && !AudioObjectIsPropertySettable(o, &a, &yes) && yes;
}

static NSArray<NSNumber *> *
devices(AudioObjectPropertyScope scope)
{
    AudioObjectPropertyAddress a = at(kAudioHardwarePropertyDevices, kAudioObjectPropertyScopeGlobal);
    UInt32 size = 0;
    NSMutableArray *found = [NSMutableArray array];
    if (AudioObjectGetPropertyDataSize(kAudioObjectSystemObject, &a, 0, NULL, &size) || !size)
        return found;
    AudioObjectID *ids = malloc(size);
    if (!AudioObjectGetPropertyData(kAudioObjectSystemObject, &a, 0, NULL, &size, ids))
        for (UInt32 i = 0; i < size / sizeof *ids; i++)
            if (number(ids[i], kAudioDevicePropertyDeviceCanBeDefaultDevice, scope) && !number(ids[i], kAudioDevicePropertyIsHidden, kAudioObjectPropertyScopeGlobal))
                [found addObject:@(ids[i])];
    free(ids);
    return found;
}

static NSString *
name_of(AudioObjectID o)
{
    AudioObjectPropertyAddress a = at(kAudioObjectPropertyName, kAudioObjectPropertyScopeGlobal);
    CFStringRef s = NULL;
    UInt32 size = sizeof s;
    return !AudioObjectGetPropertyData(o, &a, 0, NULL, &size, &s) && s ? CFBridgingRelease(s) : @"Unnamed";
}

- (void)fill:(Form *)f
{
    NSMutableArray *ways = [NSMutableArray array];
    for (int in = 0; in < 2; in++) {
        Way *w = [Way new];
        w.scope = in ? kAudioObjectPropertyScopeInput : kAudioObjectPropertyScopeOutput;
        w.chosen = in ? kAudioHardwarePropertyDefaultInputDevice : kAudioHardwarePropertyDefaultOutputDevice;
        w.devices = popup(in ? @"Input device" : @"Output device", self, @selector(choose:));
        w.volume = [NSSlider sliderWithValue:0 minValue:0 maxValue:1 target:self action:@selector(turn:)];
        w.volume.frame = NSMakeRect(0, 0, 260, 26);
        [w.volume setAccessibilityLabel:in ? @"Input level" : @"Output volume"];
        w.mute = [NSButton checkboxWithTitle:@"Mute" target:self action:@selector(hush:)];
        [f heading:in ? @"Input" : @"Output"];
        [f row:in ? @"Sound comes from" : @"Sound goes to" control:w.devices wide:NO];
        [f row:in ? @"Level" : @"Volume" control:w.volume wide:NO];
        [f row:@"" control:w.mute wide:NO];
        [ways addObject:w];
    }
    _ways = ways;
    __weak SoundPane *me = self;
    _heard = ^(UInt32 n, const AudioObjectPropertyAddress *a) { [me refresh]; };
    for (NSNumber *what in @[ @(kAudioHardwarePropertyDevices), @(kAudioHardwarePropertyDefaultOutputDevice), @(kAudioHardwarePropertyDefaultInputDevice) ]) {
        AudioObjectPropertyAddress a = at(what.unsignedIntValue, kAudioObjectPropertyScopeGlobal);
        AudioObjectAddPropertyListenerBlock(kAudioObjectSystemObject, &a, dispatch_get_main_queue(), _heard);
    }
}

- (void)watch:(Way *)w device:(AudioObjectID)device
{
    if (w.device == device)
        return;
    for (NSNumber *what in @[ @(kAudioDevicePropertyVolumeScalar), @(kAudioDevicePropertyMute) ]) {
        AudioObjectPropertyAddress a = at(what.unsignedIntValue, w.scope);
        if (w.device)
            AudioObjectRemovePropertyListenerBlock(w.device, &a, dispatch_get_main_queue(), _heard);
        if (device)
            AudioObjectAddPropertyListenerBlock(device, &a, dispatch_get_main_queue(), _heard);
    }
    w.device = device;
}

- (void)refresh
{
    for (Way *w in _ways) {
        [self watch:w device:number(kAudioObjectSystemObject, w.chosen, kAudioObjectPropertyScopeGlobal)];
        [w.devices removeAllItems];
        for (NSNumber *d in devices(w.scope)) {
            /* (two of a kind have the same name, and each its place) */
            [w.devices.menu addItemWithTitle:name_of(d.unsignedIntValue) action:nil keyEquivalent:@""].representedObject = d;
            if (d.unsignedIntValue == w.device)
                [w.devices selectItemAtIndex:w.devices.numberOfItems - 1];
        }
        BOOL any = w.devices.numberOfItems > 0;
        if (!any)
            [w.devices addItemWithTitle:w.scope == kAudioObjectPropertyScopeInput ? @"No input device" : @"No output device"];
        w.devices.enabled = any;
        AudioObjectPropertyAddress a = at(kAudioDevicePropertyVolumeScalar, w.scope);
        Float32 v = 0;
        UInt32 size = sizeof v;
        w.volume.enabled = can_set(w.device, a.mSelector, w.scope) && !AudioObjectGetPropertyData(w.device, &a, 0, NULL, &size, &v);
        if (fabs(w.volume.doubleValue - v) > 0.001) /* (while it's dragged, its own change comes back) */
            w.volume.doubleValue = v;
        w.mute.enabled = can_set(w.device, kAudioDevicePropertyMute, w.scope);
        w.mute.state = number(w.device, kAudioDevicePropertyMute, w.scope) ? NSControlStateValueOn : NSControlStateValueOff;
    }
}

- (void)set:(AudioObjectPropertySelector)what of:(AudioObjectID)o scope:(AudioObjectPropertyScope)scope to:(const void *)value
{
    AudioObjectPropertyAddress a = at(what, scope);
    if (AudioObjectSetPropertyData(o, &a, 0, NULL, 4, value)) {
        NSBeep();
        [self refresh];
    }
}

- (void)choose:(id)sender
{
    for (Way *w in _ways)
        if (sender == w.devices) {
            UInt32 d = [w.devices.selectedItem.representedObject unsignedIntValue];
            [self set:w.chosen of:kAudioObjectSystemObject scope:kAudioObjectPropertyScopeGlobal to:&d];
        }
}

- (void)turn:(id)sender
{
    for (Way *w in _ways)
        if (sender == w.volume) {
            Float32 v = w.volume.floatValue;
            [self set:kAudioDevicePropertyVolumeScalar of:w.device scope:w.scope to:&v];
        }
}

- (void)hush:(id)sender
{
    for (Way *w in _ways)
        if (sender == w.mute) {
            UInt32 on = w.mute.state == NSControlStateValueOn;
            [self set:kAudioDevicePropertyMute of:w.device scope:w.scope to:&on];
        }
}

@end
