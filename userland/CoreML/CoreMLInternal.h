// SPDX-License-Identifier: MIT OR Apache-2.0
#import <CoreML/CoreML.h>
#import <CoreVideo/CoreVideo.h>

#define HIDDEN __attribute__((visibility("hidden")))

#ifdef __cplusplus
extern "C" {
#endif
HIDDEN NSError *FCMError(NSInteger code, NSString *format, ...) NS_FORMAT_FUNCTION(2, 3);
// Stores an error and returns nil, for "return FCMFail(error, ...)"
HIDDEN id FCMFail(NSError **error, NSInteger code, NSString *format, ...) NS_FORMAT_FUNCTION(3, 4);
HIDDEN BOOL FCMIsPixelBuffer(id object);
HIDDEN NSString *FCMDataTypeName(MLMultiArrayDataType type);
HIDDEN size_t FCMSizeOf(MLMultiArrayDataType type);       // 0 for an unknown type
HIDDEN id<MLComputeDeviceProtocol> FCMCPUDevice(void);
#ifdef __cplusplus
}
#endif

@interface MLMultiArray (FinchInternal)
- (NSInteger)fcm_rank;
- (const int64_t *)fcm_shape;
- (const int64_t *)fcm_strides;       // in elements
- (BOOL)fcm_contiguous;
// The elements in row-major order, as they are, to or from a buffer of count elements
- (void)fcm_copyTo:(void *)buffer;
- (void)fcm_copyFrom:(const void *)buffer;
@end

@interface MLFeatureValue (FinchInternal)
+ (instancetype)fcm_valueOfObject:(id)object;     // as MLDictionaryFeatureProvider boxes it
@end

@interface MLDictionaryFeatureProvider (FinchInternal)
- (instancetype)initWithValues:(NSDictionary<NSString *, MLFeatureValue *> *)values;
@end

// The descriptions' initializers
@interface MLImageSize (FinchInternal)
- (instancetype)initWithWide:(NSInteger)wide high:(NSInteger)high;
@end
@interface MLImageSizeConstraint (FinchInternal)
- (instancetype)initWithType:(MLImageSizeConstraintType)type wide:(NSRange)wide high:(NSRange)high sizes:(NSArray<MLImageSize *> *)sizes;
@end
@interface MLImageConstraint (FinchInternal)
- (instancetype)initWithWide:(NSInteger)wide high:(NSInteger)high format:(OSType)format size:(MLImageSizeConstraint *)size;
- (BOOL)fcm_allowsWide:(NSInteger)wide high:(NSInteger)high;
@end
@interface MLMultiArrayShapeConstraint (FinchInternal)
- (instancetype)initWithType:(MLMultiArrayShapeConstraintType)type ranges:(NSArray<NSValue *> *)ranges shapes:(NSArray *)shapes;
@end
@interface MLMultiArrayConstraint (FinchInternal)
- (instancetype)initWithShape:(NSArray<NSNumber *> *)shape type:(MLMultiArrayDataType)type constraint:(MLMultiArrayShapeConstraint *)constraint;
- (BOOL)fcm_allowsShape:(NSArray<NSNumber *> *)shape;
@end
@interface MLDictionaryConstraint (FinchInternal)
- (instancetype)initWithKeyType:(MLFeatureType)type;
@end
@interface MLSequenceConstraint (FinchInternal)
- (instancetype)initWithDescription:(MLFeatureDescription *)description range:(NSRange)range;
@end
@interface MLStateConstraint (FinchInternal)
- (instancetype)initWithShape:(NSArray<NSNumber *> *)shape type:(MLMultiArrayDataType)type;
@end
@interface MLFeatureDescription (FinchInternal)
- (instancetype)initWithName:(NSString *)name type:(MLFeatureType)type optional:(BOOL)optional constraint:(id)constraint;
@end
@interface MLModelDescription (FinchInternal)
- (instancetype)initWithInputs:(NSDictionary *)inputs outputs:(NSDictionary *)outputs states:(NSDictionary *)states
                      training:(NSDictionary *)training label:(NSString *)label probabilities:(NSString *)probabilities
                       classes:(NSArray *)classes metadata:(NSDictionary *)metadata updatable:(BOOL)updatable function:(NSString *)function;
@end

@interface MLState (FinchInternal)
- (instancetype)initWithArrays:(NSDictionary<NSString *, MLMultiArray *> *)arrays owner:(id)owner;
- (id)fcm_owner;
@end
