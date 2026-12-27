/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * What a preview extension answers with: a drawing, a document, data or a file, made when
 * the preview is wanted. Finch's Quick Look runs no extensions yet, so a reply is only what
 * its maker put in it, and the block that makes the contents.
 */
#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>
#import <PDFKit/PDFKit.h>
#import <Quartz/Quartz.h>
#import <QuickLookUI/QuickLookUI.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

typedef BOOL (^DrawingBlock)(CGContextRef, QLPreviewReply *, NSError **);
typedef NSData * (^DataBlock)(QLPreviewReply *, NSError **);
typedef PDFDocument * (^DocumentBlock)(QLPreviewReply *, NSError **);

@implementation QLPreviewReplyAttachment
- (instancetype)initWithData:(NSData *)data contentType:(UTType *)contentType
{
    if ((self = [super init])) {
        _data = data;
        _contentType = contentType;
    }
    return self;
}
@end

@interface QLPreviewReply ()
@property (nonatomic) CGSize contentSize;
@property (nonatomic, strong) UTType *contentType;
@property (nonatomic, copy) DrawingBlock drawInContextBlock;
@property (nonatomic, copy) DataBlock dataCreationBlock;
@property (nonatomic, copy) DocumentBlock documentCreationBlock;
@property (nonatomic, copy) NSURL *fileURL;
@property (nonatomic) BOOL isBitmap;
@end

@implementation QLPreviewReply
- (instancetype)init
{
    if ((self = [super init])) {
        _stringEncoding = NSUTF8StringEncoding;
        _attachments = @{};
    }
    return self;
}
- (instancetype)initWithContextSize:(CGSize)contextSize isBitmap:(BOOL)isBitmap drawingBlock:(DrawingBlock)drawingBlock
{
    if ((self = [self init])) {
        _contentType = UTTypeImage;
        _contentSize = contextSize;
        _isBitmap = isBitmap;
        _drawInContextBlock = [drawingBlock copy];
    }
    return self;
}
- (instancetype)initWithFileURL:(NSURL *)fileURL
{
    if ((self = [self init])) {
        _fileURL = [fileURL copy];
        UTType *type = nil;
        [fileURL getResourceValue:&type forKey:NSURLContentTypeKey error:NULL];
        _contentType = type ?: UTTypeData;
    }
    return self;
}
- (instancetype)initWithDataOfContentType:(UTType *)contentType contentSize:(CGSize)contentSize dataCreationBlock:(DataBlock)dataCreationBlock
{
    if ((self = [self init])) {
        _contentType = contentType;
        _contentSize = contentSize;
        _dataCreationBlock = [dataCreationBlock copy];
    }
    return self;
}
- (instancetype)initForPDFWithPageSize:(CGSize)defaultPageSize documentCreationBlock:(DocumentBlock)documentCreationBlock
{
    if ((self = [self init])) {
        _contentType = UTTypePDF;
        _contentSize = defaultPageSize;
        _documentCreationBlock = [documentCreationBlock copy];
    }
    return self;
}
@end

@implementation QLFilePreviewRequest {
    NSURL *_fileURL;
}
- (instancetype)initWithURL:(NSURL *)url
{
    if ((self = [super init]))
        _fileURL = [url copy];
    return self;
}
- (NSURL *)fileURL { return _fileURL; }
@end

@implementation QLPreviewProvider
- (void)beginRequestWithExtensionContext:(NSExtensionContext *)context {}
@end
