#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build/cache
CLT=$(xcode-select -p)/usr/include/swift
flags=()
if [[ -f "$CLT/module.modulemap" && -f "$CLT/bridging.modulemap" ]] && grep -q 'module SwiftBridging' "$CLT/module.modulemap" && grep -q 'module SwiftBridging' "$CLT/bridging.modulemap"; then
  if [[ ! -f .build/legacy.modulemap || ! -f .build/vfs.json ]] || ! grep -Fq "$CLT/module.modulemap" .build/vfs.json; then
    python3 - "$CLT" <<'PY'
import json, pathlib, sys
d = pathlib.Path('.build').resolve()
empty = d/'legacy.modulemap'
def update(path, data):
    if not path.exists() or path.read_text() != data:
        path.write_text(data)
update(empty, '// Skip redundant SwiftBridging declaration for this build only.')
update(d/'vfs.json', json.dumps({'version':0,'roots':[{'type':'file','name':sys.argv[1]+'/module.modulemap','external-contents':str(empty)}]}))
PY
  fi
  flags=(-vfsoverlay "$PWD/.build/vfs.json" -Xcc -ivfsoverlay -Xcc "$PWD/.build/vfs.json")
fi
xcrun swiftc -swift-version 5 -target arm64-apple-macosx15.0 -module-cache-path "$PWD/.build/cache" ${flags[@]+"${flags[@]}"} "$@"
