#pragma once
#include <stdbool.h>
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif
typedef struct H65RecordingGate H65RecordingGate;
H65RecordingGate* H65RecordingGateCreate(void);
void H65RecordingGateDestroy(H65RecordingGate* gate);
void H65RecordingGateBlock(H65RecordingGate* gate);
bool H65RecordingGateMayEncode(const H65RecordingGate* gate);
bool H65RecordingGateForceIDR(const H65RecordingGate* gate);
uint64_t H65RecordingGateIDRGeneration(const H65RecordingGate* gate);
void H65RecordingGateReceivedIDR(H65RecordingGate* gate);
void H65RecordingGateRequestIDR(H65RecordingGate* gate);
bool H65RecordingGateReserveWriterBytes(H65RecordingGate* gate, uint64_t bytes);
void H65RecordingGateReleaseWriterBytes(H65RecordingGate* gate, uint64_t bytes);
bool H65RecordingGateReserveWriter(H65RecordingGate* gate);
void H65RecordingGateReleaseWriter(H65RecordingGate* gate);
uint32_t H65RecordingGatePending(const H65RecordingGate* gate);
void H65RecordingGateSimulatePending(H65RecordingGate* gate, int32_t value);
void H65RecordingGateCount(H65RecordingGate* gate, uint32_t counter);
uint64_t H65RecordingGateReadCount(const H65RecordingGate* gate, uint32_t counter);
#ifdef __cplusplus
}
#endif
