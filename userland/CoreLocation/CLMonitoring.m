/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * CoreLocation's newer half: conditions and the monitors that watch them, live updates,
 * and beacons. The conditions, beacon constraints and regions are values and work in
 * full. Monitors keep what they are given, for as long as the program runs, and live
 * updates start; but with no positioning (see CoreLocation.m) what both have to tell is
 * that Location Services are off.
 */
#import <CoreLocation/CoreLocation.h>
#import <Foundation/Foundation.h>

#pragma clang diagnostic ignored "-Wdeprecated-declarations"

@interface NSObject (FinchCLInit)
- (instancetype)_finchInit __attribute__((objc_method_family(init)));
@end

/* --- conditions --- */

@implementation CLCondition
+ (BOOL)supportsSecureCoding { return YES; }
- (id)copyWithZone:(NSZone *)zone { return self; }
- (void)encodeWithCoder:(NSCoder *)coder {}
- (instancetype)initWithCoder:(NSCoder *)coder { return [super init]; }
@end

static NSString *const LatitudeKey = @"kCircularGeographicConditionCodingKeyCenterLatitude";
static NSString *const LongitudeKey = @"kCircularGeographicConditionCodingKeyCenterLongitude";
static NSString *const RadiusKey = @"kCircularGeographicConditionCodingKeyRadius";

@implementation CLCircularGeographicCondition {
    CLLocationCoordinate2D _center;
    CLLocationDistance _radius;
}
+ (BOOL)supportsSecureCoding { return YES; }
- (instancetype)initWithCenter:(CLLocationCoordinate2D)center radius:(CLLocationDistance)radius
{
    if ((self = [super _finchInit])) {
        _center = center;
        _radius = radius;
    }
    return self;
}
- (CLLocationCoordinate2D)center { return _center; }
- (CLLocationDistance)radius { return _radius; }
- (void)encodeWithCoder:(NSCoder *)coder
{
    [coder encodeDouble:_center.latitude forKey:LatitudeKey];
    [coder encodeDouble:_center.longitude forKey:LongitudeKey];
    [coder encodeDouble:_radius forKey:RadiusKey];
}
- (instancetype)initWithCoder:(NSCoder *)coder
{
    return [self initWithCenter:CLLocationCoordinate2DMake([coder decodeDoubleForKey:LatitudeKey], [coder decodeDoubleForKey:LongitudeKey])
                         radius:[coder decodeDoubleForKey:RadiusKey]];
}
- (BOOL)isEqual:(id)other
{
    if (![other isKindOfClass:[CLCircularGeographicCondition class]])
        return NO;
    CLCircularGeographicCondition *o = other;
    return _center.latitude == o->_center.latitude && _center.longitude == o->_center.longitude && _radius == o->_radius;
}
- (NSUInteger)hash { return @(_center.latitude).hash ^ @(_center.longitude).hash * 31 ^ @(_radius).hash * 961; }
- (NSString *)description
{
    return [NSString stringWithFormat:@"%@(center:<%+.8f, %+.8f>, radius: %.2fm)", NSStringFromClass([self class]), _center.latitude,
                                      _center.longitude, _radius];
}
@end

static NSString *const UUIDKey = @"kCLBeaconIdentityConstraintUUID";
static NSString *const MajorKey = @"kCLBeaconIdentityConstraintMajor";
static NSString *const MinorKey = @"kCLBeaconIdentityConstraintMinor";

static BOOL
same(id a, id b)
{
    return a == b || [a isEqual:b];
}

@implementation CLBeaconIdentityCondition {
    NSUUID *_uuid;
    NSNumber *_major, *_minor;
}
+ (BOOL)supportsSecureCoding { return YES; }
- (instancetype)_finchInitWithUUID:(NSUUID *)uuid major:(NSNumber *)major minor:(NSNumber *)minor __attribute__((objc_method_family(init)))
{
    if ((self = [super _finchInit])) {
        _uuid = [uuid copy];
        _major = major;
        _minor = minor;
    }
    return self;
}
- (instancetype)initWithUUID:(NSUUID *)uuid { return [self _finchInitWithUUID:uuid major:nil minor:nil]; }
- (instancetype)initWithUUID:(NSUUID *)uuid major:(CLBeaconMajorValue)major { return [self _finchInitWithUUID:uuid major:@(major) minor:nil]; }
- (instancetype)initWithUUID:(NSUUID *)uuid major:(CLBeaconMajorValue)major minor:(CLBeaconMinorValue)minor
{
    return [self _finchInitWithUUID:uuid major:@(major) minor:@(minor)];
}
- (NSUUID *)UUID { return _uuid; }
- (NSNumber *)major { return _major; }
- (NSNumber *)minor { return _minor; }
- (void)encodeWithCoder:(NSCoder *)coder
{
    [coder encodeObject:_uuid forKey:UUIDKey];
    [coder encodeObject:_major forKey:MajorKey];
    [coder encodeObject:_minor forKey:MinorKey];
}
- (instancetype)initWithCoder:(NSCoder *)coder
{
    return [self _finchInitWithUUID:[coder decodeObjectOfClass:[NSUUID class] forKey:UUIDKey]
                              major:[coder decodeObjectOfClass:[NSNumber class] forKey:MajorKey]
                              minor:[coder decodeObjectOfClass:[NSNumber class] forKey:MinorKey]];
}
- (BOOL)isEqual:(id)other
{
    if (![other isKindOfClass:[CLBeaconIdentityCondition class]])
        return NO;
    CLBeaconIdentityCondition *o = other;
    return same(_uuid, o->_uuid) && same(_major, o->_major) && same(_minor, o->_minor);
}
- (NSUInteger)hash { return _uuid.hash ^ _major.hash * 31 ^ _minor.hash * 961; }
- (NSString *)description
{
    return [NSString stringWithFormat:@"CLBeaconIdentityCondition (uuid:%@, major:%@, minor:%@)", _uuid.UUIDString, _major, _minor];
}
@end

@implementation CLBeaconIdentityConstraint
+ (BOOL)supportsSecureCoding { return YES; }
@end

/* --- beacons --- */

@interface CLRegion (FinchDesignated)
- (instancetype)initCircularRegionWithCenter:(CLLocationCoordinate2D)center radius:(CLLocationDistance)radius identifier:(NSString *)identifier;
@end

@implementation CLBeaconRegion {
    CLBeaconIdentityConstraint *_constraint;
}
@synthesize notifyEntryStateOnDisplay = _notifyEntryStateOnDisplay;
+ (BOOL)supportsSecureCoding { return YES; }
- (instancetype)initWithBeaconIdentityConstraint:(CLBeaconIdentityConstraint *)constraint identifier:(NSString *)identifier
{
    if ((self = [super initCircularRegionWithCenter:kCLLocationCoordinate2DInvalid radius:0 identifier:identifier]))
        _constraint = [constraint copy];
    return self;
}
- (instancetype)initWithUUID:(NSUUID *)uuid identifier:(NSString *)identifier
{
    return [self initWithBeaconIdentityConstraint:[[CLBeaconIdentityConstraint alloc] initWithUUID:uuid] identifier:identifier];
}
- (instancetype)initWithUUID:(NSUUID *)uuid major:(CLBeaconMajorValue)major identifier:(NSString *)identifier
{
    return [self initWithBeaconIdentityConstraint:[[CLBeaconIdentityConstraint alloc] initWithUUID:uuid major:major] identifier:identifier];
}
- (instancetype)initWithUUID:(NSUUID *)uuid major:(CLBeaconMajorValue)major minor:(CLBeaconMinorValue)minor identifier:(NSString *)identifier
{
    return [self initWithBeaconIdentityConstraint:[[CLBeaconIdentityConstraint alloc] initWithUUID:uuid major:major minor:minor] identifier:identifier];
}
- (instancetype)initWithProximityUUID:(NSUUID *)uuid identifier:(NSString *)identifier { return [self initWithUUID:uuid identifier:identifier]; }
- (instancetype)initWithProximityUUID:(NSUUID *)uuid major:(CLBeaconMajorValue)major identifier:(NSString *)identifier
{
    return [self initWithUUID:uuid major:major identifier:identifier];
}
- (instancetype)initWithProximityUUID:(NSUUID *)uuid major:(CLBeaconMajorValue)major minor:(CLBeaconMinorValue)minor identifier:(NSString *)identifier
{
    return [self initWithUUID:uuid major:major minor:minor identifier:identifier];
}
- (CLBeaconIdentityConstraint *)beaconIdentityConstraint { return _constraint; }
- (NSUUID *)UUID { return _constraint.UUID; }
- (NSUUID *)proximityUUID { return _constraint.UUID; }
- (NSNumber *)major { return _constraint.major; }
- (NSNumber *)minor { return _constraint.minor; }

/* What a Mac advertises to be such a beacon: the identity, then the strength at a metre. */
- (NSMutableDictionary<NSString *, id> *)peripheralDataWithMeasuredPower:(NSNumber *)measuredPower
{
    struct {
        uuid_t uuid;
        uint16_t major, minor;
        int8_t power;
    } __attribute__((packed)) advertisement;
    [self.UUID getUUIDBytes:advertisement.uuid];
    advertisement.major = CFSwapInt16HostToBig(self.major.unsignedShortValue);
    advertisement.minor = CFSwapInt16HostToBig(self.minor.unsignedShortValue);
    advertisement.power = measuredPower ? measuredPower.charValue : -59;
    return [NSMutableDictionary dictionaryWithObject:[NSData dataWithBytes:&advertisement length:sizeof advertisement]
                                              forKey:@"kCBAdvDataAppleBeaconKey"];
}
- (void)encodeWithCoder:(NSCoder *)coder
{
    [super encodeWithCoder:coder];
    [coder encodeObject:_constraint forKey:@"beaconIdentityConstraint"];
    [coder encodeBool:self.notifyEntryStateOnDisplay forKey:@"notifyEntryStateOnDisplay"];
}
- (instancetype)initWithCoder:(NSCoder *)coder
{
    if ((self = [super initWithCoder:coder])) {
        _constraint = [coder decodeObjectOfClass:[CLBeaconIdentityConstraint class] forKey:@"beaconIdentityConstraint"];
        _notifyEntryStateOnDisplay = [coder decodeBoolForKey:@"notifyEntryStateOnDisplay"];
    }
    return self;
}
- (NSString *)description
{
    return [NSString stringWithFormat:@"%@ (identifier:'%@', uuid:%@, major:%@, minor:%@)", NSStringFromClass([self class]), self.identifier,
                                      self.UUID.UUIDString, self.major, self.minor];
}
@end

/* (Nothing ranges, so nothing makes one but a program that decodes one.) */
@implementation CLBeacon {
    NSDate *_timestamp;
    CLBeaconIdentityCondition *_identity;
    CLProximity _proximity;
    CLLocationAccuracy _accuracy;
    NSInteger _rssi;
}
+ (BOOL)supportsSecureCoding { return YES; }
- (NSDate *)timestamp { return _timestamp; }
- (NSUUID *)UUID { return _identity.UUID; }
- (NSUUID *)proximityUUID { return _identity.UUID; }
- (NSNumber *)major { return _identity.major; }
- (NSNumber *)minor { return _identity.minor; }
- (CLProximity)proximity { return _proximity; }
- (CLLocationAccuracy)accuracy { return _accuracy; }
- (NSInteger)rssi { return _rssi; }
- (id)copyWithZone:(NSZone *)zone { return self; }
- (void)encodeWithCoder:(NSCoder *)coder
{
    [coder encodeObject:_timestamp forKey:@"timestamp"];
    [coder encodeObject:_identity forKey:@"identity"];
    [coder encodeInteger:_proximity forKey:@"proximity"];
    [coder encodeDouble:_accuracy forKey:@"accuracy"];
    [coder encodeInteger:_rssi forKey:@"rssi"];
}
- (instancetype)initWithCoder:(NSCoder *)coder
{
    if ((self = [super init])) {
        _timestamp = [coder decodeObjectOfClass:[NSDate class] forKey:@"timestamp"];
        _identity = [coder decodeObjectOfClass:[CLBeaconIdentityCondition class] forKey:@"identity"];
        _proximity = [coder decodeIntegerForKey:@"proximity"];
        _accuracy = [coder decodeDoubleForKey:@"accuracy"];
        _rssi = [coder decodeIntegerForKey:@"rssi"];
    }
    return self;
}
@end

/* --- live updates --- */

@implementation CLUpdate
- (BOOL)authorizationDenied { return YES; }
- (BOOL)authorizationDeniedGlobally { return YES; }
- (BOOL)authorizationRestricted { return NO; }
- (BOOL)isStationary { return NO; }
- (BOOL)stationary { return NO; }
- (BOOL)insufficientlyInUse { return NO; }
- (BOOL)locationUnavailable { return NO; }
- (BOOL)accuracyLimited { return NO; }
- (BOOL)serviceSessionRequired { return NO; }
- (BOOL)authorizationRequestInProgress { return NO; }
- (CLLocation *)location { return nil; }
@end

@implementation CLLocationUpdater {
    dispatch_queue_t _queue;
    void (^_handler)(CLUpdate *);
    BOOL _told;
}
+ (instancetype)liveUpdaterWithQueue:(dispatch_queue_t)queue handler:(void (^)(CLUpdate *))handler
{
    return [self liveUpdaterWithConfiguration:CLLiveUpdateConfigurationDefault queue:queue handler:handler];
}
+ (instancetype)liveUpdaterWithConfiguration:(CLLiveUpdateConfiguration)configuration
                                       queue:(dispatch_queue_t)queue
                                     handler:(void (^)(CLUpdate *))handler
{
    CLLocationUpdater *updater = [[self alloc] _finchInit];
    updater->_queue = queue;
    updater->_handler = [handler copy];
    return updater;
}
/* One update says why no others will follow. */
- (void)resume
{
    @synchronized(self) {
        if (_told || !_handler)
            return;
        _told = YES;
    }
    dispatch_async(_queue, ^{
      void (^handler)(CLUpdate *);
      @synchronized(self) {
          handler = self->_handler;
      }
      if (handler)
          handler([[CLUpdate alloc] init]);
    });
}
- (void)pause {}
- (void)invalidate
{
    @synchronized(self) {
        _handler = nil;
    }
}
@end

/* --- monitors --- */

@interface CLMonitoringEvent ()
- (instancetype)_finchInitWithIdentifier:(NSString *)identifier state:(CLMonitoringState)state date:(NSDate *)date
    __attribute__((objc_method_family(init)));
@end

@implementation CLMonitoringEvent {
    NSString *_identifier;
    CLMonitoringState _state;
    NSDate *_date;
}
+ (BOOL)supportsSecureCoding { return YES; }
- (instancetype)_finchInitWithIdentifier:(NSString *)identifier state:(CLMonitoringState)state date:(NSDate *)date
{
    if ((self = [super init])) {
        _identifier = [identifier copy];
        _state = state;
        _date = date;
    }
    return self;
}
- (NSString *)identifier { return _identifier; }
- (CLCondition *)refinement { return nil; }
- (CLMonitoringState)state { return _state; }
- (NSDate *)date { return _date; }
- (BOOL)authorizationDenied { return YES; }
- (BOOL)authorizationDeniedGlobally { return YES; }
- (BOOL)authorizationRestricted { return NO; }
- (BOOL)insufficientlyInUse { return NO; }
- (BOOL)accuracyLimited { return NO; }
- (BOOL)conditionUnsupported { return NO; }
- (BOOL)conditionLimitExceeded { return NO; }
- (BOOL)persistenceUnavailable { return NO; }
- (BOOL)serviceSessionRequired { return NO; }
- (BOOL)authorizationRequestInProgress { return NO; }
- (void)encodeWithCoder:(NSCoder *)coder
{
    [coder encodeObject:_identifier forKey:@"identifier"];
    [coder encodeInteger:(NSInteger)_state forKey:@"state"];
    [coder encodeObject:_date forKey:@"date"];
}
- (instancetype)initWithCoder:(NSCoder *)coder
{
    return [self _finchInitWithIdentifier:[coder decodeObjectOfClass:[NSString class] forKey:@"identifier"]
                                    state:(CLMonitoringState)[coder decodeIntegerForKey:@"state"]
                                     date:[coder decodeObjectOfClass:[NSDate class] forKey:@"date"]];
}
@end

@implementation CLMonitoringRecord {
    CLCondition *_condition;
    CLMonitoringEvent *_lastEvent;
}
+ (BOOL)supportsSecureCoding { return YES; }
- (instancetype)_finchInitWithCondition:(CLCondition *)condition event:(CLMonitoringEvent *)event __attribute__((objc_method_family(init)))
{
    if ((self = [super init])) {
        _condition = condition;
        _lastEvent = event;
    }
    return self;
}
- (CLCondition *)condition { return _condition; }
- (CLMonitoringEvent *)lastEvent { return _lastEvent; }
- (void)encodeWithCoder:(NSCoder *)coder
{
    [coder encodeObject:_condition forKey:@"condition"];
    [coder encodeObject:_lastEvent forKey:@"lastEvent"];
}
- (instancetype)initWithCoder:(NSCoder *)coder
{
    NSSet *conditions = [NSSet setWithObjects:[CLCondition class], [CLCircularGeographicCondition class], [CLBeaconIdentityCondition class], nil];
    return [self _finchInitWithCondition:[coder decodeObjectOfClasses:conditions forKey:@"condition"]
                                   event:[coder decodeObjectOfClass:[CLMonitoringEvent class] forKey:@"lastEvent"]];
}
@end

@implementation CLMonitorConfiguration {
    NSString *_name;
    dispatch_queue_t _queue;
    void (^_eventHandler)(CLMonitor *, CLMonitoringEvent *);
}
+ (CLMonitorConfiguration *)configWithMonitorName:(NSString *)name
                                            queue:(dispatch_queue_t)queue
                                     eventHandler:(void (^)(CLMonitor *, CLMonitoringEvent *))eventHandler
{
    CLMonitorConfiguration *configuration = [[self alloc] init];
    configuration->_name = [name copy];
    configuration->_queue = queue;
    configuration->_eventHandler = [eventHandler copy];
    return configuration;
}
- (NSString *)name { return _name; }
- (dispatch_queue_t)queue { return _queue; }
- (void (^)(CLMonitor *, CLMonitoringEvent *))eventHandler { return _eventHandler; }
@end

@implementation CLMonitor {
    CLMonitorConfiguration *_configuration;
    NSMutableDictionary<NSString *, CLMonitoringRecord *> *_records;
}

/* What the monitors of each name watch: one opened again under a name finds it. */
static NSMutableDictionary *
records_for(NSString *name)
{
    static NSMutableDictionary *all;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ all = [NSMutableDictionary dictionary]; });
    @synchronized(all) {
        NSMutableDictionary *records = all[name];
        if (!records)
            records = all[name] = [NSMutableDictionary dictionary];
        return records;
    }
}

+ (void)requestMonitorWithConfiguration:(CLMonitorConfiguration *)configuration completion:(void (^)(CLMonitor *))completion
{
    CLMonitor *monitor = [[self alloc] _finchInit];
    monitor->_configuration = configuration;
    monitor->_records = records_for(configuration.name);
    dispatch_async(configuration.queue, ^{ completion(monitor); });
}
- (NSString *)name { return _configuration.name; }
- (NSArray<NSString *> *)monitoredIdentifiers
{
    @synchronized(_records) {
        return _records.allKeys;
    }
}
- (void)addConditionForMonitoring:(CLCondition *)condition identifier:(NSString *)identifier
{
    [self addConditionForMonitoring:condition identifier:identifier assumedState:CLMonitoringStateUnknown];
}
- (void)addConditionForMonitoring:(CLCondition *)condition identifier:(NSString *)identifier assumedState:(CLMonitoringState)state
{
    CLMonitoringEvent *event = [[CLMonitoringEvent alloc] _finchInitWithIdentifier:identifier state:state date:[NSDate date]];
    @synchronized(_records) {
        _records[identifier] = [[CLMonitoringRecord alloc] _finchInitWithCondition:[condition copy] event:event];
    }
    CLMonitorConfiguration *configuration = _configuration;
    dispatch_async(configuration.queue, ^{
      if (configuration.eventHandler)
          configuration.eventHandler(self, event);
    });
}
- (void)removeConditionFromMonitoringWithIdentifier:(NSString *)identifier
{
    @synchronized(_records) {
        [_records removeObjectForKey:identifier];
    }
}
- (CLMonitoringRecord *)monitoringRecordForIdentifier:(NSString *)identifier
{
    @synchronized(_records) {
        return _records[identifier];
    }
}
@end
