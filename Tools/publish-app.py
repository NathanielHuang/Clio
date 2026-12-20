"""Exchange two bundles on macOS without leaving a gap at the installed path."""
import ctypes
import os
from pathlib import Path
import plistlib
import shutil
import subprocess

staged, target = Path(".build/Clio.app"), Path("Clio.app")
existing = target.exists()
for bundle in (staged, target):
    if bundle.is_symlink():
        raise SystemExit(f"{bundle}是符号链接，停止替换。")
    if bundle == target and not existing:
        continue
    with (bundle / "Contents/Info.plist").open("rb") as f:
        identifier = plistlib.load(f).get("CFBundleIdentifier")
    if identifier != "local.nate.clio.reader" or not (bundle / "Contents/MacOS/Clio").is_file():
        raise SystemExit(f"{bundle}内容异常，停止替换。")

# macOS sys/stdio.h. If the filesystem lacks swap support, leave both intact.
RENAME_SWAP, RENAME_EXCL = 2, 4
rename = ctypes.CDLL(None, use_errno=True).renamex_np
rename.argtypes = (ctypes.c_char_p, ctypes.c_char_p, ctypes.c_uint)


def publish(source, destination):
    if rename(os.fsencode(source), os.fsencode(destination), RENAME_SWAP if existing else RENAME_EXCL):
        error = ctypes.get_errno()
        raise OSError(error, os.strerror(error), str(destination))


publish(staged, target)
try:
    subprocess.run(["codesign", "--verify", "--deep", "--strict", target], check=True)
except BaseException:
    publish(target, staged)
    raise
if existing:
    shutil.rmtree(staged)
