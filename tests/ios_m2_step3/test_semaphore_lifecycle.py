"""On the macOS runner, reproduce the old trap in an isolated child process."""
import resource
import signal
import subprocess
import sys


def disable_core_dump():
    resource.setrlimit(resource.RLIMIT_CORE, (0, 0))


result = subprocess.run(
    [sys.argv[1], "--reproduce-unbalanced-semaphore"],
    capture_output=True,
    text=True,
    preexec_fn=disable_core_dump,
    timeout=20,
)
assert result.returncode in (-signal.SIGTRAP, -signal.SIGILL), (
    f"Former unbalanced drain did not hit the native trap: {result.returncode}\n{result.stderr}"
)
print("M2 Step 3: former unbalanced drain trap reproduced; balanced drain passes in main checks")
