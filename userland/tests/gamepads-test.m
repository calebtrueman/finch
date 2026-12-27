// SPDX-License-Identifier: MIT OR Apache-2.0
// Sony's and Microsoft's gamepads, without one: their elements, names and symbols, and
// adaptive triggers that have no controller to send their effects to. Whether an element is
// bound to a system gesture isn't printed: macOS has those, Finch doesn't.
#import <Foundation/Foundation.h>
#import <GameController/GameController.h>
#include <dlfcn.h>
#include <objc/runtime.h>

@interface GCExtendedGamepad (Private)
- (instancetype)initWithController:(GCController *)controller;
@end

#define S(x) ((x) ? [[(x) description] UTF8String] : "nil")
#define TRY(e) @try { e; printf("  %s: done\n", #e); } @catch (NSException *x) { printf("  %s raises %s: %s\n", #e, x.name.UTF8String, x.reason.UTF8String); }

/* Apple's buttons can be of private subclasses. */
static const char *kind(id element)
{
	for (Class c in @[GCDualSenseAdaptiveTrigger.class, GCControllerButtonInput.class, GCControllerAxisInput.class, GCControllerDirectionPad.class])
		if ([element isKindOfClass:c])
			return class_getName(c);
	return "other";
}

static NSString *sorted(NSSet *aliases)
{
	return [[aliases.allObjects sortedArrayUsingSelector:@selector(compare:)] componentsJoinedByString:@"|"];
}

static void show(GCPhysicalInputProfile *p)
{
	printf("%s: %lu elements, %lu buttons, %lu axes, %lu pads, %lu touchpads; %lu %lu %lu %lu\n", class_getName(p.class), p.elements.count, p.buttons.count, p.axes.count, p.dpads.count, p.touchpads.count,
		p.allElements.count, p.allButtons.count, p.allAxes.count, p.allDpads.count);
	for (NSString *alias in [p.elements.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
		GCControllerElement *e = p.elements[alias];
		printf("  %s: %s analog %d gesture %ld [%s] '%s' '%s' %s %s in %s\n", alias.UTF8String, kind(e), e.analog, (long)e.preferredSystemGestureState, sorted(e.aliases).UTF8String,
			S(e.localizedName), S(e.unmappedLocalizedName), S(e.sfSymbolsName), S(e.unmappedSfSymbolsName), S(e.collection ? sorted(e.collection.aliases) : nil));
	}
}

static void trigger(GCDualSenseAdaptiveTrigger *t)
{
	GCDualSenseAdaptiveTriggerPositionalAmplitudes a = {{ 1, -1, .5 }};
	GCDualSenseAdaptiveTriggerPositionalResistiveStrengths r = {{ 1, -1, .5 }};
	TRY([t setModeFeedbackWithStartPosition:.2 resistiveStrength:2]);
	TRY([t setModeFeedbackWithResistiveStrengths:r]);
	TRY([t setModeWeaponWithStartPosition:.5 endPosition:.2 resistiveStrength:0]);
	TRY([t setModeVibrationWithStartPosition:.5 amplitude:.2 frequency:0]);
	TRY([t setModeVibrationWithAmplitudes:a frequency:.5]);
	TRY([t setModeSlopeFeedbackWithStartPosition:.1 endPosition:.2 startStrength:0 endStrength:1]);
	TRY([t setModeSlopeFeedbackWithStartPosition:.5 endPosition:.5 startStrength:0 endStrength:1]);
	TRY([t setModeSlopeFeedbackWithStartPosition:.5 endPosition:.2 startStrength:0 endStrength:1]);
	TRY([t setModeSlopeFeedbackWithStartPosition:NAN endPosition:.2 startStrength:0 endStrength:1]);
	TRY([t setModeOff]);
	printf("  mode %ld, status %ld, arm %g\n", (long)t.mode, (long)t.status, t.armPosition);
}

static void values(GCExtendedGamepad *p)
{
	[p.buttonA setValue:.4];
	[p.leftTrigger setValue:.7];
	[p.leftThumbstickButton setValue:1];
	[p.rightThumbstick setValueForXAxis:.3 yAxis:-.6];
	GCExtendedGamepad *copy = [p capture];
	printf("captured %s, same %d, device %d, controller %d: A %g %d, trigger %g, stick %g %g %d %d\n", class_getName(copy.class), copy == p, copy.device != nil, copy.controller != nil, copy.buttonA.value,
		copy.buttonA.pressed, copy.leftTrigger.value, copy.rightThumbstick.xAxis.value, copy.rightThumbstick.yAxis.value, copy.rightThumbstick.down.pressed, copy.rightThumbstick.up.pressed);
	NSData *data = [p saveSnapshot].snapshotData;
	printf("snapshot:");
	for (NSUInteger i = 0; i < data.length; i++)
		printf(" %02x", ((const uint8_t *)data.bytes)[i]);
	printf("\n");
}

int main(void)
{
	@autoreleasepool {
		Dl_info info = {0};
		dladdr((__bridge void *)GCXboxGamepad.class, &info);
		puts(info.dli_fname);
		GCController *controller = [GCController controllerWithExtendedGamepad];
		show(controller.extendedGamepad);
		for (int made = 0; made < 3; made++) {
			printf("== %s\n", (const char *[]){ "new", "without a controller", "with one" }[made]);
			for (Class c in @[GCExtendedGamepad.class, GCDualSenseGamepad.class, GCDualShockGamepad.class, GCXboxGamepad.class]) {
				GCExtendedGamepad *p = made == 0 ? [c new] : [[c alloc] initWithController:made == 2 ? controller : nil];
				show(p);
				printf("device %d, controller %d\n", p.device == controller, p.controller == controller);
				values(p);
				if (c == GCDualSenseGamepad.class || c == GCDualShockGamepad.class) {
					GCDualShockGamepad *s = (id)p;
					[s.touchpadPrimary setValueForXAxis:-.25 yAxis:1];
					[s.touchpadButton setValue:1];
					printf("touchpad %d %d %d: %g %g %d\n", s.touchpadButton == s.buttons[GCInputDualShockTouchpadButton], s.touchpadPrimary == s.dpads[GCInputDualShockTouchpadOne],
						s.touchpadSecondary == s.dpads[GCInputDualShockTouchpadTwo], s.touchpadPrimary.left.value, s.touchpadPrimary.yAxis.value, s.touchpadButton.pressed);
				}
				if (c == GCDualSenseGamepad.class) {
					trigger(((GCDualSenseGamepad *)p).leftTrigger);
					trigger(((GCDualSenseGamepad *)p).rightTrigger);
				}
				if (c == GCXboxGamepad.class) {
					GCXboxGamepad *x = (id)p;
					printf("paddles %d %d %d %d, share %d\n", x.paddleButton1 != nil, x.paddleButton2 != nil, x.paddleButton3 != nil, x.paddleButton4 != nil, x.buttonShare != nil);
				}
			}
		}
	}
	return 0;
}
