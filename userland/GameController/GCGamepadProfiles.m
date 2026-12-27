// SPDX-License-Identifier: MIT OR Apache-2.0
#import "GCGameControllerPrivate.h"

static GCControllerButtonInput *GCMakeButton(GCController *controller, NSString *alias, BOOL analog)
{
    return [[[GCControllerButtonInput alloc] _initWithAlias:alias collection:nil analog:analog owner:controller] autorelease];
}

static GCControllerDirectionPad *GCMakeDpad(GCController *controller, NSString *alias, BOOL analog)
{
    return [[[GCControllerDirectionPad alloc] _initWithAlias:alias owner:controller analog:analog] autorelease];
}

static void GCAddButton(GCPhysicalInputProfile *profile, GCControllerButtonInput *button, NSString *alias)
{
    NSMutableSet *aliases = [NSMutableSet setWithSet:button.aliases ?: [NSSet set]];
    [aliases addObject:alias];
    [button _setAliases:aliases];
    [profile _addElement:button alias:alias kind:1];
}

static void GCAddDpad(GCPhysicalInputProfile *profile, GCControllerDirectionPad *dpad, NSString *alias)
{
    [profile _addElement:dpad alias:alias kind:3];
    NSArray *elements = @[dpad.xAxis, dpad.yAxis, dpad.up, dpad.down, dpad.left, dpad.right];
    NSArray *names = @[[alias stringByAppendingString:@" X Axis"], [alias stringByAppendingString:@" Y Axis"],
                       [alias stringByAppendingString:@" Up"], [alias stringByAppendingString:@" Down"],
                       [alias stringByAppendingString:@" Left"], [alias stringByAppendingString:@" Right"]];
    for (NSUInteger i = 0; i < [elements count]; i++) {
        GCControllerElement *element = [elements objectAtIndex:i];
        NSString *name = [names objectAtIndex:i];
        [element _setAliases:[NSSet setWithObject:name]];
        [profile _addElement:element alias:name kind:(i < 2 ? 2 : 1)];
    }
}

/* What's written on the buttons, and the symbols that look like them. */
static const struct GCElementName extendedNames[] = {
    { @"Direction Pad", @"Direction Pad", @"dpad" },
    { @"Left Thumbstick", @"Left Thumbstick", @"l.joystick" },
    { @"Right Thumbstick", @"Right Thumbstick", @"r.joystick" },
    { @"Button A", @"A Button", @"a.circle" },
    { @"Button B", @"B Button", @"b.circle" },
    { @"Button X", @"X Button", @"x.circle" },
    { @"Button Y", @"Y Button", @"y.circle" },
    { @"Button Home", @"Home Button", @"house.circle" },
    { @"Button Menu", @"Menu Button", @"line.horizontal.3.circle" },
    { @"Button Options", @"Options Button", @"ellipsis.circle" },
    { @"Left Shoulder", @"L1 Button", @"l1.rectangle.roundedbottom" },
    { @"Right Shoulder", @"R1 Button", @"r1.rectangle.roundedbottom" },
    { @"Left Trigger", @"L2 Button", @"l2.rectangle.roundedtop" },
    { @"Right Trigger", @"R2 Button", @"r2.rectangle.roundedtop" },
    { @"Left Thumbstick Button", @"Left Thumbstick Button", @"l.joystick.down" },
    { @"Right Thumbstick Button", @"Right Thumbstick Button", @"r.joystick.press.down" },
    { @"Left Bumper", @"L4 Button", @"l4.button.horizontal" },
    { @"Right Bumper", @"R4 Button", @"r4.button.horizontal" },
    { @"Paddle 1", @"M1 Button", @"m1.button.horizontal" },
    { @"Paddle 2", @"M3 Button", @"m3.button.horizontal" },
    { @"Paddle 3", @"M2 Button", @"m2.button.horizontal" },
    { @"Paddle 4", @"M4 Button", @"m4.button.horizontal" },
};

static void GCNameElement(GCControllerElement *element, NSString *name, NSString *symbol)
{
    element.localizedName = element.unmappedLocalizedName = name;
    element.sfSymbolsName = element.unmappedSfSymbolsName = symbol;
}

void GCNameElements(GCPhysicalInputProfile *profile, const struct GCElementName *names, size_t count)
{
    for (; count--; names++) {
        GCControllerElement *element = profile.elements[names->alias];
        if (!element)
            continue;
        GCNameElement(element, names->name, names->symbol);
        if (![element isKindOfClass:[GCControllerDirectionPad class]])
            continue;
        GCControllerDirectionPad *dpad = (GCControllerDirectionPad *)element;
        NSString *symbol = nil;
        if ([names->symbol isEqualToString:@"dpad"])
            symbol = @"dpad.%@.fill";
        else if ([names->symbol hasSuffix:@".joystick"])
            symbol = [names->symbol stringByAppendingString:@".tilt.%@"];
        NSArray *sides = @[@"Up", @"Down", @"Left", @"Right"];
        NSArray *buttons = @[dpad.up, dpad.down, dpad.left, dpad.right];
        for (NSUInteger i = 0; i < 4; i++)
            GCNameElement(buttons[i], [NSString stringWithFormat:@"%@ (%@)", names->name, sides[i]],
                          [symbol stringByReplacingOccurrencesOfString:@"%@" withString:[sides[i] lowercaseString]]);
        GCNameElement(dpad.xAxis, [names->name stringByAppendingString:@" (Horizontal)"], nil);
        GCNameElement(dpad.yAxis, [names->name stringByAppendingString:@" (Vertical)"], nil);
    }
}

@implementation GCExtendedGamepad {
    GCController *_controller;
    GCExtendedGamepadValueChangedHandler _valueChangedHandler;
    GCControllerDirectionPad *_dpad;
    GCControllerButtonInput *_buttonA, *_buttonB, *_buttonX, *_buttonY;
    GCControllerButtonInput *_buttonMenu, *_buttonOptions, *_buttonHome;
    GCControllerDirectionPad *_leftThumbstick, *_rightThumbstick;
    GCControllerButtonInput *_leftShoulder, *_rightShoulder, *_leftTrigger, *_rightTrigger;
    GCControllerButtonInput *_leftThumbstickButton, *_rightThumbstickButton;
}

/* One that no controller is behind has every element there can be, all of them analog. */
- (instancetype)init
{
    return [self _initWithController:nil];
}

- (instancetype)_initWithController:(GCController *)controller
{
    return [self _initWithController:controller backButtons:YES analogButtons:YES];
}

- (instancetype)initWithController:(GCController *)controller
{
    return [self _initWithController:controller backButtons:NO analogButtons:YES];
}

- (Class)_triggerClass { return [GCControllerButtonInput class]; }

- (instancetype)_initWithController:(GCController *)controller backButtons:(BOOL)backButtons analogButtons:(BOOL)analog
{
    self = [super init];
    if (!self)
        return nil;
    _controller = controller;
    [self _setDevice:controller];
    _dpad = [[self _addDpad:GCInputDirectionPad analog:analog] retain];
    _leftThumbstick = [[self _addDpad:GCInputLeftThumbstick analog:YES] retain];
    _rightThumbstick = [[self _addDpad:GCInputRightThumbstick analog:YES] retain];

    Class button = [GCControllerButtonInput class], trigger = [self _triggerClass];
    _buttonA = [[self _addButton:GCInputButtonA class:button analog:analog] retain];
    _buttonB = [[self _addButton:GCInputButtonB class:button analog:analog] retain];
    _buttonX = [[self _addButton:GCInputButtonX class:button analog:analog] retain];
    _buttonY = [[self _addButton:GCInputButtonY class:button analog:analog] retain];
    _leftShoulder = [[self _addButton:GCInputLeftShoulder class:button analog:analog] retain];
    _rightShoulder = [[self _addButton:GCInputRightShoulder class:button analog:analog] retain];
    _leftTrigger = [[self _addButton:GCInputLeftTrigger class:trigger analog:YES] retain];
    _rightTrigger = [[self _addButton:GCInputRightTrigger class:trigger analog:YES] retain];
    _buttonMenu = [[self _addButton:GCInputButtonMenu class:button analog:analog] retain];
    _buttonOptions = [[self _addButton:GCInputButtonOptions class:button analog:analog] retain];
    _buttonHome = [[self _addButton:GCInputButtonHome class:button analog:analog] retain];
    _leftThumbstickButton = [[self _addButton:GCInputLeftThumbstickButton class:button analog:analog] retain];
    _rightThumbstickButton = [[self _addButton:GCInputRightThumbstickButton class:button analog:analog] retain];
    if (backButtons) {
        [self _addButton:GCInputLeftBumper class:button analog:analog];
        [self _addButton:GCInputRightBumper class:button analog:analog];
        GCAddButton(self, [self _addButton:GCInputXboxPaddleOne class:button analog:analog], GCInputBackRightButton(0));
        GCAddButton(self, [self _addButton:GCInputXboxPaddleTwo class:button analog:analog], GCInputBackRightButton(1));
        GCAddButton(self, [self _addButton:GCInputXboxPaddleThree class:button analog:analog], GCInputBackLeftButton(0));
        GCAddButton(self, [self _addButton:GCInputXboxPaddleFour class:button analog:analog], GCInputBackLeftButton(1));
    }
    GCNameElements(self, extendedNames, sizeof(extendedNames) / sizeof(extendedNames[0]));
    return self;
}

- (GCControllerButtonInput *)_addButton:(NSString *)alias class:(Class)class analog:(BOOL)analog
{
    GCControllerButtonInput *button = [[[class alloc] _initWithAlias:alias collection:nil analog:analog owner:_controller] autorelease];
    GCAddButton(self, button, alias);
    return button;
}

- (GCControllerDirectionPad *)_addDpad:(NSString *)alias analog:(BOOL)analog
{
    GCControllerDirectionPad *dpad = GCMakeDpad(_controller, alias, analog);
    GCAddDpad(self, dpad, alias);
    return dpad;
}

- (void)dealloc
{
    [_valueChangedHandler release];
    [_dpad release]; [_leftThumbstick release]; [_rightThumbstick release];
    [_buttonA release]; [_buttonB release]; [_buttonX release]; [_buttonY release];
    [_buttonMenu release]; [_buttonOptions release]; [_buttonHome release];
    [_leftShoulder release]; [_rightShoulder release]; [_leftTrigger release]; [_rightTrigger release];
    [_leftThumbstickButton release]; [_rightThumbstickButton release];
    [super dealloc];
}

- (GCController *)controller { return _controller; }
- (GCExtendedGamepadValueChangedHandler)valueChangedHandler { return _valueChangedHandler; }
- (void)setValueChangedHandler:(GCExtendedGamepadValueChangedHandler)handler
{
    if (_valueChangedHandler != handler) {
        [_valueChangedHandler release];
        _valueChangedHandler = [handler copy];
    }
}
- (GCControllerDirectionPad *)dpad { return _dpad; }
- (GCControllerButtonInput *)buttonA { return _buttonA; }
- (GCControllerButtonInput *)buttonB { return _buttonB; }
- (GCControllerButtonInput *)buttonX { return _buttonX; }
- (GCControllerButtonInput *)buttonY { return _buttonY; }
- (GCControllerButtonInput *)buttonMenu { return _buttonMenu; }
- (GCControllerButtonInput *)buttonOptions { return _buttonOptions; }
- (GCControllerButtonInput *)buttonHome { return _buttonHome; }
- (GCControllerDirectionPad *)leftThumbstick { return _leftThumbstick; }
- (GCControllerDirectionPad *)rightThumbstick { return _rightThumbstick; }
- (GCControllerButtonInput *)leftShoulder { return _leftShoulder; }
- (GCControllerButtonInput *)rightShoulder { return _rightShoulder; }
- (GCControllerButtonInput *)leftTrigger { return _leftTrigger; }
- (GCControllerButtonInput *)rightTrigger { return _rightTrigger; }
- (GCControllerButtonInput *)leftThumbstickButton { return _leftThumbstickButton; }
- (GCControllerButtonInput *)rightThumbstickButton { return _rightThumbstickButton; }

- (void)setStateFromExtendedGamepad:(GCExtendedGamepad *)gamepad
{
    if ([_controller isSnapshot] && gamepad)
        [self _setStateFromProfile:gamepad];
}

- (GCExtendedGamepadSnapshot *)saveSnapshot
{
    extern NSData *NSDataFromGCExtendedGamepadSnapshotData(GCExtendedGamepadSnapshotData *data);
    GCExtendedGamepadSnapshotData data = {0};
    data.dpadX = _dpad.xAxis.value; data.dpadY = _dpad.yAxis.value;
    data.buttonA = _buttonA.value; data.buttonB = _buttonB.value;
    data.buttonX = _buttonX.value; data.buttonY = _buttonY.value;
    data.leftShoulder = _leftShoulder.value; data.rightShoulder = _rightShoulder.value;
    data.leftThumbstickX = _leftThumbstick.xAxis.value; data.leftThumbstickY = _leftThumbstick.yAxis.value;
    data.rightThumbstickX = _rightThumbstick.xAxis.value; data.rightThumbstickY = _rightThumbstick.yAxis.value;
    data.leftTrigger = _leftTrigger.value; data.rightTrigger = _rightTrigger.value;
    data.supportsClickableThumbsticks = YES;
    data.leftThumbstickButton = _leftThumbstickButton.pressed;
    data.rightThumbstickButton = _rightThumbstickButton.pressed;
    NSData *bytes = NSDataFromGCExtendedGamepadSnapshotData(&data);
    return [[[GCExtendedGamepadSnapshot alloc] initWithController:_controller snapshotData:bytes] autorelease];
}

@end

@implementation GCMicroGamepad {
    GCController *_controller;
    GCMicroGamepadValueChangedHandler _valueChangedHandler;
    GCControllerDirectionPad *_dpad;
    GCControllerButtonInput *_buttonA, *_buttonX, *_buttonMenu;
    BOOL _reportsAbsoluteDpadValues;
    BOOL _allowsRotation;
}

- (instancetype)init { return [self _initWithController:nil]; }
- (instancetype)_initWithController:(GCController *)controller
{
    self = [super init];
    if (!self)
        return nil;
    _controller = controller;
    _dpad = [GCMakeDpad(controller, GCInputDirectionPad, YES) retain];
    GCAddDpad(self, _dpad, GCInputDirectionPad);
    _buttonA = [GCMakeButton(controller, GCInputButtonA, YES) retain];
    _buttonX = [GCMakeButton(controller, GCInputButtonX, YES) retain];
    _buttonMenu = [GCMakeButton(controller, GCInputButtonMenu, NO) retain];
    GCAddButton(self, _buttonA, GCInputButtonA);
    GCAddButton(self, _buttonX, GCInputButtonX);
    GCAddButton(self, _buttonMenu, GCInputButtonMenu);
    return self;
}
- (void)dealloc
{
    [_valueChangedHandler release]; [_dpad release]; [_buttonA release]; [_buttonX release]; [_buttonMenu release];
    [super dealloc];
}
- (GCController *)controller { return _controller; }
- (GCMicroGamepadValueChangedHandler)valueChangedHandler { return _valueChangedHandler; }
- (void)setValueChangedHandler:(GCMicroGamepadValueChangedHandler)handler
{
    if (_valueChangedHandler != handler) { [_valueChangedHandler release]; _valueChangedHandler = [handler copy]; }
}
- (GCControllerDirectionPad *)dpad { return _dpad; }
- (GCControllerButtonInput *)buttonA { return _buttonA; }
- (GCControllerButtonInput *)buttonX { return _buttonX; }
- (GCControllerButtonInput *)buttonMenu { return _buttonMenu; }
- (BOOL)reportsAbsoluteDpadValues { return _reportsAbsoluteDpadValues; }
- (void)setReportsAbsoluteDpadValues:(BOOL)value { _reportsAbsoluteDpadValues = value; }
- (BOOL)allowsRotation { return _allowsRotation; }
- (void)setAllowsRotation:(BOOL)value { _allowsRotation = value; }
- (void)setStateFromMicroGamepad:(GCMicroGamepad *)gamepad
{
    if ([_controller isSnapshot] && gamepad)
        [self _setStateFromProfile:gamepad];
}
- (GCMicroGamepadSnapshot *)saveSnapshot
{
    extern NSData *NSDataFromGCMicroGamepadSnapshotData(GCMicroGamepadSnapshotData *data);
    GCMicroGamepadSnapshotData data = {0};
    data.dpadX = _dpad.xAxis.value; data.dpadY = _dpad.yAxis.value;
    data.buttonA = _buttonA.value; data.buttonX = _buttonX.value;
    NSData *bytes = NSDataFromGCMicroGamepadSnapshotData(&data);
    return [[[GCMicroGamepadSnapshot alloc] initWithController:_controller snapshotData:bytes] autorelease];
}
@end

@implementation GCGamepad {
    GCController *_controller;
    GCGamepadValueChangedHandler _valueChangedHandler;
    GCControllerDirectionPad *_dpad;
    GCControllerButtonInput *_buttonA, *_buttonB, *_buttonX, *_buttonY;
    GCControllerButtonInput *_leftShoulder, *_rightShoulder;
}
- (instancetype)init { return [self _initWithController:nil]; }
- (instancetype)_initWithController:(GCController *)controller
{
    self = [super init];
    if (!self)
        return nil;
    _controller = controller;
    _dpad = [GCMakeDpad(controller, GCInputDirectionPad, YES) retain];
    GCAddDpad(self, _dpad, GCInputDirectionPad);
    _buttonA = [GCMakeButton(controller, GCInputButtonA, YES) retain];
    _buttonB = [GCMakeButton(controller, GCInputButtonB, YES) retain];
    _buttonX = [GCMakeButton(controller, GCInputButtonX, YES) retain];
    _buttonY = [GCMakeButton(controller, GCInputButtonY, YES) retain];
    _leftShoulder = [GCMakeButton(controller, GCInputLeftShoulder, YES) retain];
    _rightShoulder = [GCMakeButton(controller, GCInputRightShoulder, YES) retain];
    GCAddButton(self, _buttonA, GCInputButtonA); GCAddButton(self, _buttonB, GCInputButtonB);
    GCAddButton(self, _buttonX, GCInputButtonX); GCAddButton(self, _buttonY, GCInputButtonY);
    GCAddButton(self, _leftShoulder, GCInputLeftShoulder); GCAddButton(self, _rightShoulder, GCInputRightShoulder);
    return self;
}
- (void)dealloc
{
    [_valueChangedHandler release]; [_dpad release]; [_buttonA release]; [_buttonB release];
    [_buttonX release]; [_buttonY release]; [_leftShoulder release]; [_rightShoulder release];
    [super dealloc];
}
- (GCController *)controller { return _controller; }
- (GCGamepadValueChangedHandler)valueChangedHandler { return _valueChangedHandler; }
- (void)setValueChangedHandler:(GCGamepadValueChangedHandler)handler
{
    if (_valueChangedHandler != handler) { [_valueChangedHandler release]; _valueChangedHandler = [handler copy]; }
}
- (GCControllerDirectionPad *)dpad { return _dpad; }
- (GCControllerButtonInput *)buttonA { return _buttonA; }
- (GCControllerButtonInput *)buttonB { return _buttonB; }
- (GCControllerButtonInput *)buttonX { return _buttonX; }
- (GCControllerButtonInput *)buttonY { return _buttonY; }
- (GCControllerButtonInput *)leftShoulder { return _leftShoulder; }
- (GCControllerButtonInput *)rightShoulder { return _rightShoulder; }
- (GCGamepadSnapshot *)saveSnapshot
{
    extern NSData *NSDataFromGCGamepadSnapShotDataV100(GCGamepadSnapShotDataV100 *data);
    GCGamepadSnapShotDataV100 data = {0};
    data.dpadX = _dpad.xAxis.value; data.dpadY = _dpad.yAxis.value;
    data.buttonA = _buttonA.value; data.buttonB = _buttonB.value;
    data.buttonX = _buttonX.value; data.buttonY = _buttonY.value;
    data.leftShoulder = _leftShoulder.value; data.rightShoulder = _rightShoulder.value;
    NSData *bytes = NSDataFromGCGamepadSnapShotDataV100(&data);
    return [[[GCGamepadSnapshot alloc] initWithController:_controller snapshotData:bytes] autorelease];
}
@end
