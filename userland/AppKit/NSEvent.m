/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * NSEvent: an input event. Events from the window server (FWSEvent) are
 * turned into NSEvents here; apps can also make their own. Which accessors
 * are valid for which event type, and the exception and description an
 * invalid one gives, are as measured on macOS 26.4.
 */
#import "AppKit_Finch.h"

#define MOUSE_TYPES                                                                                             \
    (NSEventMaskLeftMouseDown | NSEventMaskLeftMouseUp | NSEventMaskRightMouseDown | NSEventMaskRightMouseUp | \
     NSEventMaskMouseMoved | NSEventMaskLeftMouseDragged | NSEventMaskRightMouseDragged |                      \
     NSEventMaskOtherMouseDown | NSEventMaskOtherMouseUp | NSEventMaskOtherMouseDragged)
#define ENTER_EXIT (NSEventMaskMouseEntered | NSEventMaskMouseExited | NSEventMaskCursorUpdate)
#define KEY_TYPES (NSEventMaskKeyDown | NSEventMaskKeyUp)
#define OTHER_TYPES                                                                                 \
    (NSEventMaskAppKitDefined | NSEventMaskSystemDefined | NSEventMaskApplicationDefined | \
     NSEventMaskPeriodic)

@implementation NSEvent {
    NSEventType _type;
    NSPoint _location;
    NSEventModifierFlags _flags;
    NSTimeInterval _timestamp;
    NSInteger _windowNumber;
    NSWindow *_window;  /* not retained */
    NSInteger _eventNumber, _clickCount, _buttonNumber;
    float _pressure;
    CGFloat _deltaX, _deltaY, _deltaZ;
    BOOL _precise, _inverted;
    NSEventPhase _phase, _momentumPhase;
    NSString *_characters, *_unmodified;
    BOOL _typed; /* from the window server, not made by the app */
    BOOL _repeat;
    unsigned short _keyCode;
    short _subtype;
    NSInteger _data1, _data2;
    NSInteger _trackingNumber;
    void *_userData;
    NSTrackingArea *_trackingArea;
    NSPoint _screen;  /* from the window server: where on the screen (AppKit's coordinates) */
    BOOL _hasScreen;
}

static NSString *const typeNames[] = {
    [NSEventTypeLeftMouseDown] = @"LMouseDown", [NSEventTypeLeftMouseUp] = @"LMouseUp",
    [NSEventTypeRightMouseDown] = @"RMouseDown", [NSEventTypeRightMouseUp] = @"RMouseUp",
    [NSEventTypeMouseMoved] = @"MouseMoved", [NSEventTypeLeftMouseDragged] = @"LMouseDragged",
    [NSEventTypeRightMouseDragged] = @"RMouseDragged", [NSEventTypeMouseEntered] = @"MouseEntered",
    [NSEventTypeMouseExited] = @"MouseExited", [NSEventTypeKeyDown] = @"KeyDown", [NSEventTypeKeyUp] = @"KeyUp",
    [NSEventTypeFlagsChanged] = @"FlagsChanged", [NSEventTypeAppKitDefined] = @"Kitdefined",
    [NSEventTypeSystemDefined] = @"Sysdefined", [NSEventTypeApplicationDefined] = @"AppDefined",
    [NSEventTypePeriodic] = @"Periodic", [NSEventTypeCursorUpdate] = @"CursorUpdate",
    [NSEventTypeScrollWheel] = @"ScrollWheel", [NSEventTypeTabletPoint] = @"TabletPoint",
    [NSEventTypeTabletProximity] = @"TabletProximity", [NSEventTypeOtherMouseDown] = @"OtherMouseDown",
    [NSEventTypeOtherMouseUp] = @"OtherMouseUp", [NSEventTypeOtherMouseDragged] = @"OtherMouseDragged",
};

static NSString *
format_number(double v)
{
    if (v == floor(v) && fabs(v) < 1e15)
        return [NSString stringWithFormat:@"%.0f", v];
    return [NSString stringWithFormat:@"%g", v];
}

- (NSString *)description
{
    NSString *name = (NSUInteger)_type < sizeof typeNames / sizeof *typeNames && typeNames[_type]
                         ? typeNames[_type]
                         : [NSString stringWithFormat:@"%lu", (unsigned long)_type];
    NSMutableString *s = [NSMutableString
        stringWithFormat:@"NSEvent: type=%@ loc=(%@,%@) time=%.1f flags=%@ win=%p winNum=%ld ctxt=0x0", name,
                         format_number(_location.x), format_number(_location.y), _timestamp,
                         _flags ? [NSString stringWithFormat:@"0x%lx", (unsigned long)_flags] : @"0", _window,
                         (long)_windowNumber];
    NSEventMask m = NSEventMaskFromType(_type);
    if (m & MOUSE_TYPES) {
        [s appendFormat:@" evNum=%ld click=%ld buttonNumber=%ld pressure=%g", (long)_eventNumber, (long)_clickCount,
                        (long)_buttonNumber, _pressure];
        if (m & (NSEventMaskMouseMoved | NSEventMaskLeftMouseDragged | NSEventMaskRightMouseDragged |
                 NSEventMaskOtherMouseDragged))
            [s appendFormat:@" deltaX=%f deltaY=%f", _deltaX, _deltaY];
        [s appendFormat:@" deviceID:0x0 subtype=%d", _subtype];
    } else if (m & NSEventMaskFlagsChanged)
        [s appendFormat:@" keyCode=%u", _keyCode];
    else if (m & KEY_TYPES)
        [s appendFormat:@" chars=\"%@\" unmodchars=\"%@\" repeat=%d keyCode=%u", _characters ?: @"", _unmodified ?: @"",
                        _repeat, _keyCode];
    else if (m & OTHER_TYPES)
        [s appendFormat:@" subtype=%d data1=%ld data2=%ld", _subtype, (long)_data1, (long)_data2];
    else if (m & ENTER_EXIT)
        [s appendFormat:@" evNum=%ld trackNum=%lx userData=%p", (long)_eventNumber, (long)_trackingNumber, _userData];
    else if (_type == NSEventTypeScrollWheel)
        [s appendFormat:@" deltaX=%g deltaY=%g count:0 phase=%@ momentumPhase=%@", _deltaX, _deltaY,
                        _phase ? [NSString stringWithFormat:@"%lu", (unsigned long)_phase] : @"None",
                        _momentumPhase ? [NSString stringWithFormat:@"%lu", (unsigned long)_momentumPhase] : @"None"];
    return s;
}

static void
check(NSEvent *e, NSEventMask allowed)
{
    if (!(NSEventMaskFromType(e->_type) & allowed))
        [NSException raise:NSInternalInconsistencyException format:@"Invalid message sent to event \"%@\"", e];
}

static void
check_tablet(NSEvent *e, NSEventMask allowed, NSEventSubtype mouseSubtype)
{
    NSEventMask type = NSEventMaskFromType(e->_type);
    if ((type & allowed) || ((type & MOUSE_TYPES) && e->_subtype == mouseSubtype))
        return;
    [NSException raise:NSInternalInconsistencyException format:@"Invalid message sent to event \"%@\"", e];
}

static void
check_tablet_device(NSEvent *e)
{
    NSEventMask type = NSEventMaskFromType(e->_type);
    if ((type & (NSEventMaskTabletPoint | NSEventMaskTabletProximity)) ||
        ((type & MOUSE_TYPES) && (e->_subtype == NSEventSubtypeTabletPoint ||
                                  e->_subtype == NSEventSubtypeTabletProximity)))
        return;
    [NSException raise:NSInternalInconsistencyException format:@"Invalid message sent to event \"%@\"", e];
}

+ (NSEvent *)mouseEventWithType:(NSEventType)type location:(NSPoint)location modifierFlags:(NSEventModifierFlags)flags
                      timestamp:(NSTimeInterval)time windowNumber:(NSInteger)wNum
                        context:(NSGraphicsContext *)unusedPassNil eventNumber:(NSInteger)eNum
                     clickCount:(NSInteger)cNum pressure:(float)pressure
{
    if (!(NSEventMaskFromType(type) & MOUSE_TYPES))
        [NSException raise:NSInternalInconsistencyException
                    format:@"Invalid parameter not satisfying: _NSEventMask64FromType(type) & (MouseMask|NSEventMaskMouseMoved)"];
    NSEvent *e = [[[self alloc] init] autorelease];
    e->_type = type;
    e->_location = location;
    e->_flags = flags;
    e->_timestamp = time;
    e->_windowNumber = wNum;
    e->_window = FinchWindowForNumber(wNum);
    e->_eventNumber = eNum;
    e->_clickCount = cNum;
    e->_pressure = pressure;
    return e;
}

+ (NSEvent *)keyEventWithType:(NSEventType)type location:(NSPoint)location modifierFlags:(NSEventModifierFlags)flags
                    timestamp:(NSTimeInterval)time windowNumber:(NSInteger)wNum
                      context:(NSGraphicsContext *)unusedPassNil characters:(NSString *)keys
  charactersIgnoringModifiers:(NSString *)ukeys isARepeat:(BOOL)flag keyCode:(unsigned short)code
{
    if (!(NSEventMaskFromType(type) & (KEY_TYPES | NSEventMaskFlagsChanged)))
        [NSException raise:NSInternalInconsistencyException
                    format:@"Invalid parameter not satisfying: _NSEventMask64FromType(type) & (KeyMask|NSEventMaskFlagsChanged)"];
    NSEvent *e = [[[self alloc] init] autorelease];
    e->_type = type;
    e->_location = location;
    e->_flags = flags;
    e->_timestamp = time;
    e->_windowNumber = wNum;
    e->_window = FinchWindowForNumber(wNum);
    e->_characters = [keys copy];
    e->_unmodified = [ukeys copy];
    e->_repeat = flag;
    e->_keyCode = code;
    return e;
}

+ (NSEvent *)enterExitEventWithType:(NSEventType)type location:(NSPoint)location
                      modifierFlags:(NSEventModifierFlags)flags timestamp:(NSTimeInterval)time
                       windowNumber:(NSInteger)wNum context:(NSGraphicsContext *)unusedPassNil
                        eventNumber:(NSInteger)eNum trackingNumber:(NSInteger)tNum userData:(void *)data
{
    if (!(NSEventMaskFromType(type) & ENTER_EXIT))
        [NSException raise:NSInternalInconsistencyException
                    format:@"Invalid parameter not satisfying: _NSEventMask64FromType(type) & TrackingMask"];
    NSEvent *e = [[[self alloc] init] autorelease];
    e->_type = type;
    e->_location = location;
    e->_flags = flags;
    e->_timestamp = time;
    e->_windowNumber = wNum;
    e->_window = FinchWindowForNumber(wNum);
    e->_eventNumber = eNum;
    e->_trackingNumber = tNum;
    e->_userData = data;
    return e;
}

+ (NSEvent *)_finchEventWithType:(NSEventType)type area:(NSTrackingArea *)area location:(NSPoint)location of:(NSEvent *)event
                          window:(NSWindow *)window
{
    NSEvent *e = [self enterExitEventWithType:type location:location
                                modifierFlags:event ? [event modifierFlags] : [NSEvent modifierFlags]
                                    timestamp:event ? [event timestamp] : [NSProcessInfo processInfo].systemUptime
                                 windowNumber:[window windowNumber] context:nil eventNumber:0 trackingNumber:(NSInteger)area
                                     userData:(void *)[area userInfo]];
    e->_trackingArea = [area retain];
    return e;
}

+ (NSEvent *)otherEventWithType:(NSEventType)type location:(NSPoint)location modifierFlags:(NSEventModifierFlags)flags
                      timestamp:(NSTimeInterval)time windowNumber:(NSInteger)wNum
                        context:(NSGraphicsContext *)unusedPassNil subtype:(short)subtype data1:(NSInteger)d1
                          data2:(NSInteger)d2
{
    if (!(NSEventMaskFromType(type) & OTHER_TYPES))
        [NSException raise:NSInternalInconsistencyException
                    format:@"Invalid parameter not satisfying: _NSEventMask64FromType(type) & OtherMask"];
    NSEvent *e = [[[self alloc] init] autorelease];
    e->_type = type;
    e->_location = location;
    e->_flags = flags;
    e->_timestamp = time;
    e->_windowNumber = wNum;
    e->_window = FinchWindowForNumber(wNum);
    e->_subtype = subtype;
    e->_data1 = d1;
    e->_data2 = d2;
    return e;
}

/* What AppKit says where the layout says otherwise: Shift-Tab is a back tab, and Delete a DEL. */
static NSString *
key_characters(NSString *s, unsigned key, NSEventModifierFlags flags)
{
    if (key == 48 && (flags & NSEventModifierFlagShift) && [s isEqualToString:@"\t"])
        return @"\x19";
    return key == 51 && [s isEqualToString:@"\b"] ? @"\x7f" : s;
}

/* A Quartz event as an NSEvent: its location from the top-left of the main display
   to AppKit's screen coordinates, in no window. */
+ (NSEvent *)eventWithCGEvent:(CGEventRef)cgEvent
{
    if (!cgEvent)
        return nil;
    CGEventType t = CGEventGetType(cgEvent);
    CGPoint p = CGEventGetUnflippedLocation(cgEvent);
    NSEventModifierFlags flags = (NSEventModifierFlags)(CGEventGetFlags(cgEvent) & NSEventModifierFlagDeviceIndependentFlagsMask);
    NSTimeInterval time = (NSTimeInterval)CGEventGetTimestamp(cgEvent) / 1e9;
    if (t == kCGEventKeyDown || t == kCGEventKeyUp || t == kCGEventFlagsChanged) {
        UniChar u[20];
        UniCharCount n = 0;
        CGEventKeyboardGetUnicodeString(cgEvent, 20, &n, u);
        NSString *chars = [NSString stringWithCharacters:u length:n];
        unsigned short key = (unsigned short)CGEventGetIntegerValueField(cgEvent, kCGKeyboardEventKeycode);
        chars = key_characters(chars, key, flags);
        NSEventType type = t == kCGEventKeyDown ? NSEventTypeKeyDown : t == kCGEventKeyUp ? NSEventTypeKeyUp : NSEventTypeFlagsChanged;
        if (type == NSEventTypeFlagsChanged)
            return [self keyEventWithType:type location:p modifierFlags:flags timestamp:time windowNumber:0 context:nil
                               characters:@"" charactersIgnoringModifiers:@"" isARepeat:NO keyCode:key];
        return [self keyEventWithType:type location:p modifierFlags:flags timestamp:time windowNumber:0 context:nil
                           characters:chars charactersIgnoringModifiers:chars
                            isARepeat:CGEventGetIntegerValueField(cgEvent, kCGKeyboardEventAutorepeat) != 0
                              keyCode:key];
    }
    static const NSEventType mouse[] = {
        [kCGEventLeftMouseDown] = NSEventTypeLeftMouseDown,   [kCGEventLeftMouseUp] = NSEventTypeLeftMouseUp,
        [kCGEventRightMouseDown] = NSEventTypeRightMouseDown, [kCGEventRightMouseUp] = NSEventTypeRightMouseUp,
        [kCGEventMouseMoved] = NSEventTypeMouseMoved,         [kCGEventLeftMouseDragged] = NSEventTypeLeftMouseDragged,
        [kCGEventRightMouseDragged] = NSEventTypeRightMouseDragged,
        [kCGEventOtherMouseDown] = NSEventTypeOtherMouseDown, [kCGEventOtherMouseUp] = NSEventTypeOtherMouseUp,
        [kCGEventOtherMouseDragged] = NSEventTypeOtherMouseDragged,
    };
    if (t < sizeof mouse / sizeof *mouse && mouse[t]) {
        NSEvent *e = [self mouseEventWithType:mouse[t] location:p modifierFlags:flags timestamp:time windowNumber:0 context:nil
                                  eventNumber:(NSInteger)CGEventGetIntegerValueField(cgEvent, kCGMouseEventNumber)
                                   clickCount:(NSInteger)CGEventGetIntegerValueField(cgEvent, kCGMouseEventClickState)
                                     pressure:(float)CGEventGetDoubleValueField(cgEvent, kCGMouseEventPressure)];
        e->_buttonNumber = (NSInteger)CGEventGetIntegerValueField(cgEvent, kCGMouseEventButtonNumber);
        e->_deltaX = (CGFloat)CGEventGetDoubleValueField(cgEvent, kCGMouseEventDeltaX);
        e->_deltaY = (CGFloat)CGEventGetDoubleValueField(cgEvent, kCGMouseEventDeltaY);
        return e;
    }
    if (t == kCGEventScrollWheel) {
        NSEvent *e = [self otherEventWithType:NSEventTypeApplicationDefined location:p modifierFlags:flags timestamp:time
                                 windowNumber:0 context:nil subtype:0 data1:0 data2:0];
        e->_type = NSEventTypeScrollWheel;
        e->_deltaY = (CGFloat)CGEventGetDoubleValueField(cgEvent, kCGScrollWheelEventFixedPtDeltaAxis1);
        e->_deltaX = (CGFloat)CGEventGetDoubleValueField(cgEvent, kCGScrollWheelEventFixedPtDeltaAxis2);
        return e;
    }
    return nil;
}

+ (NSEvent *)eventWithEventRef:(const void *)eventRef
{
    return nil;
}

- (void)dealloc
{
    [_characters release];
    [_unmodified release];
    [_trackingArea release];
    [super dealloc];
}

- (id)copyWithZone:(NSZone *)zone
{
    NSEvent *e = NSCopyObject(self, 0, zone);
    [e->_characters retain];
    [e->_unmodified retain];
    [e->_trackingArea retain];
    return e;
}

- (NSEventType)type { return _type; }
- (NSEventModifierFlags)modifierFlags { return _flags; }
- (NSTimeInterval)timestamp { return _timestamp; }
- (NSWindow *)window { return _window; }
- (NSInteger)windowNumber { return _windowNumber; }
- (NSGraphicsContext *)context { return nil; }
- (NSPoint)locationInWindow { return _location; }
- (CGFloat)deltaX { return _deltaX; }
- (CGFloat)deltaY { return _deltaY; }
- (CGFloat)deltaZ { return _deltaZ; }
- (NSInteger)buttonNumber { return _buttonNumber; }
- (NSEventPhase)momentumPhase { return _momentumPhase; }
/* A Quartz event for this one, made once and kept with it. */
static char cg_event_key;

- (CGEventRef)CGEvent
{
    id kept = objc_getAssociatedObject(self, &cg_event_key);
    if (kept)
        return (CGEventRef)kept;
    NSPoint screen = _hasScreen ? _screen : _window ? [_window convertPointToScreen:_location] : _location;
    CGFloat height = NSMaxY([[[NSScreen screens] firstObject] frame]);
    CGPoint top = CGPointMake(screen.x, height - screen.y);
    CGEventRef e = NULL;
    switch (_type) {
    case NSEventTypeKeyDown:
    case NSEventTypeKeyUp:
    case NSEventTypeFlagsChanged: {
        e = CGEventCreateKeyboardEvent(NULL, _keyCode, _type != NSEventTypeKeyUp);
        CGEventSetType(e, _type == NSEventTypeKeyDown ? kCGEventKeyDown : _type == NSEventTypeKeyUp ? kCGEventKeyUp : kCGEventFlagsChanged);
        if (_characters.length) {
            UniChar u[20];
            NSUInteger n = MIN(_characters.length, 20u);
            [_characters getCharacters:u range:NSMakeRange(0, n)];
            CGEventKeyboardSetUnicodeString(e, n, u);
        }
        CGEventSetIntegerValueField(e, kCGKeyboardEventAutorepeat, _repeat);
        break;
    }
    case NSEventTypeScrollWheel:
        e = CGEventCreateScrollWheelEvent(NULL, kCGScrollEventUnitPixel, 2, (int32_t)lround(_deltaY * 10), (int32_t)lround(_deltaX * 10));
        CGEventSetDoubleValueField(e, kCGScrollWheelEventFixedPtDeltaAxis1, _deltaY);
        CGEventSetDoubleValueField(e, kCGScrollWheelEventFixedPtDeltaAxis2, _deltaX);
        break;
    default: {
        static const struct {
            NSEventType ns;
            CGEventType cg;
        } map[] = {
            {NSEventTypeLeftMouseDown, kCGEventLeftMouseDown},   {NSEventTypeLeftMouseUp, kCGEventLeftMouseUp},
            {NSEventTypeRightMouseDown, kCGEventRightMouseDown}, {NSEventTypeRightMouseUp, kCGEventRightMouseUp},
            {NSEventTypeMouseMoved, kCGEventMouseMoved},         {NSEventTypeLeftMouseDragged, kCGEventLeftMouseDragged},
            {NSEventTypeRightMouseDragged, kCGEventRightMouseDragged},
            {NSEventTypeOtherMouseDown, kCGEventOtherMouseDown}, {NSEventTypeOtherMouseUp, kCGEventOtherMouseUp},
            {NSEventTypeOtherMouseDragged, kCGEventOtherMouseDragged},
        };
        for (size_t i = 0; i < sizeof map / sizeof *map; i++)
            if (map[i].ns == _type) {
                e = CGEventCreateMouseEvent(NULL, map[i].cg, top, (CGMouseButton)_buttonNumber);
                CGEventSetIntegerValueField(e, kCGMouseEventClickState, _clickCount);
                CGEventSetDoubleValueField(e, kCGMouseEventDeltaX, _deltaX);
                CGEventSetDoubleValueField(e, kCGMouseEventDeltaY, _deltaY);
            }
        if (!e)
            e = CGEventCreate(NULL);
    }
    }
    CGEventSetLocation(e, top);
    CGEventSetFlags(e, (CGEventFlags)_flags);
    CGEventSetTimestamp(e, (CGEventTimestamp)(_timestamp * 1e9));
    objc_setAssociatedObject(self, &cg_event_key, (id)e, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    CFRelease(e);
    return e;
}
- (const void *)eventRef { return [self CGEvent]; }
- (NSEventMask)associatedEventsMask { check(self, MOUSE_TYPES); return 0; }
- (BOOL)isSwipeTrackingFromScrollEventsEnabled { return NO; }

- (NSEventSubtype)subtype
{
    check(self, MOUSE_TYPES | OTHER_TYPES | NSEventMaskScrollWheel | NSEventMaskTabletPoint |
                    NSEventMaskTabletProximity);
    return _subtype;
}

- (NSInteger)data1
{
    check(self, OTHER_TYPES);
    return _data1;
}

- (NSInteger)data2
{
    check(self, OTHER_TYPES);
    return _data2;
}

- (NSString *)characters
{
    check(self, KEY_TYPES);
    return _characters;
}

- (NSString *)charactersIgnoringModifiers
{
    check(self, KEY_TYPES);
    return _unmodified;
}

- (NSString *)charactersByApplyingModifiers:(NSEventModifierFlags)modifiers
{
    check(self, KEY_TYPES);
    NSString *s = _unmodified;
    if (modifiers & NSEventModifierFlagShift)
        return [s uppercaseString];
    return s;
}

- (BOOL)isARepeat
{
    check(self, KEY_TYPES);
    return _repeat;
}

- (unsigned short)keyCode
{
    check(self, KEY_TYPES | NSEventMaskFlagsChanged);
    return _keyCode;
}

- (NSInteger)clickCount
{
    check(self, MOUSE_TYPES);
    return _clickCount;
}

- (float)pressure
{
    check(self, MOUSE_TYPES | NSEventMaskTabletPoint | NSEventMaskPressure);
    return _pressure;
}

- (NSInteger)eventNumber
{
    check(self, MOUSE_TYPES | ENTER_EXIT);
    return _eventNumber;
}

- (NSInteger)trackingNumber
{
    check(self, ENTER_EXIT);
    return _trackingNumber;
}

- (void *)userData
{
    check(self, ENTER_EXIT);
    return _userData;
}

- (NSTrackingArea *)trackingArea
{
    check(self, ENTER_EXIT);
    return _trackingArea;
}

- (CGFloat)scrollingDeltaX
{
    check(self, NSEventMaskScrollWheel);
    return _deltaX;
}

- (CGFloat)scrollingDeltaY
{
    check(self, NSEventMaskScrollWheel);
    return _deltaY;
}

- (BOOL)hasPreciseScrollingDeltas
{
    check(self, ~(NSEventMask)(ENTER_EXIT | KEY_TYPES | NSEventMaskFlagsChanged));
    return _precise;
}

- (NSEventPhase)phase
{
    check(self, NSEventMaskScrollWheel | NSEventMaskMagnify | NSEventMaskRotate | NSEventMaskSwipe |
                    NSEventMaskSmartMagnify | NSEventMaskGesture);
    return _phase;
}

- (BOOL)isDirectionInvertedFromDevice
{
    check(self, NSEventMaskScrollWheel);
    return _inverted;
}

- (NSInteger)absoluteX { check_tablet(self, NSEventMaskTabletPoint, NSEventSubtypeTabletPoint); return 0; }
- (NSInteger)absoluteY { check_tablet(self, NSEventMaskTabletPoint, NSEventSubtypeTabletPoint); return 0; }
- (NSInteger)absoluteZ { check_tablet(self, NSEventMaskTabletPoint, NSEventSubtypeTabletPoint); return 0; }
- (NSEventButtonMask)buttonMask { check_tablet(self, NSEventMaskTabletPoint, NSEventSubtypeTabletPoint); return 0; }
- (NSPoint)tilt { check_tablet(self, NSEventMaskTabletPoint, NSEventSubtypeTabletPoint); return NSZeroPoint; }
- (float)tangentialPressure { check_tablet(self, NSEventMaskTabletPoint, NSEventSubtypeTabletPoint); return 0; }
- (float)rotation
{
    check_tablet(self, NSEventMaskTabletPoint | NSEventMaskRotate, NSEventSubtypeTabletPoint);
    return 0;
}
- (id)vendorDefined { check_tablet(self, NSEventMaskTabletPoint, NSEventSubtypeTabletPoint); return nil; }
- (CGFloat)magnification { check(self, NSEventMaskMagnify); return 0; }
- (NSInteger)stage { check(self, NSEventMaskPressure); return 0; }
- (CGFloat)stageTransition { check(self, NSEventMaskPressure); return 0; }
- (NSPressureBehavior)pressureBehavior { check(self, NSEventMaskPressure); return NSPressureBehaviorPrimaryDefault; }
- (NSUInteger)deviceID { check_tablet_device(self); return 0; }
- (NSUInteger)vendorID { check_tablet(self, NSEventMaskTabletProximity, NSEventSubtypeTabletProximity); return 0; }
- (NSUInteger)tabletID { check_tablet(self, NSEventMaskTabletProximity, NSEventSubtypeTabletProximity); return 0; }
- (NSUInteger)pointingDeviceID { check_tablet(self, NSEventMaskTabletProximity, NSEventSubtypeTabletProximity); return 0; }
- (NSUInteger)systemTabletID { check_tablet(self, NSEventMaskTabletProximity, NSEventSubtypeTabletProximity); return 0; }
- (NSUInteger)vendorPointingDeviceType { check_tablet(self, NSEventMaskTabletProximity, NSEventSubtypeTabletProximity); return 0; }
- (NSUInteger)pointingDeviceSerialNumber { check_tablet(self, NSEventMaskTabletProximity, NSEventSubtypeTabletProximity); return 0; }
- (unsigned long long)uniqueID { check_tablet(self, NSEventMaskTabletProximity, NSEventSubtypeTabletProximity); return 0; }
- (NSUInteger)capabilityMask { check_tablet(self, NSEventMaskTabletProximity, NSEventSubtypeTabletProximity); return 0; }
- (NSPointingDeviceType)pointingDeviceType { check_tablet(self, NSEventMaskTabletProximity, NSEventSubtypeTabletProximity); return NSPointingDeviceTypeUnknown; }
- (BOOL)isEnteringProximity { check_tablet(self, NSEventMaskTabletProximity, NSEventSubtypeTabletProximity); return NO; }

#pragma mark - State outside events

static BOOL mouse_coalescing_enabled;
static NSEventModifierFlags current_flags;
static NSPoint current_mouse;  /* screen coordinates, AppKit's: y up from the main screen's bottom */
static NSUInteger current_buttons;

void
FinchEventNoteModifiers(NSEventModifierFlags flags, NSPoint mouse, NSUInteger buttons)
{
    current_flags = flags;
    current_mouse = mouse;
    current_buttons = buttons;
}

/* Where the cursor is now (the window server's, as Apple's asks the HID system), in
   AppKit's coordinates; the last event's place if the server can't be asked. */
+ (NSPoint)mouseLocation
{
    FWSInputState st;
    NSScreen *primary = [[NSScreen screens] firstObject];
    if (!primary || !FWSGetInputState(&st))
        return current_mouse;
    return NSMakePoint(st.x, NSMaxY([primary frame]) - st.y);
}
+ (NSEventModifierFlags)modifierFlags { return current_flags; }
+ (NSUInteger)pressedMouseButtons { return current_buttons; }
+ (NSTimeInterval)doubleClickInterval { return 0.5; }
+ (NSTimeInterval)keyRepeatDelay { return 0.5; }
+ (NSTimeInterval)keyRepeatInterval { return 1.0 / 12; }
+ (BOOL)isMouseCoalescingEnabled { return mouse_coalescing_enabled; }
+ (void)setMouseCoalescingEnabled:(BOOL)flag { mouse_coalescing_enabled = flag; }
+ (BOOL)isSwipeTrackingFromScrollEventsEnabled { return YES; }

#pragma mark - Monitors and periodic events

static NSMutableArray *local_monitors;

+ (id)addLocalMonitorForEventsMatchingMask:(NSEventMask)mask handler:(NSEvent *(^)(NSEvent *))block
{
    if (!local_monitors)
        local_monitors = [[NSMutableArray alloc] init];
    NSArray *monitor = @[ @(mask), [[block copy] autorelease] ];
    [local_monitors addObject:monitor];
    return monitor;
}

+ (id)addGlobalMonitorForEventsMatchingMask:(NSEventMask)mask handler:(void (^)(NSEvent *))block
{
    /* Events for other apps aren't delivered to this one on Finch (yet). */
    return @[ @(mask), [[block copy] autorelease] ];
}

+ (void)removeMonitor:(id)eventMonitor
{
    [local_monitors removeObjectIdenticalTo:eventMonitor];
}

/* Local monitors see an event before it is dispatched, and may change or swallow it. */
FINCH_PRIVATE NSEvent *
FinchEventApplyLocalMonitors(NSEvent *event)
{
    for (NSArray *monitor in [[local_monitors copy] autorelease]) {
        if (!event)
            break;
        if ([monitor[0] unsignedLongLongValue] & NSEventMaskFromType([event type])) {
            NSEvent *(^handler)(NSEvent *) = monitor[1];
            event = handler(event);
        }
    }
    return event;
}

static NSTimer *periodic;

+ (void)startPeriodicEventsAfterDelay:(NSTimeInterval)delay withPeriod:(NSTimeInterval)period
{
    if (periodic)
        [NSException raise:NSInternalInconsistencyException format:@"Periodic events are already being generated"];
    periodic = [[NSTimer alloc] initWithFireDate:[NSDate dateWithTimeIntervalSinceNow:delay] interval:period
                                          target:self selector:@selector(_finchPeriodic:) userInfo:nil
                                         repeats:YES];
    [[NSRunLoop currentRunLoop] addTimer:periodic forMode:NSDefaultRunLoopMode];
    [[NSRunLoop currentRunLoop] addTimer:periodic forMode:NSEventTrackingRunLoopMode];
    [[NSRunLoop currentRunLoop] addTimer:periodic forMode:NSModalPanelRunLoopMode];
}

+ (void)_finchPeriodic:(NSTimer *)timer
{
    NSEvent *e = [self otherEventWithType:NSEventTypePeriodic location:NSZeroPoint modifierFlags:current_flags
                                timestamp:[[NSProcessInfo processInfo] systemUptime] windowNumber:0 context:nil
                                  subtype:0 data1:0 data2:0];
    [NSApp postEvent:e atStart:NO];
}

+ (void)stopPeriodicEvents
{
    [periodic invalidate];
    [periodic release];
    periodic = nil;
}

#pragma mark - From the window server

static NSEventModifierFlags
modifiers_from_cg(uint64_t flags)
{
    /* CGEventFlags and NSEventModifierFlags share their device-independent bits. */
    return (NSEventModifierFlags)flags;
}

BOOL
FinchEventIsTyped(NSEvent *event)
{
    return event->_typed;
}

NSEvent *
FinchEventFromServer(const FWSEvent *e, NSWindow *window)
{
    NSEventType type = (NSEventType)e->type;
    NSEventModifierFlags flags = modifiers_from_cg(e->modifiers);
    NSInteger number = [window windowNumber];
    /* Window coordinates: points from the frame's bottom left, y up. */
    NSPoint loc = window ? NSMakePoint(e->x, [window frame].size.height - e->y) : NSZeroPoint;
    if (!window) {
        NSRect screen = [[[NSScreen screens] firstObject] frame];
        loc = NSMakePoint(e->screen_x, screen.size.height - e->screen_y);
    }
    NSEvent *ev = nil;
    switch (type) {
    case NSEventTypeKeyDown:
    case NSEventTypeKeyUp:
    case NSEventTypeFlagsChanged: {
        NSString *chars = [NSString stringWithCharacters:e->characters length:MIN(e->length, 8)];
        NSUInteger un = 0;
        while (un < 8 && e->unmodified[un])
            un++;
        /* (a dead key has no characters, but the ones without its modifiers) */
        NSString *unmod = [NSString stringWithCharacters:e->unmodified length:e->length ? MIN(un, e->length) : un];
        if (type == NSEventTypeFlagsChanged)
            chars = unmod = @"";
        ev = [NSEvent keyEventWithType:type location:loc modifierFlags:flags timestamp:e->timestamp
                          windowNumber:number context:nil characters:key_characters(chars, e->key_code, flags)
           charactersIgnoringModifiers:key_characters(unmod, e->key_code, flags)
                             isARepeat:e->is_repeat != 0 keyCode:(unsigned short)e->key_code];
        ev->_typed = YES;
        break;
    }
    case NSEventTypeScrollWheel: {
        ev = [[[NSEvent alloc] init] autorelease];
        ev->_type = type;
        ev->_location = loc;
        ev->_flags = flags;
        ev->_timestamp = e->timestamp;
        ev->_windowNumber = number;
        ev->_window = window;
        ev->_deltaX = e->delta_x;
        ev->_deltaY = e->delta_y;
        ev->_precise = YES;
        break;
    }
    default:
        if (!(NSEventMaskFromType(type) & MOUSE_TYPES))
            return nil;
        ev = [NSEvent mouseEventWithType:type location:loc modifierFlags:flags timestamp:e->timestamp
                            windowNumber:number context:nil eventNumber:0 clickCount:(NSInteger)e->click_count
                                pressure:(type == NSEventTypeLeftMouseDown || type == NSEventTypeLeftMouseDragged) ? 1 : 0];
        ev->_buttonNumber = (NSInteger)e->button;
        ev->_deltaX = e->delta_x;
        ev->_deltaY = e->delta_y;
        break;
    }
    ev->_window = window;
    NSRect screen = [[NSScreen mainScreen] frame];
    ev->_screen = NSMakePoint(e->screen_x, NSMaxY(screen) - e->screen_y);
    ev->_hasScreen = YES;
    return ev;
}

/* Where an event happened on the screen: as the server saw it, else from its window's frame now. */
NSPoint
FinchEventScreenLocation(NSEvent *e)
{
    if (e->_hasScreen)
        return e->_screen;
    return e->_window ? [e->_window convertPointToScreen:e->_location] : e->_location;
}

@end
