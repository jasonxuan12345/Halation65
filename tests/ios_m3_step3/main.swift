import Foundation
let report = try M3Step3AudioValidation.run()
let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
print(String(decoding: try encoder.encode(report), as: UTF8.self))
guard report.passed && report.cycles == 50 else { exit(1) }
print("PASS CoreMedia pool ownership/failure/fallback, native PCM capture, ceil trim, bounded SPSC, heartbeat, AAC layouts")
