"""Exercise the real Swift driver with changed contents and unchanged mtimes."""
import os
from pathlib import Path
import subprocess
import sys
import tempfile

Path(".build").mkdir(exist_ok=True)
with tempfile.TemporaryDirectory(dir=".build") as temp:
    root = Path(temp)
    source, main = root / "Value.swift", root / "main.swift"
    binary, mapping = root / "Probe", root / "map.json"
    main.write_text("print(value())")
    source.write_text("func value() -> Int { 1 }")
    flags = ["-module-name", "Probe", "-incremental", "-output-file-map", mapping, source, main]

    def key(mode):
        return subprocess.check_output([sys.executable, "Tools/build-key.py", mode, *flags])

    def run():
        subprocess.run(["bash", "Tools/swift.sh", *flags, "-o", binary], check=True)
        return subprocess.check_output([binary]).strip()

    first = key("qa-inc")
    assert run() == b"1" and first == key("qa-inc")
    timestamp = source.stat().st_mtime_ns
    source.write_text("func value() -> Int { 2 }")
    os.utime(source, ns=(timestamp, timestamp))
    second = key("qa-inc")
    assert second != first and run() == b"2"
    assert key("dev-inc") != second
    print("PASS  Swift recompiles restored sources with identical size and mtime")
