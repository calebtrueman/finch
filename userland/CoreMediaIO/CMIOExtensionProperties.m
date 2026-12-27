/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * The sets of properties a camera extension answers with. Each is a dictionary of states,
 * with accessors for the common ones: they read only a value of the right class, and
 * ignore being given one of another.
 */
#import "CMIOInternal.h"

static id get(NSDictionary *states, os_unfair_lock *lock, CMIOExtensionProperty property, Class class) {
    os_unfair_lock_lock(lock);
    CMIOExtensionPropertyState *state = states[property];
    os_unfair_lock_unlock(lock);
    id value = state.value;
    return [value isKindOfClass:class] ? value : nil;
}

#define PROPERTIES_COMMON                                                                                      \
    {                                                                                                          \
        os_unfair_lock _lock;                                                                                  \
        NSMutableDictionary *_propertiesDictionary;                                                            \
    }                                                                                                          \
    -(instancetype)initWithDictionary : (NSDictionary *)dictionary {                                           \
        if ((self = [super init]) && dictionary) _propertiesDictionary = [dictionary mutableCopy];             \
        return self;                                                                                           \
    }                                                                                                          \
    -(NSDictionary *)propertiesDictionary {                                                                    \
        os_unfair_lock_lock(&_lock);                                                                           \
        NSDictionary *copy = [_propertiesDictionary copy];                                                     \
        os_unfair_lock_unlock(&_lock);                                                                         \
        return copy;                                                                                           \
    }                                                                                                          \
    -(void)setPropertiesDictionary : (NSDictionary *)dictionary {                                              \
        NSMutableDictionary *copy = [dictionary mutableCopy];                                                  \
        os_unfair_lock_lock(&_lock);                                                                           \
        _propertiesDictionary = copy;                                                                          \
        os_unfair_lock_unlock(&_lock);                                                                         \
    }                                                                                                          \
    -(void)setPropertyState : (CMIOExtensionPropertyState *)state forProperty : (CMIOExtensionProperty)property { \
        os_unfair_lock_lock(&_lock);                                                                           \
        if (state) [_propertiesDictionary setObject:state forKey:property];                                    \
        else [_propertiesDictionary removeObjectForKey:property];                                              \
        os_unfair_lock_unlock(&_lock);                                                                         \
    }

#define PROPERTY(TYPE, getter, setter, key, attribute)                                                         \
    -(TYPE *)getter { return get(_propertiesDictionary, &_lock, key, TYPE.class); }                            \
    -(void)setter : (TYPE *)value {                                                                            \
        if (value && ![value isKindOfClass:TYPE.class]) return;                                                \
        [self setPropertyState:value ? [CMIOExtensionPropertyState propertyStateWithValue:value attributes:attribute] : nil \
                   forProperty:key];                                                                           \
    }

#define READ_ONLY CMIOExtensionPropertyAttributes.readOnlyPropertyAttribute

@implementation CMIOExtensionProviderProperties
PROPERTIES_COMMON
+ (instancetype)providerPropertiesWithDictionary:(NSDictionary *)dictionary {
    return [[self alloc] initWithDictionary:dictionary];
}
PROPERTY(NSString, name, setName, CMIOExtensionPropertyProviderName, READ_ONLY)
PROPERTY(NSString, manufacturer, setManufacturer, CMIOExtensionPropertyProviderManufacturer, READ_ONLY)
@end

@implementation CMIOExtensionDeviceProperties
PROPERTIES_COMMON
+ (instancetype)devicePropertiesWithDictionary:(NSDictionary *)dictionary {
    return [[self alloc] initWithDictionary:dictionary];
}
PROPERTY(NSString, model, setModel, CMIOExtensionPropertyDeviceModel, READ_ONLY)
PROPERTY(NSNumber, suspended, setSuspended, CMIOExtensionPropertyDeviceIsSuspended, READ_ONLY)
PROPERTY(NSNumber, transportType, setTransportType, CMIOExtensionPropertyDeviceTransportType, READ_ONLY)
PROPERTY(NSString, linkedCoreAudioDeviceUID, setLinkedCoreAudioDeviceUID,
         CMIOExtensionPropertyDeviceLinkedCoreAudioDeviceUID, READ_ONLY)
@end

@implementation CMIOExtensionStreamProperties
PROPERTIES_COMMON
+ (instancetype)streamPropertiesWithDictionary:(NSDictionary *)dictionary {
    return [[self alloc] initWithDictionary:dictionary];
}
PROPERTY(NSNumber, activeFormatIndex, setActiveFormatIndex, CMIOExtensionPropertyStreamActiveFormatIndex, nil)
PROPERTY(NSDictionary, frameDuration, setFrameDuration, CMIOExtensionPropertyStreamFrameDuration, nil)
PROPERTY(NSDictionary, maxFrameDuration, setMaxFrameDuration, CMIOExtensionPropertyStreamMaxFrameDuration, nil)
PROPERTY(NSNumber, sinkBufferQueueSize, setSinkBufferQueueSize, CMIOExtensionPropertyStreamSinkBufferQueueSize, nil)
PROPERTY(NSNumber, sinkBuffersRequiredForStartup, setSinkBuffersRequiredForStartup,
         CMIOExtensionPropertyStreamSinkBuffersRequiredForStartup, nil)
PROPERTY(NSNumber, sinkBufferUnderrunCount, setSinkBufferUnderrunCount,
         CMIOExtensionPropertyStreamSinkBufferUnderrunCount, READ_ONLY)
PROPERTY(NSNumber, sinkEndOfData, setSinkEndOfData, CMIOExtensionPropertyStreamSinkEndOfData, nil)
@end
