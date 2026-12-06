#import <AVFoundation/AVFoundation.h>
#import "AudioLimiterBridge.h"

typedef OSStatus (*H65AudioBlockFactory)(void *_Nullable, size_t,
    CMBlockBufferRef _Nullable *_Nonnull, void *_Nullable *_Nonnull);
typedef void (*H65AudioPoolOwnerRelease)(void *_Nullable);
NS_ASSUME_NONNULL_BEGIN
// No dispatch/Swift closure per packet: fixed stack ABL -> owned pool -> SPSC.
// Only copyNextSample is called on the consumer queue. Control flags are atomic.
@interface H65AudioCaptureTap : NSObject <AVCaptureAudioDataOutputSampleBufferDelegate>
- (instancetype)initWithLimiter:(H65AudioLimiter *)limiter owner:(void *)owner
    factory:(H65AudioBlockFactory)factory releaseOwner:(H65AudioPoolOwnerRelease)releaseOwner;
- (nullable CMSampleBufferRef)copyNextSample CF_RETURNS_RETAINED;
- (void)consumeSample:(CMSampleBufferRef)sample; // same entry for deterministic tests
- (BOOL)copyLatestASBD:(AudioStreamBasicDescription *)description;
- (void)setPad:(BOOL)pad;
- (void)beginRecordingAtUptimeNS:(uint64_t)now;
- (void)endRecording;
- (void)blockRecordingCapture;
- (BOOL)heartbeatExpiredAtUptimeNS:(uint64_t)now;
- (void)setSimulateStall:(BOOL)stall;
- (NSDictionary<NSString *, NSNumber *> *)statistics;
@end
NS_ASSUME_NONNULL_END
