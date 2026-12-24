import json
import statistics
import subprocess
import sys
import tempfile
import time
from pathlib import Path

binary = Path(sys.argv[1] if len(sys.argv) > 1 else ".build/debug/shipit").resolve(strict=True)
commands = [
    ["--help"],
    ["schema", "--action", "notify", "--output", "json"],
    ["validate", "yml", "--output", "json"],
    ["ai", "session", "--goal", "local", "--compact"],
    ["plan", "local", "--output", "json"],
]
with tempfile.TemporaryDirectory() as directory:
    Path(directory, "Shipfile.yml").write_text("platform: android\nworkflows: {local: [{action: notify}]}\n")
    for command in commands:
        samples = []
        for _ in range(8):
            start = time.perf_counter()
            result = subprocess.run([binary, *command], cwd=directory, capture_output=True, check=True)
            samples.append((time.perf_counter() - start) * 1000)
            if command != ["--help"]:
                json.loads(result.stdout)
        print(json.dumps(dict(command=command, median_ms=round(statistics.median(samples[1:]), 2), bytes=len(result.stdout))))
