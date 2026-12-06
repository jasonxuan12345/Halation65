#import "M3MovieProbeBridge.h"
@implementation M3MovieProbeBridge {
    AVAssetWriter *_writer;
    AVAssetWriterInput *_input;
    AVAssetWriterInput *_audio;
    NSDictionary *_audioSettings;
    NSUInteger _audioSamples;
    CMTime _lastAudioEnd;
    CGAffineTransform _transform;
    NSUInteger _samples;
    CMTime _lastPTS;
    BOOL _finished;
}
- (instancetype)initWithURL:(NSURL *)url transform:(CGAffineTransform)t error:(NSError **)error {
    return [self initWithURL:url transform:t audioSettings:nil error:error];
}
- (instancetype)initWithURL:(NSURL *)url transform:(CGAffineTransform)t
    audioSettings:(NSDictionary<NSString *,id> *)audioSettings error:(NSError **)error {
    self = [super init];
    if (self) {
        _writer = [[AVAssetWriter alloc] initWithURL:url fileType:AVFileTypeQuickTimeMovie error:error];
        if (!_writer) return nil;
        _transform = t; _lastPTS = kCMTimeInvalid;
        _audioSettings = [audioSettings copy]; _lastAudioEnd = kCMTimeInvalid;
        _writer.shouldOptimizeForNetworkUse = NO;
    }
    return self;
}
- (BOOL)append:(CMSampleBufferRef)sample isIDR:(BOOL)isIDR error:(NSError **)error {
    if (_finished) return NO;
    if (!_input) {
        if (!isIDR) return NO;
        _input = [[AVAssetWriterInput alloc] initWithMediaType:AVMediaTypeVideo outputSettings:nil
            sourceFormatHint:CMSampleBufferGetFormatDescription(sample)];
        _input.expectsMediaDataInRealTime = YES;
        _input.transform = _transform;
        if (![_writer canAddInput:_input]) return NO;
        [_writer addInput:_input];
        if (_audioSettings) {
            _audio = [[AVAssetWriterInput alloc] initWithMediaType:AVMediaTypeAudio outputSettings:_audioSettings];
            _audio.expectsMediaDataInRealTime = YES;
            if (![_writer canAddInput:_audio]) return NO;
            [_writer addInput:_audio];
        }
        if (![_writer startWriting]) { if (error) *error = _writer.error; return NO; }
        [_writer startSessionAtSourceTime:CMSampleBufferGetPresentationTimeStamp(sample)];
    }
    CMTime pts = CMSampleBufferGetPresentationTimeStamp(sample);
    if ((CMTIME_IS_VALID(_lastPTS) && CMTimeCompare(pts, _lastPTS) <= 0) || !_input.readyForMoreMediaData ||
        ![_input appendSampleBuffer:sample]) {
        if (error) *error = _writer.error ?: [NSError errorWithDomain:@"M3.Step2.Writer" code:1
            userInfo:@{NSLocalizedDescriptionKey:@"Diagnostic writer rejected a frame; no P-frame is silently dropped"}];
        return NO;
    }
    _lastPTS = pts; ++_samples;
    return YES;
}
- (BOOL)appendAudio:(CMSampleBufferRef)sample error:(NSError **)error {
    if (_finished || !_audio || !_input) return NO;
    const auto pts = CMSampleBufferGetPresentationTimeStamp(sample);
    if ((CMTIME_IS_VALID(_lastAudioEnd) && CMTimeCompare(pts, _lastAudioEnd)<0) ||
        !_audio.readyForMoreMediaData || ![_audio appendSampleBuffer:sample]) {
        if (error) *error = _writer.error ?: [NSError errorWithDomain:@"M3.Step3.AudioWriter" code:1
            userInfo:@{NSLocalizedDescriptionKey:@"AAC writer rejected PCM; safe stop requested"}];
        return NO;
    }
    const auto format = CMAudioFormatDescriptionGetStreamBasicDescription(CMSampleBufferGetFormatDescription(sample));
    _lastAudioEnd = CMTimeAdd(pts,CMTimeMake(CMSampleBufferGetNumSamples(sample),int32_t(format->mSampleRate)));
    _audioSamples += CMSampleBufferGetNumSamples(sample);
    return YES;
}
- (void)finish:(void (^)(NSDictionary<NSString *, id> *))completion {
    _finished = YES;
    if (!_input) { [_writer cancelWriting]; completion(@{@"result":@"NO_IDR", @"samples":@0}); return; }
    [_input markAsFinished];
    if (_audio) [_audio markAsFinished];
    [_writer finishWritingWithCompletionHandler:^{
        completion(@{@"result":self->_writer.status == AVAssetWriterStatusCompleted ? @"COMPLETED" : @"FAILED",
            @"samples":@(self->_samples), @"audioSamples":@(self->_audioSamples), @"error":self->_writer.error.localizedDescription ?: @""});
    }];
}
@end
