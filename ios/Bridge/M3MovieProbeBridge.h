#import <AVFoundation/AVFoundation.h>
NS_ASSUME_NONNULL_BEGIN
// Diagnostic passthrough muxer only. Step 4 owns production recording/recovery.
// All methods except finish completion are confined to a dedicated writerQueue.
@interface M3MovieProbeBridge : NSObject
- (nullable instancetype)initWithURL:(NSURL *)url transform:(CGAffineTransform)transform error:(NSError **)error;
- (nullable instancetype)initWithURL:(NSURL *)url transform:(CGAffineTransform)transform
    audioSettings:(nullable NSDictionary<NSString *, id> *)audioSettings error:(NSError **)error;
- (nullable instancetype)initWithURL:(NSURL *)url transform:(CGAffineTransform)transform
    audioSettings:(nullable NSDictionary<NSString *, id> *)audioSettings fragmented:(BOOL)fragmented error:(NSError **)error;
- (BOOL)append:(CMSampleBufferRef)sample isIDR:(BOOL)isIDR error:(NSError **)error;
- (BOOL)appendAudio:(CMSampleBufferRef)sample error:(NSError **)error;
- (void)seal; // writerQueue FIFO fence; no append can follow
- (BOOL)hasStarted;
- (BOOL)readyForVideo;
- (void)releaseClosedFile;
- (void)cancel;
- (void)finish:(void (^)(NSDictionary<NSString *, id> *))completion;
@end
NS_ASSUME_NONNULL_END
