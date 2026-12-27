/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* CoreUI's names for controls and their states, for the dictionaries -[NSAppearance _drawInRect:context:options:]
   takes. The values are Apple's. */
#include <CoreFoundation/CoreFoundation.h>

#define NAME(name, value) const CFStringRef name = CFSTR(value)
#define OWN(name) const CFStringRef name = CFSTR(#name)

NAME(kCUIAnimationStartTimeKey, "animstart");
NAME(kCUIAnimationTimeKey, "animend");
NAME(kCUIIsFlippedKey, "is.flipped");
NAME(kCUISizeKey, "size");
NAME(kCUISizeMini, "mini");
NAME(kCUISizeRegular, "regular");
NAME(kCUISizeSmall, "small");
NAME(kCUIStateActive, "normal");
NAME(kCUIStateDisabled, "disabled");
NAME(kCUIStateKey, "state");
NAME(kCUIStatePressed, "pressed");
NAME(kCUIValueKey, "value");
NAME(kCUIWidgetButtonComboBox, "combobox");
NAME(kCUIWidgetButtonLittleArrows, "littlearrows");
NAME(kCUIWidgetKey, "widget");
NAME(kCUIWidgetProgressIndeterminateBar, "kCUIWidgetIndeterminateBar");
OWN(kCUIMaskOnlyKey);
OWN(kCUIOrientHorizontal);
OWN(kCUIOrientationKey);
OWN(kCUIPresentationStateActiveKey);
OWN(kCUIPresentationStateInactive);
OWN(kCUIPresentationStateKey);
OWN(kCUIScaleKey);
OWN(kCUIUserInterfaceLayoutDirectionKey);
OWN(kCUIUserInterfaceLayoutDirectionLeftToRight);
OWN(kCUIUserInterfaceLayoutDirectionRightToLeft);
OWN(kCUIWidgetProgressBar);
OWN(kCUIWidgetScrollBarTrackCorner);
OWN(kCUIWidgetSwitchBorder);
OWN(kCUIWidgetSwitchFill);
OWN(kCUIWidgetSwitchFillMask);
OWN(kCUIWidgetSwitchKnob);
OWN(kCUIWidgetSwitchOnOffLabel);
