// SPDX-License-Identifier: MIT OR Apache-2.0
// The gamepads that have more than the extended profile: Sony's touchpads and adaptive
// triggers, Microsoft's paddles.
#import "GCGameControllerPrivate.h"

#define NAME_ELEMENTS(names) GCNameElements(self, names, sizeof(names) / sizeof(names[0]))

static const struct GCElementName sonyNames[] = {
    { @"Button A", @"Cross Button", @"xmark.circle" },
    { @"Button B", @"Circle Button", @"circle.circle" },
    { @"Button X", @"Square Button", @"square.circle" },
    { @"Button Y", @"Triangle Button", @"triangle.circle" },
    { @"Button Home", @"PS Button", @"logo.playstation" },
    { @"Left Thumbstick", @"Left Stick", @"l.joystick" },
    { @"Right Thumbstick", @"Right Stick", @"r.joystick" },
    { @"Left Thumbstick Button", @"L3 Button", @"l.joystick.down" },
    { @"Right Thumbstick Button", @"R3 Button", @"r.joystick.press.down" },
    { @"Touchpad Button", @"Touchpad Button", @"plus.rectangle" },
    { @"Touchpad 1", @"Touchpad (First Finger)", @"hand.draw" },
    { @"Touchpad 2", @"Touchpad (Second Finger)", @"hand.draw" },
};
static const struct GCElementName dualShockNames[] = {
    { @"Button Menu", @"OPTIONS Button", @"capsule.portrait" },
    { @"Button Options", @"SHARE Button", @"capsule.portrait" },
};
static const struct GCElementName dualSenseNames[] = {
    { @"Button Menu", @"Options Button", @"capsule.portrait" },
    { @"Button Options", @"Create Button", @"capsule.portrait" },
};
static const struct GCElementName xboxNames[] = {
    { @"Direction Pad", @"D-pad", @"dpad" },
    { @"Button Home", @"Xbox Button", @"logo.xbox" },
    { @"Button Options", @"View Button", @"rectangle.fill.on.rectangle.fill.circle" },
    { @"Left Shoulder", @"Left Bumper", @"lb.rectangle.roundedbottom" },
    { @"Right Shoulder", @"Right Bumper", @"rb.rectangle.roundedbottom" },
    { @"Left Trigger", @"Left Trigger", @"lt.rectangle.roundedtop" },
    { @"Right Trigger", @"Right Trigger", @"rt.rectangle.roundedtop" },
    { @"Left Thumbstick", @"Left Stick", @"l.joystick" },
    { @"Right Thumbstick", @"Right Stick", @"r.joystick" },
    { @"Left Thumbstick Button", @"Left Stick Click", @"l.joystick.down" },
    { @"Right Thumbstick Button", @"Right Stick Click", @"r.joystick.press.down" },
};

/* Finch doesn't drive a DualSense yet, so there's never one to send a trigger's effect to.
 * Apple's drops it then too, and the mode, status and arm position stay 0: they're what the
 * controller reports, not what it was asked for. */
@implementation GCDualSenseAdaptiveTrigger

- (GCDualSenseAdaptiveTriggerMode)mode { return GCDualSenseAdaptiveTriggerModeOff; }
- (GCDualSenseAdaptiveTriggerStatus)status { return GCDualSenseAdaptiveTriggerStatusFeedbackNoLoad; }
- (float)armPosition { return 0; }

- (void)setModeSlopeFeedbackWithStartPosition:(float)start endPosition:(float)end startStrength:(float)startStrength endStrength:(float)endStrength
{
    if (start > end)
        [NSException raise:NSInvalidArgumentException format:@"endPosition must be larger than startPosition"];
}
- (void)setModeFeedbackWithStartPosition:(float)start resistiveStrength:(float)strength {}
- (void)setModeFeedbackWithResistiveStrengths:(GCDualSenseAdaptiveTriggerPositionalResistiveStrengths)strengths {}
- (void)setModeWeaponWithStartPosition:(float)start endPosition:(float)end resistiveStrength:(float)strength {}
- (void)setModeVibrationWithStartPosition:(float)start amplitude:(float)amplitude frequency:(float)frequency {}
- (void)setModeVibrationWithAmplitudes:(GCDualSenseAdaptiveTriggerPositionalAmplitudes)amplitudes frequency:(float)frequency {}
- (void)setModeOff {}

@end

@implementation GCDualSenseGamepad {
    GCControllerButtonInput *_touchpadButton;
    GCControllerDirectionPad *_touchpadPrimary, *_touchpadSecondary;
}
@dynamic leftTrigger, rightTrigger;

- (Class)_triggerClass { return [GCDualSenseAdaptiveTrigger class]; }

- (instancetype)_initWithController:(GCController *)controller
{
    return [self _initWithController:controller backButtons:NO analogButtons:YES];
}
- (instancetype)initWithController:(GCController *)controller
{
    return [self _initWithController:controller backButtons:NO analogButtons:NO];
}
- (instancetype)_initWithController:(GCController *)controller backButtons:(BOOL)backButtons analogButtons:(BOOL)analog
{
    self = [super _initWithController:controller backButtons:backButtons analogButtons:analog];
    if (self) {
        _touchpadButton = [self _addButton:GCInputDualShockTouchpadButton class:[GCControllerButtonInput class] analog:NO];
        _touchpadPrimary = [self _addDpad:GCInputDualShockTouchpadOne analog:YES];
        _touchpadSecondary = [self _addDpad:GCInputDualShockTouchpadTwo analog:YES];
        NAME_ELEMENTS(sonyNames);
        NAME_ELEMENTS(dualSenseNames);
    }
    return self;
}
- (GCControllerButtonInput *)touchpadButton { return _touchpadButton; }
- (GCControllerDirectionPad *)touchpadPrimary { return _touchpadPrimary; }
- (GCControllerDirectionPad *)touchpadSecondary { return _touchpadSecondary; }

@end

@implementation GCDualShockGamepad {
    GCControllerButtonInput *_touchpadButton;
    GCControllerDirectionPad *_touchpadPrimary, *_touchpadSecondary;
}

- (instancetype)initWithController:(GCController *)controller
{
    return [self _initWithController:controller backButtons:NO analogButtons:NO];
}
- (instancetype)_initWithController:(GCController *)controller backButtons:(BOOL)backButtons analogButtons:(BOOL)analog
{
    self = [super _initWithController:controller backButtons:backButtons analogButtons:analog];
    if (self) {
        _touchpadButton = [self _addButton:GCInputDualShockTouchpadButton class:[GCControllerButtonInput class] analog:NO];
        _touchpadPrimary = [self _addDpad:GCInputDualShockTouchpadOne analog:YES];
        _touchpadSecondary = [self _addDpad:GCInputDualShockTouchpadTwo analog:YES];
        NAME_ELEMENTS(sonyNames);
        NAME_ELEMENTS(dualShockNames);
    }
    return self;
}
- (GCControllerButtonInput *)touchpadButton { return _touchpadButton; }
- (GCControllerDirectionPad *)touchpadPrimary { return _touchpadPrimary; }
- (GCControllerDirectionPad *)touchpadSecondary { return _touchpadSecondary; }

@end

/* The paddles and the share button are nil: which of them there are depends on the model that's
 * connected, and with no model there are none. The extended profile's paddles aren't these. */
@implementation GCXboxGamepad

- (instancetype)initWithController:(GCController *)controller
{
    return [self _initWithController:controller backButtons:NO analogButtons:NO];
}
- (instancetype)_initWithController:(GCController *)controller backButtons:(BOOL)backButtons analogButtons:(BOOL)analog
{
    self = [super _initWithController:controller backButtons:backButtons analogButtons:analog];
    if (self)
        NAME_ELEMENTS(xboxNames);
    return self;
}
- (GCControllerButtonInput *)paddleButton1 { return nil; }
- (GCControllerButtonInput *)paddleButton2 { return nil; }
- (GCControllerButtonInput *)paddleButton3 { return nil; }
- (GCControllerButtonInput *)paddleButton4 { return nil; }
- (GCControllerButtonInput *)buttonShare { return nil; }

@end
