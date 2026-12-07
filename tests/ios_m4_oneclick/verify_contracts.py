"""Guard the one-click path against silently falling back to manual configuration."""
from pathlib import Path
root = Path(__file__).resolve().parents[2]
def read(p): return (root/p).read_text(encoding="utf-8")
run = read("ios/App/M0Harness/M4OneClickValidation.swift")
model = read("ios/App/M0Harness/M0Batch1Model.swift")
view = read("ios/App/M0Harness/Halation65M0App.swift")
panel = read("ios/App/M0Harness/M4OneClickPanel.swift")
checks = 0
def check(value, message):
    global checks
    checks += 1
    assert value, message
check('Text("一键开始验证 · 自动设置并保存")' in panel, "single visible entry")
check('DisclosureGroup("高级调试（通常不用）")' in view, "legacy controls folded by default")
check(view.index("M4OneClickPanel(model: model)") < view.index("DisclosureGroup("), "primary action precedes advanced controls")
check("applyM4QuickSelection" in run and "applyControls()" not in run, "runner bypasses the manual busy guard explicitly")
check("try await apply(next)" in model, "quick selection reaches real capture configuration")
check("beginScope(id: id)" in run, "per-run telemetry isolation")
check("for fps in [24, 30, 60]" in run and "for hz in [50, 60]" in run, "automatic cadence coverage")
check("for bias in [1.0, -1.0, 0.0]" in run and "updateM4ColorControls()" in run, "automatic exposure/color controls")
check("useBreathingValidationProfile(false)" in run and "setFocusPositionForValidation(nil)" in run, "temporary optics restored")
check("recorder.start(" in run and "recorder.stop(" in run, "production recording lifecycle reused")
check("M4QuickFiles.reviewCSV" in run and "M4QuickFiles.archive" in run, "review then archive actual telemetry")
check("try await save()" in run and 'report.state = "EXPORT_FAILED"' in run, "report saved and export failure explicit")
check("UIActivityViewController(activityItems: [url]" in panel, "one shareable archive")
check('let physicalAcceptance = "PENDING"' in run, "automation cannot auto-approve missing physical scenes")
check("m4QuickCancel" in run and "batch3InBackground" in run, "cancel/background cannot finish as a complete run")
print(f"M4 one-click static integration PASS {checks} checks")
