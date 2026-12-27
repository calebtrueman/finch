/* SPDX-License-Identifier: MIT OR Apache-2.0 */
#import <CoreMediaIO/CMIOExtension.h>
#import <os/lock.h>

/* The kinds of value a property can have. */
typedef NS_ENUM(NSInteger, CMIOFinchType) { NoType = 1, DataType, NumberType, StringType, FormatType, DictionaryType, ArrayType };

@interface CMIOExtensionPropertyAttributes ()
@property (nonatomic, readonly) NSInteger objectType;
@end

@interface CMIOExtensionPropertyState ()
@property (nonatomic, readonly) NSInteger objectType;
@end

@interface CMIOExtensionDevice ()
@property (nonatomic, weak) CMIOExtensionProvider *parent;
@property (nonatomic) BOOL isRegistered;
- (BOOL)didRegister:(NSError **)error;
- (void)didUnregister;
@end

@interface CMIOExtensionStream ()
@property (nonatomic, weak) CMIOExtensionDevice *parent;
@end

@interface CMIOExtensionProvider ()
+ (instancetype)sharedProvider;
- (BOOL)registerStream:(CMIOExtensionStream *)stream error:(NSError **)error;
- (void)unregisterStream:(CMIOExtensionStream *)stream error:(NSError **)error;
@end
