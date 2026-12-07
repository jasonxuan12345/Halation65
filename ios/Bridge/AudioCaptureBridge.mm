#import "AudioCaptureBridge.h"
#include <atomic>
#include <cmath>
#include <time.h>

static uint64_t uptimeNS() {
    return clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
}
struct AudioCaptureState {
    H65AudioLimiter *limiter;
    void *owner;
    H65AudioBlockFactory factory;
    H65AudioPoolOwnerRelease releaseOwner;
    CMSampleBufferRef ring[32]{};
    std::atomic<uint32_t> read{0},write{0};
    std::atomic<uint64_t> heartbeat{0},callbacks{0},processed{0},invalid{0},overflow{0};
    std::atomic<int32_t> lastError{0},stage{0};
    std::atomic<uint64_t> requiredABLBytes{0};
    std::atomic<bool> armed{false},pad{false},reset{true},stall{false},captureBlocked{false};
    // Atomic fields avoid the undefined behaviour of a seqlock over plain data.
    std::atomic<uint64_t> sequence{0};
    std::atomic<double> rate{0};
    std::atomic<uint32_t> channels{0},flags{0},bits{0},bytesPerFrame{0};
    double configuredRate=0;
    bool configuredPad=false;
    CMAudioFormatDescriptionRef format=nullptr;
    uint32_t formatChannels=0;
    ~AudioCaptureState() {
        for(auto sample:ring) if(sample) CFRelease(sample);
        if(format) CFRelease(format);
        releaseOwner(owner);
    }
};
static void consumeAudioSample(AudioCaptureState& s, CMSampleBufferRef sample) {
    if(s.captureBlocked.load(std::memory_order_acquire)) return;
    if(s.stall.load(std::memory_order_relaxed)) return;
    s.heartbeat.store(uptimeNS(),std::memory_order_release); ++s.callbacks;
    s.stage.store(1);
    const auto description=CMSampleBufferGetFormatDescription(sample);
    const auto asbd=description ? CMAudioFormatDescriptionGetStreamBasicDescription(description):nullptr;
    if(!asbd || asbd->mFormatID!=kAudioFormatLinearPCM || !std::isfinite(asbd->mSampleRate) ||
       asbd->mSampleRate<8000 || asbd->mSampleRate>192000 || asbd->mChannelsPerFrame<1 || asbd->mChannelsPerFrame>2) { ++s.invalid; return; }
    s.sequence.fetch_add(1,std::memory_order_acq_rel);
    s.rate.store(asbd->mSampleRate,std::memory_order_relaxed); s.channels.store(asbd->mChannelsPerFrame,std::memory_order_relaxed);
    s.flags.store(asbd->mFormatFlags,std::memory_order_relaxed); s.bits.store(asbd->mBitsPerChannel,std::memory_order_relaxed);
    s.bytesPerFrame.store(asbd->mBytesPerFrame,std::memory_order_relaxed);
    s.sequence.fetch_add(1,std::memory_order_release);
    const bool planar=(asbd->mFormatFlags&kAudioFormatFlagIsNonInterleaved)!=0;
    const bool integer=(asbd->mFormatFlags&kAudioFormatFlagIsSignedInteger)!=0 && asbd->mBitsPerChannel==16;
    const bool floating=(asbd->mFormatFlags&kAudioFormatFlagIsFloat)!=0 && asbd->mBitsPerChannel==32;
    const uint32_t ch=asbd->mChannelsPerFrame;
    const auto count=CMSampleBufferGetNumSamples(sample);
    if(count<=0 || count>8192 || (!integer&&!floating) || (asbd->mFormatFlags&kAudioFormatFlagIsBigEndian) ||
       !(asbd->mFormatFlags&kAudioFormatFlagIsPacked) || asbd->mBytesPerFrame!=(integer?2:4)*(planar?1:ch)) { ++s.invalid; return; }
    s.stage.store(2);
    struct { UInt32 count; AudioBuffer buffers[2]; } storage{};
    storage.count=planar?ch:1;
    static_assert(offsetof(decltype(storage),buffers)==offsetof(AudioBufferList,mBuffers),"ABL ABI");
    auto *abl=reinterpret_cast<AudioBufferList *>(&storage);
    CMBlockBufferRef sourceBlock=nullptr;
    size_t needed=0;
    OSStatus status=noErr;
    // The ordinary interleaved/mono capture case can borrow the existing CM
    // block directly. No ABL wrapper or implicit consolidation is necessary.
    const auto original=CMSampleBufferGetDataBuffer(sample);
    char *direct=nullptr; size_t contiguous=0,total=0;
    if((!planar || ch==1) && original &&
       CMBlockBufferGetDataPointer(original,0,&contiguous,&total,&direct)==noErr &&
       contiguous>=size_t(count)*asbd->mBytesPerFrame) {
        sourceBlock=original; CFRetain(sourceBlock);
        abl->mNumberBuffers=1;
        abl->mBuffers[0]={ch,uint32_t(size_t(count)*asbd->mBytesPerFrame),direct};
    } else {
        const size_t capacity=offsetof(AudioBufferList,mBuffers)+(planar?ch:1)*sizeof(AudioBuffer);
        status=CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(sample,&needed,abl,capacity,
            kCFAllocatorDefault,kCFAllocatorNull,0,&sourceBlock);
    }
    s.requiredABLBytes.store(needed);
    if(status!=noErr || !sourceBlock || abl->mNumberBuffers!=(planar?ch:1)) {
        s.lastError.store(status);
        if(sourceBlock) CFRelease(sourceBlock); ++s.invalid; return;
    }
    const void *source[2]{};
    for(uint32_t i=0;i<abl->mNumberBuffers;++i) {
        if(!abl->mBuffers[i].mData || abl->mBuffers[i].mDataByteSize<size_t(count)*asbd->mBytesPerFrame) {
            CFRelease(sourceBlock); ++s.invalid; return;
        }
        source[i]=abl->mBuffers[i].mData;
    }
    const bool pad=s.pad.load(std::memory_order_relaxed);
    if(s.configuredRate!=asbd->mSampleRate || pad!=s.configuredPad || s.reset.exchange(false)) {
        H65AudioLimiterConfigure(s.limiter,asbd->mSampleRate,pad);
        s.configuredRate=asbd->mSampleRate; s.configuredPad=pad;
    }
    CMBlockBufferRef block=nullptr; void *destination=nullptr;
    s.stage.store(3);
    const auto created=s.factory(s.owner,size_t(count)*ch*sizeof(float),&block,&destination);
    if(created!=noErr || !block || !destination) {
        s.lastError.store(created);
        if(block) CFRelease(block); CFRelease(sourceBlock); ++s.invalid; return;
    }
    const bool valid=H65AudioLimiterProcessFloat(s.limiter,source,static_cast<float *>(destination),size_t(count),ch,integer,planar);
    CFRelease(sourceBlock);
    if(!valid) { s.lastError.store(-100); CFRelease(block); ++s.invalid; return; }
    s.stage.store(4);
    if(!s.format || s.formatChannels!=ch || CMAudioFormatDescriptionGetStreamBasicDescription(s.format)->mSampleRate!=asbd->mSampleRate) {
        if(s.format) CFRelease(s.format); s.format=nullptr;
        AudioStreamBasicDescription canonical{};
        canonical.mSampleRate=asbd->mSampleRate; canonical.mFormatID=kAudioFormatLinearPCM;
        canonical.mFormatFlags=kAudioFormatFlagIsFloat|kAudioFormatFlagIsPacked;
        canonical.mChannelsPerFrame=ch; canonical.mBitsPerChannel=32; canonical.mFramesPerPacket=1;
        canonical.mBytesPerFrame=ch*4; canonical.mBytesPerPacket=ch*4;
        CMAudioFormatDescriptionCreate(kCFAllocatorDefault,&canonical,0,nullptr,0,nullptr,nullptr,&s.format);
        s.formatChannels=ch;
    }
    CMSampleBufferRef processed=nullptr;
    CMSampleTimingInfo timing{CMTimeMake(1,int32_t(asbd->mSampleRate)),CMSampleBufferGetPresentationTimeStamp(sample),kCMTimeInvalid};
    const size_t sampleBytes=ch*4;
    const auto made=s.format ? CMSampleBufferCreateReady(kCFAllocatorDefault,block,s.format,count,1,&timing,1,&sampleBytes,&processed):-1;
    CFRelease(block);
    if(made!=noErr || !processed) { s.lastError.store(made); ++s.invalid; return; }
    s.stage.store(5);
    const auto w=s.write.load(std::memory_order_relaxed);
    if(w-s.read.load(std::memory_order_acquire)>=32) { ++s.overflow; CFRelease(processed); return; }
    s.ring[w%32]=processed;
    s.write.store(w+1,std::memory_order_release); ++s.processed;
}
@implementation H65AudioCaptureTap { AudioCaptureState *_state; }
- (instancetype)initWithLimiter:(H65AudioLimiter *)limiter owner:(void *)owner
    factory:(H65AudioBlockFactory)factory releaseOwner:(H65AudioPoolOwnerRelease)releaseOwner {
    if ((self=[super init])) {
        _state=new AudioCaptureState;
        _state->limiter=limiter; _state->owner=owner; _state->factory=factory; _state->releaseOwner=releaseOwner;
    }
    return self;
}
- (void)dealloc { delete _state; }
- (void)captureOutput:(AVCaptureOutput *)output didOutputSampleBuffer:(CMSampleBufferRef)sample
    fromConnection:(AVCaptureConnection *)connection {
    (void)output; (void)connection; consumeAudioSample(*_state,sample);
}
- (void)consumeSample:(CMSampleBufferRef)sample { consumeAudioSample(*_state,sample); }
- (CMSampleBufferRef)copyNextSample {
    auto& s=*_state; const auto r=s.read.load(std::memory_order_relaxed);
    if(r==s.write.load(std::memory_order_acquire)) return nullptr;
    const auto result=s.ring[r%32]; s.ring[r%32]=nullptr;
    s.read.store(r+1,std::memory_order_release); return result;
}
- (BOOL)copyLatestASBD:(AudioStreamBasicDescription *)out {
    auto& s=*_state;
    for(int retry=0;retry<8;++retry) {
        const auto before=s.sequence.load(std::memory_order_acquire); if(before&1) continue;
        AudioStreamBasicDescription a{}; a.mFormatID=kAudioFormatLinearPCM;
        a.mSampleRate=s.rate.load(); a.mChannelsPerFrame=s.channels.load(); a.mFormatFlags=s.flags.load();
        a.mBitsPerChannel=s.bits.load(); a.mBytesPerFrame=s.bytesPerFrame.load();
        if(before==s.sequence.load(std::memory_order_acquire) && before>0) { *out=a; return YES; }
    }
    return NO;
}
- (void)setPad:(BOOL)pad { _state->pad.store(pad); }
- (void)beginRecordingAtUptimeNS:(uint64_t)now { _state->heartbeat.store(now); _state->reset.store(true); _state->armed.store(true); _state->captureBlocked.store(false); }
- (void)blockRecordingCapture { _state->captureBlocked.store(true,std::memory_order_release); }
- (void)endRecording { _state->armed.store(false); _state->stall.store(false); _state->captureBlocked.store(false); }
- (BOOL)heartbeatExpiredAtUptimeNS:(uint64_t)now {
    const auto last=_state->heartbeat.load();
    return _state->armed.load() && now>last && now-last>1500000000ULL;
}
- (void)setSimulateStall:(BOOL)stall { _state->stall.store(stall); }
- (NSDictionary<NSString *,NSNumber *> *)statistics {
    const auto& s=*_state;
    return @{@"callbacks":@(s.callbacks.load()),@"processed":@(s.processed.load()),@"invalid":@(s.invalid.load()),
        @"overflow":@(s.overflow.load()),@"pending":@(s.write.load()-s.read.load()),
        @"lastError":@(s.lastError.load()),@"stage":@(s.stage.load()),
        @"requiredABLBytes":@(s.requiredABLBytes.load()),
        @"fallbackAllocations":@(H65AudioLimiterFallbackCount(s.limiter)),@"freeMask":@(H65AudioBlockFreeMask(s.limiter))};
}
@end
