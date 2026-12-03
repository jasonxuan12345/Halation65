#import <Foundation/Foundation.h>
#import <CoreVideo/CoreVideo.h>
#import <Metal/Metal.h>

NS_ASSUME_NONNULL_BEGIN
// Owns the pixel buffer AND both CVMetalTexture wrappers until GPU completion.
@interface MappedCameraFrame : NSObject
@property(nonatomic, readonly) id<MTLTexture> luma;
@property(nonatomic, readonly) id<MTLTexture> chroma;
@property(nonatomic, readonly) NSDictionary<NSString *, id> *audit;
@end
@interface MetalPipelineBridge : NSObject
- (nullable instancetype)initWithDevice:(id<MTLDevice>)device;
- (nullable MappedCameraFrame *)mapPixelBuffer:(CVPixelBufferRef)buffer
                                       error:(NSError **)error;
@end
NS_ASSUME_NONNULL_END
