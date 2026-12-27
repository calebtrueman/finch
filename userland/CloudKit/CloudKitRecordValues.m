// SPDX-License-Identifier: MIT OR Apache-2.0
// The classes a record's fields can hold say so, which Swift's casts to CKRecordValue ask;
// and what the model classes print as.
#import "CloudKitInternal.h"
#import <CoreLocation/CoreLocation.h>

@implementation NSString (CKRecordValue)
@end
@implementation NSNumber (CKRecordValue)
@end
@implementation NSArray (CKRecordValue)
@end
@implementation NSDate (CKRecordValue)
@end
@implementation NSData (CKRecordValue)
@end
@implementation CKReference (CKRecordValue)
@end
@implementation CKAsset (CKRecordValue)
@end
/* (CoreLocation is weakly linked: without it there are no locations to store) */
@implementation CLLocation (CKRecordValue)
@end

static NSString *CKZoneText(CKRecordZoneID *zoneID)
{
    return [NSString stringWithFormat:@"%@:%@", zoneID.zoneName, zoneID.ownerName];
}

static NSString *CKDescribe(id object, NSString *properties)
{
    return [NSString stringWithFormat:@"<%@: %p; %@>", NSStringFromClass([object class]), object, properties];
}

@implementation CKRecordZoneID (FinchDescription)
- (NSString *)description
{
    return CKDescribe(self, [NSString stringWithFormat:@"zoneName=%@, ownerName=%@", self.zoneName, self.ownerName]);
}
@end

@implementation CKRecordID (FinchDescription)
- (NSString *)description
{
    return CKDescribe(self, [NSString stringWithFormat:@"recordName=%@, zoneID=%@", self.recordName, CKZoneText(self.zoneID)]);
}
@end

@implementation CKReference (FinchDescription)
- (NSString *)description
{
    return CKDescribe(self, [NSString stringWithFormat:@"recordID=%@", self.recordID]);
}
@end

@implementation CKQuery (FinchDescription)
- (NSString *)description
{
    return CKDescribe(self, [NSString stringWithFormat:@"recordType=%@, predicate=%@", self.recordType, self.predicate]);
}
@end

@implementation CKRecord (FinchDescription)
- (NSString *)description
{
    NSString *properties = [NSString stringWithFormat:@"recordType=%@, recordID=%@:(%@)", self.recordType,
        self.recordID.recordName, CKZoneText(self.recordID.zoneID)];
    NSMutableDictionary *values = [NSMutableDictionary dictionary];
    for (NSString *key in [self allKeys])
        [values setValue:[self objectForKey:key] forKey:key];
    if (values.count)
        properties = [properties stringByAppendingFormat:@", values=%@", values];
    return CKDescribe(self, properties);
}
@end
