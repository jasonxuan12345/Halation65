#import "MetalPipelineBridge.h"
#import "../Renderer/Shaders/CommonUniforms.h"
#import <IOSurface/IOSurfaceRef.h>
#import <cstddef>
#include <atomic>
static std::atomic<uint64_t> h65LiveMappedFrames{0};

static_assert(sizeof(FrameUniforms) == 112, "FrameUniforms size must remain 112 bytes");
static_assert(alignof(FrameUniforms) == 16, "FrameUniforms must be 16-byte aligned");
static_assert(offsetof(FrameUniforms, shadowLiftParam) == 108, "Unexpected FrameUniforms layout");
static_assert(sizeof(PyramidAuditResult) == 16, "PyramidAuditResult size must be 16 bytes");
static_assert(sizeof(MockEncodeAuditResult) == 16, "MockEncodeAuditResult size must be 16 bytes");

@implementation MappedCameraFrame {
    CVPixelBufferRef _buffer;
    CVMetalTextureRef _y;
    CVMetalTextureRef _uv;
}

- (instancetype)initWithBuffer:(CVPixelBufferRef)buffer
                             y:(CVMetalTextureRef)y
                            uv:(CVMetalTextureRef)uv
                       surface:(IOSurfaceRef)surface
                   pixelFormat:(OSType)pixelFormat {
    self = [super init];
    if (self) {
        h65LiveMappedFrames.fetch_add(1, std::memory_order_relaxed);
        _buffer = CVPixelBufferRetain(buffer);
        _y = (CVMetalTextureRef)CFRetain(y);
        _uv = (CVMetalTextureRef)CFRetain(uv);
        _luma = CVMetalTextureGetTexture(y);
        _chroma = CVMetalTextureGetTexture(uv);
        _hasIOSurface = (surface != nullptr);
        _ioSurfaceID = surface ? IOSurfaceGetID(surface) : 0u;
        _pixelFormat = pixelFormat;
        CFTypeRef chromaLoc = CVBufferCopyAttachment(
            buffer, kCVImageBufferChromaLocationTopFieldKey, nullptr);
        _chromaTopLeft = (chromaLoc != nullptr) &&
                         CFEqual(chromaLoc, kCVImageBufferChromaLocation_TopLeft);
        if (chromaLoc != nullptr) CFRelease(chromaLoc);
    }
    return self;
}

- (NSDictionary<NSString *, id> *)buildAuditDictionary {
    IOSurfaceRef surface = CVPixelBufferGetIOSurface(_buffer);
    NSMutableArray *planes = [NSMutableArray arrayWithCapacity:2];
    for (size_t p = 0; p < 2; ++p) {
        [planes addObject:@{
            @"width": @(CVPixelBufferGetWidthOfPlane(_buffer, p)),
            @"height": @(CVPixelBufferGetHeightOfPlane(_buffer, p)),
            @"bytesPerRow": @(CVPixelBufferGetBytesPerRowOfPlane(_buffer, p))
        }];
    }
    CFDictionaryRef attachments =
        CVBufferCopyAttachments(_buffer, kCVAttachmentMode_ShouldPropagate);
    NSDictionary<NSString *, id> *result = @{
        @"hasIOSurface": @(surface != nullptr),
        @"ioSurfaceID": @(surface ? IOSurfaceGetID(surface) : 0),
        @"ioSurfaceAllocSize": @(surface ? IOSurfaceGetAllocSize(surface) : 0),
        @"pixelFormat": @(CVPixelBufferGetPixelFormatType(_buffer)),
        @"planes": planes,
        @"attachments": attachments ? [(__bridge NSDictionary *)attachments description] : @"{}",
        @"mapping": @"CVMetalTextureCache; no CPU lock/copy"
    };
    if (attachments) CFRelease(attachments);
    return result;
}

- (CVPixelBufferRef)pixelBuffer { return _buffer; }
+ (uint64_t)liveInstanceCount { return h65LiveMappedFrames.load(std::memory_order_relaxed); }

- (NSDictionary<NSString *, NSString *> *)buildAttachmentValues {
    CFDictionaryRef attachments =
        CVBufferCopyAttachments(_buffer, kCVAttachmentMode_ShouldPropagate);
    if (!attachments) return @{};
    NSDictionary *dict = (__bridge NSDictionary *)attachments;
    NSMutableDictionary<NSString *, NSString *> *out =
        [NSMutableDictionary dictionaryWithCapacity:dict.count];
    for (id key in dict) {
        out[[key description]] = [dict[key] description];
    }
    CFRelease(attachments);
    return out;
}

- (void)dealloc {
    h65LiveMappedFrames.fetch_sub(1, std::memory_order_relaxed);
    CVPixelBufferRelease(_buffer);
    CFRelease(_y);
    CFRelease(_uv);
}
@end

@implementation MetalPipelineBridge {
    id<MTLDevice> _device;
    CVMetalTextureCacheRef _cache;
}

- (instancetype)initWithDevice:(id<MTLDevice>)device {
    self = [super init];
    if (self) {
        _device = device;
        if (CVMetalTextureCacheCreate(kCFAllocatorDefault, nullptr, device, nullptr, &_cache) !=
            kCVReturnSuccess) {
            return nil;
        }
    }
    return self;
}

- (MappedCameraFrame *)mapPixelBuffer:(CVPixelBufferRef)buffer error:(NSError **)error {
    return [self mapPixelBuffer:buffer writable:NO error:error];
}

- (MappedCameraFrame *)mapRecordingPixelBuffer:(CVPixelBufferRef)buffer leftChroma:(BOOL)left error:(NSError **)error {
    CVBufferSetAttachment(buffer, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, kCVAttachmentMode_ShouldPropagate);
    CVBufferSetAttachment(buffer, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2, kCVAttachmentMode_ShouldPropagate);
    CVBufferSetAttachment(buffer, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, kCVAttachmentMode_ShouldPropagate);
    CFStringRef chroma = left ? kCVImageBufferChromaLocation_Left : kCVImageBufferChromaLocation_Center;
    CVBufferSetAttachment(buffer, kCVImageBufferChromaLocationTopFieldKey, chroma, kCVAttachmentMode_ShouldPropagate);
    CVBufferSetAttachment(buffer, kCVImageBufferChromaLocationBottomFieldKey, chroma, kCVAttachmentMode_ShouldPropagate);
    return [self mapPixelBuffer:buffer writable:YES error:error];
}

- (MappedCameraFrame *)mapPixelBuffer:(CVPixelBufferRef)buffer
                             writable:(BOOL)writable
                                error:(NSError **)error {
    const OSType format = CVPixelBufferGetPixelFormatType(buffer);
    const bool ten = (format == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange);
    const bool eight = (format == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange);
    IOSurfaceRef surface = CVPixelBufferGetIOSurface(buffer);
    CVReturn status = kCVReturnInvalidPixelFormat;
    CVMetalTextureRef y = nullptr;
    CVMetalTextureRef uv = nullptr;
    const bool validPlanes = (ten || eight) && CVPixelBufferGetPlaneCount(buffer) == 2 &&
        CVPixelBufferGetWidthOfPlane(buffer, 0) == CVPixelBufferGetWidth(buffer) &&
        CVPixelBufferGetHeightOfPlane(buffer, 0) == CVPixelBufferGetHeight(buffer) &&
        CVPixelBufferGetWidthOfPlane(buffer, 1) * 2 == CVPixelBufferGetWidth(buffer) &&
        CVPixelBufferGetHeightOfPlane(buffer, 1) * 2 == CVPixelBufferGetHeight(buffer);
    // Reject non-IOSurface input in every build; never fall back to a CPU copy.
    if (validPlanes && surface != nullptr) {
        const MTLTextureUsage usage =
            writable ? (MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite)
                     : MTLTextureUsageShaderRead;
        NSDictionary *attrs = @{(__bridge NSString *)kCVMetalTextureUsage: @(usage)};
        status = CVMetalTextureCacheCreateTextureFromImage(
            kCFAllocatorDefault, _cache, buffer, (__bridge CFDictionaryRef)attrs,
            ten ? MTLPixelFormatR16Unorm : MTLPixelFormatR8Unorm,
            CVPixelBufferGetWidthOfPlane(buffer, 0),
            CVPixelBufferGetHeightOfPlane(buffer, 0), 0, &y);
        if (status == kCVReturnSuccess) {
            status = CVMetalTextureCacheCreateTextureFromImage(
                kCFAllocatorDefault, _cache, buffer, (__bridge CFDictionaryRef)attrs,
                ten ? MTLPixelFormatRG16Unorm : MTLPixelFormatRG8Unorm,
                CVPixelBufferGetWidthOfPlane(buffer, 1),
                CVPixelBufferGetHeightOfPlane(buffer, 1), 1, &uv);
        }
    }
    MappedCameraFrame *mapped = nil;
    if (status == kCVReturnSuccess && y != nullptr && uv != nullptr &&
        CVMetalTextureGetTexture(y) != nil && CVMetalTextureGetTexture(uv) != nil) {
        NSCAssert(surface != nullptr, @"Metal mapping requires IOSurface backing");
        mapped = [[MappedCameraFrame alloc] initWithBuffer:buffer
                                                         y:y
                                                        uv:uv
                                                   surface:surface
                                               pixelFormat:format];
    } else if (error) {
        if (status == kCVReturnSuccess) status = kCVReturnError;
        *error = [NSError errorWithDomain:@"Halation65.SurfaceMapping"
                                     code:status
                                 userInfo:@{
                                     NSLocalizedDescriptionKey:
                                         @"x420/420v 双平面 IOSurface 映射失败"
                                 }];
    }
    if (y) CFRelease(y);
    if (uv) CFRelease(uv);
    return mapped;
}

+ (BOOL)auditPixelBufferPool:(CVPixelBufferPoolRef)pool error:(NSError **)error {
    NSDictionary *attrs = (__bridge NSDictionary *)CVPixelBufferPoolGetPixelBufferAttributes(pool);
    const BOOL valid = [attrs[(__bridge NSString *)kCVPixelBufferMetalCompatibilityKey] isEqual:@YES] &&
        [attrs[(__bridge NSString *)kCVPixelBufferIOSurfacePropertiesKey] isKindOfClass:[NSDictionary class]];
    if (!valid && error) {
        *error = [NSError errorWithDomain:@"Halation65.SurfaceMapping" code:kCVReturnInvalidArgument
            userInfo:@{NSLocalizedDescriptionKey: @"输出池必须声明 Metal 兼容和 IOSurface 属性"}];
    }
    return valid;
}

- (void)flushCache {
    if (_cache) CVMetalTextureCacheFlush(_cache, 0);
}

- (uint64_t)sampleGpuTimestamp {
    MTLTimestamp cpu = 0;
    MTLTimestamp gpu = 0;
    [_device sampleTimestamps:&cpu gpuTimestamp:&gpu];
    return static_cast<uint64_t>(gpu);
}

- (void)dealloc {
    if (_cache) CFRelease(_cache);
}
@end

@implementation MockEncodeBufferPool {
    CVPixelBufferPoolRef _pool;
}

- (nullable instancetype)initWithWidth:(size_t)width
                                height:(size_t)height
                           pixelFormat:(OSType)pixelFormat
                                 error:(NSError **)error {
    self = [super init];
    if (self) {
        NSDictionary *poolAttrs = @{
            (__bridge NSString *)kCVPixelBufferPoolMinimumBufferCountKey: @(6)
        };
        NSDictionary *pixelAttrs = @{
            (__bridge NSString *)kCVPixelBufferWidthKey: @(width),
            (__bridge NSString *)kCVPixelBufferHeightKey: @(height),
            (__bridge NSString *)kCVPixelBufferPixelFormatTypeKey: @(pixelFormat),
            (__bridge NSString *)kCVPixelBufferIOSurfacePropertiesKey: @{},
            (__bridge NSString *)kCVPixelBufferMetalCompatibilityKey: @YES
        };
        const CVReturn status = CVPixelBufferPoolCreate(
            kCFAllocatorDefault, (__bridge CFDictionaryRef)poolAttrs,
            (__bridge CFDictionaryRef)pixelAttrs, &_pool);
        if (status != kCVReturnSuccess || _pool == nullptr) {
            if (error) {
                *error = [NSError errorWithDomain:@"Halation65.MockEncodePool"
                                             code:status
                                         userInfo:@{
                                             NSLocalizedDescriptionKey:
                                                 @"无法创建 4K 编码验证缓冲池"
                                         }];
            }
            return nil;
        }
        if (![MetalPipelineBridge auditPixelBufferPool:_pool error:error]) return nil;
    }
    return self;
}

- (nullable MappedCameraFrame *)acquireFrame:(MetalPipelineBridge *)bridge
                                       error:(NSError **)error {
    CVPixelBufferRef buffer = nullptr;
    const CVReturn status =
        CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, _pool, &buffer);
    if (status != kCVReturnSuccess || buffer == nullptr) {
        if (error) {
            *error = [NSError errorWithDomain:@"Halation65.MockEncodePool"
                                         code:status
                                     userInfo:@{
                                         NSLocalizedDescriptionKey:
                                             @"Mock 编码缓冲池取帧失败"
                                     }];
        }
        return nil;
    }
    CVBufferSetAttachment(buffer, kCVImageBufferColorPrimariesKey,
                          kCVImageBufferColorPrimaries_ITU_R_709_2,
                          kCVAttachmentMode_ShouldPropagate);
    CVBufferSetAttachment(buffer, kCVImageBufferTransferFunctionKey,
                          kCVImageBufferTransferFunction_ITU_R_709_2,
                          kCVAttachmentMode_ShouldPropagate);
    CVBufferSetAttachment(buffer, kCVImageBufferYCbCrMatrixKey,
                          kCVImageBufferYCbCrMatrix_ITU_R_709_2,
                          kCVAttachmentMode_ShouldPropagate);
    CVBufferSetAttachment(buffer, kCVImageBufferChromaLocationTopFieldKey,
                          kCVImageBufferChromaLocation_Center,
                          kCVAttachmentMode_ShouldPropagate);
    MappedCameraFrame *mapped = [bridge mapPixelBuffer:buffer writable:YES error:error];
    CVPixelBufferRelease(buffer);
    return mapped;
}

- (void)dealloc {
    if (_pool) CVPixelBufferPoolRelease(_pool);
}
@end
