from pathlib import Path
root = Path(__file__).resolve().parents[2]
def read(p): return (root/p).read_text(encoding='utf-8')
runner=read('ios/App/M0Harness/M4MediaDiagnostics.swift')
sink=read('ios/Media/VTPrewarmEncoderSink.swift')
handoff=read('ios/Media/M3VideoRenderHandoff.swift')
renderer=read('ios/App/M0Harness/M0ProbeRenderer.swift')
assert 'runM4BuildBValidation()' in read('ios/App/M0Harness/M4OneClickPanel.swift')
assert 'MediaThroughputGate.passed' in runner
assert 'MediaThroughputGate.passed' in read('ios/App/M0Harness/M4BuildBValidation.swift')
for reason in ['gate','ledgerFull','poolExhausted','lateEncoderAdmission']:
    assert f'dropped("{reason}"' in handoff
assert 'diagnosticToken = frame.diagnosticToken' in sink
callback=sink.split('keyFrame: keyFrame) { [weak self]')[1].split('diagnostics?.mark(frame.diagnosticToken)')[0]
assert 'frame.' not in callback, 'VT callback must not keep the source Frame alive'
assert 'queuedLegacyOutput = releaseEarly ? nil : mockOut' in renderer
assert 'queuedCommand = releaseEarly ? nil : completed' in renderer
assert 'writerEnqueueNS' in handoff and 'writerEndNS' in handoff
assert 'if config.traceFrames' in runner and 'traceOverflow' in runner
assert 'MediaDiagnosticConfiguration.estimatedMovieBytes * 2' in runner
assert 'moveSnapshot: true' in runner
assert 'current?.diagnosticConfiguration != nil' in read('ios/Media/VideoRecorderCoordinator.swift')
assert 'm3Recorder?.isDiagnosticRecording == true ? nil' in read('ios/App/M0Harness/M4PowerIntegration.swift')
assert 'probeEncodingSpeed(false)' not in read('ios/App/M0Harness/M4PowerIntegration.swift')
assert 'probeEncodingSpeed(p.serious1Tap)' not in read('ios/App/M0Harness/M4PowerIntegration.swift')
assert 'diagnosticConfiguration?.dataRateLimits == true' in sink
assert 'initialSpeed = requestedSpeed' in sink
assert 'MediaDiagnosticRecorder(captureFrames: config?.traceFrames ?? false)' in handoff
assert 'run.diagnosticConfiguration != nil' in read('ios/Media/VideoRecorderCoordinator.swift')
assert 'let plan = MediaDiagnosticConfiguration.plan' in runner
print('M4 media diagnostic integration PASS')
