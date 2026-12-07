#import "M0RecordingProbe.h"
#import <AVFoundation/AVFoundation.h>
#import <VideoToolbox/VideoToolbox.h>
#import <QuartzCore/QuartzCore.h>
#include <atomic>

static NSError *probeError(NSInteger code, NSString *message) {
    return [NSError errorWithDomain:@"Halation65.RecordingProbe" code:code
                          userInfo:@{NSLocalizedDescriptionKey: message}];
}

@interface M0RecordingProbe ()
- (void)encodedSample:(CMSampleBufferRef _Nullable)sample status:(OSStatus)status flags:(VTEncodeInfoFlags)flags;
- (void)appendAudio:(CMSampleBufferRef)sample;
@end

static void encoded(void *context, void *source, OSStatus status,
                    VTEncodeInfoFlags flags, CMSampleBufferRef sample) {
    // The submitted mapped frame (buffer + Metal wrappers) survives encoder use.
    id frame = source ? CFBridgingRelease(source) : nil;
    (void)frame;
    [(__bridge M0RecordingProbe *)context encodedSample:sample status:status flags:flags];
}

@implementation M0RecordingProbe {
    dispatch_queue_t _queue;
    VTCompressionSessionRef _encoder;
    CVPixelBufferPoolRef _pool;
    AVAssetWriter *_writer;
    AVAssetWriterInput *_video;
    AVAssetWriterInput *_audio;
    NSURL *_url;
    BOOL _tenBit, _finishing, _started;
    NSInteger _fps;
    std::atomic<int> _pendingAudio;
    std::atomic<int> _audioBacklogDrops;
    NSMutableDictionary<NSString *, NSString *> *_audit;
    NSMutableArray *_earlyAudio;
    CMTime _firstCaptured, _firstInput, _startPTS, _lastVideo, _firstAudio, _lastAudio;
    double _requestWall;
    NSUInteger _submitted, _encoded, _written, _audioWritten, _audioDrops, _videoDrops;
    OSStatus _lastEncodeStatus;
}

- (instancetype)initWithURL:(NSURL *)url codec:(NSString *)codec tenBit:(BOOL)tenBit
                       fps:(NSInteger)fps audioEnabled:(BOOL)audioEnabled error:(NSError **)error {
    self = [super init];
    if (!self) return nil;
    _queue = dispatch_queue_create("com.halation65.m0.recording", DISPATCH_QUEUE_SERIAL);
    _url = url; _tenBit = tenBit; _fps = fps; _pendingAudio = 0; _audioBacklogDrops = 0;
    _earlyAudio = [NSMutableArray array];
    _firstCaptured = _firstInput = _startPTS = _lastVideo = _firstAudio = _lastAudio = kCMTimeInvalid;
    _audit = [@{@"codecRequested": codec, @"file": url.lastPathComponent,
                @"outputTransfer": tenBit ? @"BT.709 (1-1-1)" : @"sRGB (1-13-1)",
                @"audioRequested": audioEnabled ? @"true" : @"false",
                @"scope": @"M0 feasibility; no zero-copy or long-duration sync signoff"} mutableCopy];
    CMVideoCodecType type = kCMVideoCodecType_HEVC;
    if ([codec isEqualToString:@"ProRes422LT"]) type = kCMVideoCodecType_AppleProRes422LT;
    if ([codec isEqualToString:@"ProRes422"]) type = kCMVideoCodecType_AppleProRes422;
    NSDictionary *spec = nil;
    if (@available(iOS 17.4, *)) {
        spec = @{(__bridge NSString *)kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder: @YES};
    }
    NSDictionary *attrs = @{
        (__bridge NSString *)kCVPixelBufferWidthKey: @3840,
        (__bridge NSString *)kCVPixelBufferHeightKey: @2160,
        (__bridge NSString *)kCVPixelBufferPixelFormatTypeKey:
            @(tenBit ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange),
        (__bridge NSString *)kCVPixelBufferMetalCompatibilityKey: @YES,
        (__bridge NSString *)kCVPixelBufferIOSurfacePropertiesKey: @{}
    };
    double begin = CACurrentMediaTime();
    OSStatus status = VTCompressionSessionCreate(kCFAllocatorDefault, 3840, 2160, type,
        (__bridge CFDictionaryRef)spec, (__bridge CFDictionaryRef)attrs, nullptr,
        encoded, (__bridge void *)self, &_encoder);
    if (status != noErr || !_encoder) {
        if (error) *error = probeError(status, @"VT encoder creation failed; this route is not silently downgraded.");
        return nil;
    }
    auto set = [&](CFStringRef key, CFTypeRef value) {
        OSStatus result = VTSessionSetProperty(_encoder, key, value);
        _audit[(__bridge NSString *)key] = [NSString stringWithFormat:@"%d", (int)result];
        return result;
    };
    status = set(kVTCompressionPropertyKey_RealTime, kCFBooleanTrue);
    OSStatus reorder = set(kVTCompressionPropertyKey_AllowFrameReordering, kCFBooleanFalse);
    OSStatus rate = set(kVTCompressionPropertyKey_ExpectedFrameRate, (__bridge CFNumberRef)@(fps));
    if (type == kCMVideoCodecType_HEVC) {
        OSStatus profile = set(kVTCompressionPropertyKey_ProfileLevel,
            tenBit ? kVTProfileLevel_HEVC_Main10_AutoLevel : kVTProfileLevel_HEVC_Main_AutoLevel);
        if (profile != noErr) status = profile;
        set(kVTCompressionPropertyKey_AverageBitRate, (__bridge CFNumberRef)@(60000000));
    }
    OSStatus primaries = set(kVTCompressionPropertyKey_ColorPrimaries, kCVImageBufferColorPrimaries_ITU_R_709_2);
    OSStatus transfer = set(kVTCompressionPropertyKey_TransferFunction,
        tenBit ? kCVImageBufferTransferFunction_ITU_R_709_2 : kCVImageBufferTransferFunction_sRGB);
    OSStatus matrix = set(kVTCompressionPropertyKey_YCbCrMatrix, kCVImageBufferYCbCrMatrix_ITU_R_709_2);
    if (status != noErr || reorder != noErr || rate != noErr || primaries != noErr || transfer != noErr || matrix != noErr) {
        if (error) *error = probeError(-1, @"Required encoder property rejected; see supported route / try HEVC.");
        return nil;
    }
    status = VTCompressionSessionPrepareToEncodeFrames(_encoder);
    if (status != noErr || !(_pool = VTCompressionSessionGetPixelBufferPool(_encoder))) {
        if (error) *error = probeError(status, @"VT preparation or source pool unavailable.");
        return nil;
    }
    CFRetain(_pool);
    if (![MetalPipelineBridge auditPixelBufferPool:_pool error:error]) return nil;
    _audit[@"prepareMS"] = [NSString stringWithFormat:@"%.3f", (CACurrentMediaTime()-begin)*1000];
    CFTypeRef hardware = nullptr;
    OSStatus hw = -1;
    if (@available(iOS 17.4, *)) {
        hw = VTSessionCopyProperty(_encoder, kVTCompressionPropertyKey_UsingHardwareAcceleratedVideoEncoder,
                                   kCFAllocatorDefault, &hardware);
    }
    _audit[@"hardwareQueryStatus"] = [NSString stringWithFormat:@"%d", (int)hw];
    _audit[@"usingHardware"] = hardware && CFEqual(hardware, kCFBooleanTrue) ? @"true" : @"false";
    if (hardware) CFRelease(hardware);
    _audit[@"poolAttributes"] = [(__bridge NSDictionary *)CVPixelBufferPoolGetPixelBufferAttributes(_pool) description];
    _writer = [[AVAssetWriter alloc] initWithURL:url fileType:AVFileTypeQuickTimeMovie error:error];
    if (!_writer) return nil;
    _video = [[AVAssetWriterInput alloc] initWithMediaType:AVMediaTypeVideo outputSettings:nil];
    _video.expectsMediaDataInRealTime = YES;
    // Preserve unrotated 3840x2160 buffers; express portrait display in tkhd.
    _video.transform = CGAffineTransformMake(0, 1, -1, 0, 2160, 0);
    if (![_writer canAddInput:_video]) {
        if (error) *error = probeError(-2, @"Cannot attach compressed video to MOV writer.");
        return nil;
    }
    [_writer addInput:_video];
    if (audioEnabled) {
        _audio = [[AVAssetWriterInput alloc] initWithMediaType:AVMediaTypeAudio outputSettings:@{
            AVFormatIDKey: @(kAudioFormatMPEG4AAC), AVSampleRateKey: @48000,
            AVNumberOfChannelsKey: @1, AVEncoderBitRateKey: @128000}];
        _audio.expectsMediaDataInRealTime = YES;
        if (![_writer canAddInput:_audio]) {
            if (error) *error = probeError(-3, @"Cannot attach audio to MOV writer.");
            return nil;
        }
        [_writer addInput:_audio];
    }
    return self;
}

- (void)markRecordRequest { dispatch_sync(_queue, ^{ self->_requestWall = CACurrentMediaTime(); }); }

- (void)observeCapturePTS:(CMTime)pts {
    dispatch_async(_queue, ^{
        if (!self->_finishing && !CMTIME_IS_NUMERIC(self->_firstCaptured)) self->_firstCaptured = pts;
    });
}

- (MappedCameraFrame *)acquireFrame:(MetalPipelineBridge *)bridge error:(NSError **)error {
    CVPixelBufferRef pixel = nullptr;
    NSDictionary *limit = @{(__bridge NSString *)kCVPixelBufferPoolAllocationThresholdKey: @8};
    CVReturn result = CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(kCFAllocatorDefault,
        _pool, (__bridge CFDictionaryRef)limit, &pixel);
    if (result != kCVReturnSuccess || !pixel) {
        if (error) *error = probeError(result, @"VT source pool exhausted.");
        return nil;
    }
    CVBufferSetAttachment(pixel, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, kCVAttachmentMode_ShouldPropagate);
    CVBufferSetAttachment(pixel, kCVImageBufferTransferFunctionKey,
        _tenBit ? kCVImageBufferTransferFunction_ITU_R_709_2 : kCVImageBufferTransferFunction_sRGB, kCVAttachmentMode_ShouldPropagate);
    CVBufferSetAttachment(pixel, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, kCVAttachmentMode_ShouldPropagate);
    CVBufferSetAttachment(pixel, kCVImageBufferChromaLocationTopFieldKey, kCVImageBufferChromaLocation_Center, kCVAttachmentMode_ShouldPropagate);
    MappedCameraFrame *frame = [bridge mapPixelBuffer:pixel writable:YES error:error];
    CVPixelBufferRelease(pixel);
    return frame;
}

- (void)submitFrame:(MappedCameraFrame *)frame presentationTime:(CMTime)pts duration:(CMTime)duration {
    dispatch_async(_queue, ^{
        if (self->_finishing) return;
        if (!CMTIME_IS_NUMERIC(self->_firstInput)) {
            self->_firstInput = pts;
            self->_audit[@"firstInputFromRequestMS"] = [NSString stringWithFormat:@"%.3f", (CACurrentMediaTime()-self->_requestWall)*1000];
            self->_audit[@"mappedPoolFrame"] = [[frame buildAuditDictionary] description];
        }
        NSDictionary *properties = self->_submitted == 0 ? @{(__bridge NSString *)kVTEncodeFrameOptionKey_ForceKeyFrame: @YES} : nil;
        void *source = (__bridge_retained void *)frame;
        VTEncodeInfoFlags flags = static_cast<VTEncodeInfoFlags>(0);
        self->_lastEncodeStatus = VTCompressionSessionEncodeFrame(self->_encoder, frame.pixelBuffer,
            pts, duration, (__bridge CFDictionaryRef)properties, source, &flags);
        self->_submitted++;
        if (self->_lastEncodeStatus != noErr) { CFRelease(source); self->_videoDrops++; }
    });
}

- (void)encodedSample:(CMSampleBufferRef)sample status:(OSStatus)status flags:(VTEncodeInfoFlags)flags {
    if (sample) CFRetain(sample);
    dispatch_async(_queue, ^{
        if (status != noErr || !sample || (flags & kVTEncodeInfo_FrameDropped)) {
            self->_videoDrops++;
            self->_audit[@"lastCallbackStatus"] = [NSString stringWithFormat:@"%d", (int)status];
        } else {
            self->_encoded++;
            CMTime pts = CMSampleBufferGetPresentationTimeStamp(sample);
            CFArrayRef attachments = CMSampleBufferGetSampleAttachmentsArray(sample, false);
            CFDictionaryRef first = attachments && CFArrayGetCount(attachments) ? (CFDictionaryRef)CFArrayGetValueAtIndex(attachments, 0) : nullptr;
            bool key = !first || !CFDictionaryContainsKey(first, kCMSampleAttachmentKey_NotSync) ||
                !CFEqual(CFDictionaryGetValue(first, kCMSampleAttachmentKey_NotSync), kCFBooleanTrue);
            if (!self->_started && key) {
                self->_started = [self->_writer startWriting];
                if (self->_started) {
                    self->_startPTS = pts;
                    [self->_writer startSessionAtSourceTime:pts];
                    self->_audit[@"firstKeyframeFromRequestMS"] = [NSString stringWithFormat:@"%.3f", (CACurrentMediaTime()-self->_requestWall)*1000];
                    CMFormatDescriptionRef desc = CMSampleBufferGetFormatDescription(sample);
                    if (desc) self->_audit[@"encodedFormatExtensions"] = [(__bridge NSDictionary *)CMFormatDescriptionGetExtensions(desc) description];
                    for (id buffered in self->_earlyAudio) [self appendAudio:(__bridge CMSampleBufferRef)buffered];
                    [self->_earlyAudio removeAllObjects];
                }
            }
            if (self->_started && self->_video.readyForMoreMediaData &&
                [self->_video appendSampleBuffer:sample]) {
                self->_written++;
                self->_lastVideo = CMTimeAdd(pts, CMTimeMake(1, (int32_t)self->_fps));
            } else self->_videoDrops++;
        }
        if (sample) CFRelease(sample);
    });
}

- (void)appendAudio:(CMSampleBufferRef)sample {
    CMTime pts = CMSampleBufferGetPresentationTimeStamp(sample);
    if (!_audio || CMTimeCompare(pts, _startPTS) < 0 || !_audio.readyForMoreMediaData || ![_audio appendSampleBuffer:sample]) {
        _audioDrops++; return;
    }
    if (!CMTIME_IS_NUMERIC(_firstAudio)) _firstAudio = pts;
    _lastAudio = CMTimeAdd(pts, CMSampleBufferGetDuration(sample));
    _audioWritten++;
}

- (void)receiveAudio:(CMSampleBufferRef)sample {
    // Bound callback-to-writer backlog independently of the VT source pool.
    if (_pendingAudio.fetch_add(1) >= 32) { _pendingAudio.fetch_sub(1); _audioBacklogDrops.fetch_add(1); return; }
    CFRetain(sample);
    dispatch_async(_queue, ^{
        if (!self->_finishing) {
            if (self->_started) [self appendAudio:sample];
            else if (self->_earlyAudio.count < 32) [self->_earlyAudio addObject:(__bridge id)sample];
            else self->_audioDrops++;
        }
        self->_pendingAudio.fetch_sub(1);
        CFRelease(sample);
    });
}

- (void)finishWithCompletion:(void (^)(NSDictionary<NSString *, NSString *> *))completion {
    dispatch_async(_queue, ^{
        self->_finishing = YES;
        OSStatus complete = VTCompressionSessionCompleteFrames(self->_encoder, kCMTimeInvalid);
        self->_audit[@"completeFramesStatus"] = [NSString stringWithFormat:@"%d", (int)complete];
        // CompleteFrames flushes callbacks, whose writer work is already queued.
        dispatch_async(self->_queue, ^{
            [self->_earlyAudio removeAllObjects];
            self->_audit[@"submitted"] = @(self->_submitted).stringValue;
            self->_audit[@"encoded"] = @(self->_encoded).stringValue;
            self->_audit[@"written"] = @(self->_written).stringValue;
            self->_audit[@"videoDropsOrFailures"] = @(self->_videoDrops).stringValue;
            self->_audit[@"audioWritten"] = @(self->_audioWritten).stringValue;
            self->_audit[@"audioDropped"] = @(self->_audioDrops).stringValue;
            self->_audit[@"audioBacklogDropped"] = @(self->_audioBacklogDrops.load()).stringValue;
            self->_audit[@"firstDeliveredCapturePTS"] = CMTIME_IS_NUMERIC(self->_firstCaptured) ? @(CMTimeGetSeconds(self->_firstCaptured)).stringValue : @"unavailable";
            self->_audit[@"firstInputPTS"] = CMTIME_IS_NUMERIC(self->_firstInput) ? @(CMTimeGetSeconds(self->_firstInput)).stringValue : @"unavailable";
            self->_audit[@"firstKeyframePTS"] = CMTIME_IS_NUMERIC(self->_startPTS) ? @(CMTimeGetSeconds(self->_startPTS)).stringValue : @"unavailable";
            self->_audit[@"firstInputPreserved"] = CMTIME_IS_NUMERIC(self->_startPTS) && CMTimeCompare(self->_firstInput, self->_startPTS)==0 ? @"true" : @"false";
            self->_audit[@"firstDeliveredCapturePreserved"] = CMTIME_IS_NUMERIC(self->_firstCaptured) && CMTIME_IS_NUMERIC(self->_startPTS) && CMTimeCompare(self->_firstCaptured, self->_startPTS)==0 ? @"true" : @"false";
            self->_audit[@"firstAudioOffsetMS"] = CMTIME_IS_NUMERIC(self->_firstAudio) ? @(CMTimeGetSeconds(CMTimeSubtract(self->_firstAudio,self->_startPTS))*1000).stringValue : @"unavailable";
            self->_audit[@"audioEndMinusVideoEndMS"] = CMTIME_IS_NUMERIC(self->_lastAudio) && CMTIME_IS_NUMERIC(self->_lastVideo) ? @(CMTimeGetSeconds(CMTimeSubtract(self->_lastAudio,self->_lastVideo))*1000).stringValue : @"unavailable";
            if (!self->_started) {
                [self->_writer cancelWriting];
                self->_audit[@"result"] = @"FAILED_NO_KEYFRAME";
                completion([self->_audit copy]); return;
            }
            [self->_video markAsFinished];
            [self->_audio markAsFinished];
            [self->_writer finishWritingWithCompletionHandler:^{
                dispatch_async(self->_queue, ^{
                    self->_audit[@"result"] = self->_writer.status == AVAssetWriterStatusCompleted ? @"FILE_WRITTEN_REQUIRES_INSPECTION" : @"FAILED";
                    self->_audit[@"writerStatus"] = @(self->_writer.status).stringValue;
                    if (self->_writer.error) self->_audit[@"error"] = self->_writer.error.localizedDescription;
                    completion([self->_audit copy]);
                });
            }];
        });
    });
}

- (void)dealloc {
    if (_encoder) { VTCompressionSessionInvalidate(_encoder); CFRelease(_encoder); }
    if (_pool) CFRelease(_pool);
}
@end
