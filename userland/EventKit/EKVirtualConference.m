/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* What a video conference extension tells a calendar app of its rooms. Finch has no such app yet, so
 * nothing starts an extension; its classes are what it is made of. */
#import "EventKit_Finch.h"

static void
need(NSUInteger length, NSString *what)
{
    if (!length) [NSException raise:NSInvalidArgumentException format:@"%@", what];
}

@implementation EKVirtualConferenceRoomTypeDescriptor
@synthesize title = _title, identifier = _identifier;
- (instancetype)initWithTitle:(NSString *)title identifier:(NSString *)identifier
{
    need(title.length, @"title is empty");
    need(identifier.length, @"identifier is empty");
    if ((self = [super init])) (_title = [title copy], _identifier = [identifier copy]);
    return self;
}
@end

@implementation EKVirtualConferenceURLDescriptor
@synthesize title = _title, URL = _URL;
- (instancetype)initWithTitle:(NSString *)title URL:(NSURL *)URL
{
    need(URL.absoluteString.length, @"url is empty");
    if ((self = [super init])) (_title = [title copy], _URL = [URL copy]);
    return self;
}
@end

@implementation EKVirtualConferenceDescriptor
@synthesize title = _title, URLDescriptors = _URLDescriptors, conferenceDetails = _conferenceDetails;
- (instancetype)initWithTitle:(NSString *)title URLDescriptors:(NSArray *)URLs conferenceDetails:(NSString *)details
{
    need(URLs.count, @"No URLs provided");
    if ((self = [super init])) (_title = [title copy], _URLDescriptors = [URLs copy], _conferenceDetails = [details copy]);
    return self;
}
@end

@implementation EKVirtualConferenceProvider
- (void)_finchIsAbstract:(SEL)method
{
    [NSException raise:NSInvalidArgumentException format:@"*** -%@ cannot be sent to an abstract object of class %@: Create a concrete instance!", NSStringFromSelector(method), self.class];
}
- (void)fetchAvailableRoomTypesWithCompletionHandler:(void (^)(NSArray<EKVirtualConferenceRoomTypeDescriptor *> *, NSError *))handler { [self _finchIsAbstract:_cmd]; }
- (void)fetchVirtualConferenceForIdentifier:(NSString *)identifier completionHandler:(void (^)(EKVirtualConferenceDescriptor *, NSError *))handler { [self _finchIsAbstract:_cmd]; }
- (void)beginRequestWithExtensionContext:(NSExtensionContext *)context
{
    [context cancelRequestWithError:FinchEKError(EKErrorOSNotSupported)];
}
@end
