"""Identify Swift builds and keep incremental objects in sync with their inputs."""
from hashlib import sha256
import json
import os
from pathlib import Path
import subprocess
import sys


def write_changed(path, values):
    data = json.dumps(values)
    if not path.exists() or path.read_text() != data:
        path.write_text(data)


def prepare_incremental(path, sources, common):
    root = path.parent
    root.mkdir(parents=True, exist_ok=True)
    outputs = {"": {"swift-dependencies": str(root / "main.swiftdeps")}}
    record = root / "inputs.json"
    try:
        prior = json.loads(record.read_text())
    except (OSError, ValueError):
        prior = {}
    reset = prior.get("common") != common or os.getenv("CLIO_FORCE_REBUILD") == "1"
    for source, checksum in sources.items():
        prefix = str(root / source.replace("/", "-"))
        outputs[source] = {
            "object": prefix + ".o",
            "dependencies": prefix + ".d",
            "swift-dependencies": prefix + ".swiftdeps",
        }
        # swiftc can reuse an object when a restored file has its old mtime.
        # A missing object forces this source and its dependents to be checked.
        if reset or prior.get(source) != checksum:
            Path(prefix + ".o").unlink(missing_ok=True)
    write_changed(record, {"common": common, **sources})
    write_changed(path, outputs)


args = sys.argv[1:]
output_map = args[args.index("-output-file-map") + 1] if "-output-file-map" in args else None
sources = {}
digest = sha256()
for command in (["swiftc", "--version"], ["--show-sdk-path"], ["--show-sdk-version"]):
    digest.update(subprocess.check_output(["xcrun", *command], stderr=subprocess.STDOUT))
for arg in ["build.sh", "Tools/swift.sh", __file__, *args]:
    digest.update(arg.encode() + b"\0")
    if arg != output_map and Path(arg).is_file():
        checksum = sha256(Path(arg).read_bytes()).hexdigest()
        if arg.endswith(".swift"):
            sources[arg] = checksum
        else:
            digest.update(checksum.encode())
if output_map:
    prepare_incremental(Path(output_map), sources, digest.hexdigest())
digest.update(json.dumps(sources).encode())
print(digest.hexdigest())
