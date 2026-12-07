#pragma once
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// C entry points keep the capture hot path free of Objective-C dispatch/ARC.
// Create/configure on a control queue; one audio thread calls Process.
typedef struct H65AudioLimiter H65AudioLimiter;
typedef struct H65AudioMeters { float peakDBFS; float rmsDBFS; } H65AudioMeters;
enum { H65AudioBlockCount = 32, H65AudioBlockBytes = 32768 };
H65AudioLimiter* H65AudioLimiterCreate(double sampleRate, bool loudEnvironmentPad);
void H65AudioLimiterRetain(H65AudioLimiter* limiter);
void H65AudioLimiterRelease(H65AudioLimiter* limiter);
bool H65AudioLimiterConfigure(H65AudioLimiter* limiter, double sampleRate, bool loudEnvironmentPad);
bool H65AudioLimiterProcess(H65AudioLimiter* limiter, const void* const* source,
    void* const* destination, size_t frames, size_t channels, bool isInt16, bool planar);
H65AudioMeters H65AudioLimiterReadMeters(const H65AudioLimiter* limiter);
bool H65AudioLimiterProcessFloat(H65AudioLimiter* limiter, const void* const* source, float* destination,
    size_t frames, size_t channels, bool isInt16, bool planar);
int32_t H65AudioBlockSlotForPointer(const H65AudioLimiter* limiter, const void* pointer);
uint32_t H65AudioBlockFreeMask(const H65AudioLimiter* limiter);
void H65AudioLimiterCountFallback(H65AudioLimiter* limiter);
uint64_t H65AudioLimiterFallbackCount(const H65AudioLimiter* limiter);
uint64_t H65AudioLimiterLiveCount(void);

// Acquire returns -1 on exhaustion. Each occupied slot holds one strong C
// reference. Return must happen exactly once, after the CMBlockBuffer dies.
// Step 3's AudioBlockPoolBox will install that return in its FreeBlock callback.
int32_t H65AudioBlockAcquire(H65AudioLimiter* limiter);
void* H65AudioBlockData(H65AudioLimiter* limiter, int32_t slot);
void H65AudioBlockReturn(H65AudioLimiter* limiter, int32_t slot);

#ifdef __cplusplus
}
#endif
