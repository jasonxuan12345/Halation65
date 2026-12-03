#import "MetalPipelineBridge.h"
#import <IOSurface/IOSurfaceRef.h>

@implementation MappedCameraFrame {
    CVPixelBufferRef _buffer;
    CVMetalTextureRef _y;
    CVMetalTextureRef _uv;
}
- (instancetype)initWithBuffer:(CVPixelBufferRef)buffer y:(CVMetalTextureRef)y
                           uv:(CVMetalTextureRef)uv {
    self = [super init];
    if (self) {
        _buffer = CVPixelBufferRetain(buffer);
        _y = (CVMetalTextureRef)CFRetain(y);
        _uv = (CVMetalTextureRef)CFRetain(uv);
        _luma = CVMetalTextureGetTexture(y);
        _chroma = CVMetalTextureGetTexture(uv);
        IOSurfaceRef surface = CVPixelBufferGetIOSurface(buffer);
        NSMutableArray *planes = [NSMutableArray array];
        for (size_t p = 0; p < 2; ++p) {
            [planes addObject:@{@"width": @(CVPixelBufferGetWidthOfPlane(buffer, p)),
                                @"height": @(CVPixelBufferGetHeightOfPlane(buffer, p)),
                                @"bytesPerRow": @(CVPixelBufferGetBytesPerRowOfPlane(buffer, p))}];
        }
        CFDictionaryRef attachments = CVBufferCopyAttachments(buffer, kCVAttachmentMode_ShouldPropagate);
        _audit = @{@"hasIOSurface": @(surface != nullptr),
                   @"ioSurfaceID": @(surface ? IOSurfaceGetID(surface) : 0),
                   @"ioSurfaceAllocSize": @(surface ? IOSurfaceGetAllocSize(surface) : 0),
                   @"pixelFormat": @(CVPixelBufferGetPixelFormatType(buffer)),
                   @"planes": planes,
                   @"attachments": attachments ? [(__bridge NSDictionary *)attachments description] : @"{}",
                   @"mapping": @"CVMetalTextureCache; no CPU lock/copy"};
        if (attachments) CFRelease(attachments);
    }
    return self;
}
- (void)dealloc {
    CVPixelBufferRelease(_buffer);
    CFRelease(_y);
    CFRelease(_uv);
}
@end

@implementation MetalPipelineBridge {
    CVMetalTextureCacheRef _cache;
}
- (instancetype)initWithDevice:(id<MTLDevice>)device {
    self = [super init];
    if (self && CVMetalTextureCacheCreate(kCFAllocatorDefault, nullptr, device, nullptr, &_cache)
        != kCVReturnSuccess) return nil;
    return self;
}
- (MappedCameraFrame *)mapPixelBuffer:(CVPixelBufferRef)buffer error:(NSError **)error {
    const OSType format = CVPixelBufferGetPixelFormatType(buffer);
    const bool ten = format == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange;
    CVReturn status = kCVReturnInvalidPixelFormat;
    CVMetalTextureRef y = nullptr;
    CVMetalTextureRef uv = nullptr;
    if ((ten || format == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange) &&
        CVPixelBufferGetPlaneCount(buffer) == 2 && CVPixelBufferGetIOSurface(buffer)) {
        NSDictionary *attrs = @{(__bridge NSString *)kCVMetalTextureUsage: @(MTLTextureUsageShaderRead)};
        status = CVMetalTextureCacheCreateTextureFromImage(kCFAllocatorDefault, _cache, buffer,
            (__bridge CFDictionaryRef)attrs, ten ? MTLPixelFormatR16Unorm : MTLPixelFormatR8Unorm,
            CVPixelBufferGetWidthOfPlane(buffer, 0), CVPixelBufferGetHeightOfPlane(buffer, 0), 0, &y);
        if (status == kCVReturnSuccess) {
            status = CVMetalTextureCacheCreateTextureFromImage(kCFAllocatorDefault, _cache, buffer,
                (__bridge CFDictionaryRef)attrs, ten ? MTLPixelFormatRG16Unorm : MTLPixelFormatRG8Unorm,
                CVPixelBufferGetWidthOfPlane(buffer, 1), CVPixelBufferGetHeightOfPlane(buffer, 1), 1, &uv);
        }
    }
    MappedCameraFrame *mapped = nil;
    if (status == kCVReturnSuccess && y && uv) {
        mapped = [[MappedCameraFrame alloc] initWithBuffer:buffer y:y uv:uv];
    } else if (error) {
        *error = [NSError errorWithDomain:@"Halation65.SurfaceMapping" code:status
            userInfo:@{NSLocalizedDescriptionKey: @"x420/420v 双平面 IOSurface 映射失败"}];
    }
    if (y) CFRelease(y);
    if (uv) CFRelease(uv);
    return mapped;
}
- (void)dealloc { if (_cache) CFRelease(_cache); }
@end
