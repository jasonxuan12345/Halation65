#import <Foundation/Foundation.h>
#import <CoreVideo/CoreVideo.h>
#import <Metal/Metal.h>

NS_ASSUME_NONNULL_BEGIN
// Owns the pixel buffer AND both CVMetalTexture wrappers until GPU completion.
@interface MappedCameraFrame : NSObject
+ (uint64_t)liveInstanceCount;
@property(nonatomic, readonly) id<MTLTexture> luma;
@property(nonatomic, readonly) id<MTLTexture> chroma;
@property(nonatomic, readonly) BOOL hasIOSurface;
@property(nonatomic, readonly) uint32_t ioSurfaceID;
@property(nonatomic, readonly) OSType pixelFormat;
@property(nonatomic, readonly) BOOL chromaTopLeft;
@property(nonatomic, readonly) CVPixelBufferRef pixelBuffer;
- (NSDictionary<NSString *, id> *)buildAuditDictionary;
- (NSDictionary<NSString *, NSString *> *)buildAttachmentValues;
@end

@interface MetalPipelineBridge : NSObject
- (nullable instancetype)initWithDevice:(id<MTLDevice>)device;
- (nullable MappedCameraFrame *)mapPixelBuffer:(CVPixelBufferRef)buffer
                                       error:(NSError **)error;
- (nullable MappedCameraFrame *)mapPixelBuffer:(CVPixelBufferRef)buffer
                                    writable:(BOOL)writable
                                       error:(NSError **)error;
- (nullable MappedCameraFrame *)mapRecordingPixelBuffer:(CVPixelBufferRef)buffer
                                             leftChroma:(BOOL)leftChroma error:(NSError **)error;
// Inspect once when creating an owned output pool. CPU lock flags are call flags,
// not pool attributes, and cannot be queried through Core Video.
+ (BOOL)auditPixelBufferPool:(CVPixelBufferPoolRef)pool error:(NSError **)error;
- (void)flushCache;
- (uint64_t)sampleGpuTimestamp;
@end

// Pool matching VideoToolbox 4K x420 / 420v encoding buffers for PoC 4 Pass 1 dual-output validation.
@interface MockEncodeBufferPool : NSObject
- (nullable instancetype)initWithWidth:(size_t)width
                                height:(size_t)height
                           pixelFormat:(OSType)pixelFormat
                                 error:(NSError **)error;
- (nullable MappedCameraFrame *)acquireFrame:(MetalPipelineBridge *)bridge
                                       error:(NSError **)error;
@end
NS_ASSUME_NONNULL_END
