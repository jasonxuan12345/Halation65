#import <Foundation/Foundation.h>
#import <CoreMedia/CoreMedia.h>
#import "MetalPipelineBridge.h"

NS_ASSUME_NONNULL_BEGIN
// Minimal real-file probe. Configuration/pool are immutable after preparation;
// encoder and writer mutations are confined to an internal serial queue.
@interface M0RecordingProbe : NSObject
- (nullable instancetype)initWithURL:(NSURL *)url codec:(NSString *)codec
                            tenBit:(BOOL)tenBit fps:(NSInteger)fps
                      audioEnabled:(BOOL)audioEnabled error:(NSError **)error;
- (nullable MappedCameraFrame *)acquireFrame:(MetalPipelineBridge *)bridge error:(NSError **)error;
- (void)markRecordRequest;
- (void)observeCapturePTS:(CMTime)pts;
- (void)submitFrame:(MappedCameraFrame *)frame presentationTime:(CMTime)pts duration:(CMTime)duration;
- (void)receiveAudio:(CMSampleBufferRef)sample;
- (void)finishWithCompletion:(void (^)(NSDictionary<NSString *, NSString *> *audit))completion;
@end
NS_ASSUME_NONNULL_END
