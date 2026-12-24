#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

is_stale() {
  local target="$1"
  shift
  [[ ! -e "$target" ]] && return 0
  local dep
  for dep in "$@"; do
    [[ -e "$dep" && "$dep" -nt "$target" ]] && return 0
  done
  return 1
}

copy_if_stale() {
  local src="$1" dst="$2"
  if ! cmp -s "$src" "$dst"; then
    mkdir -p "$(dirname "$dst")"
    cp -p "$src" "$dst"
    bundle_changed=1
  fi
}

sync_dir_if_changed() {
  local src="$1" dst="$2"
  mkdir -p "$dst"
  local diff_out
  diff_out=$(rsync -ac --delete --itemize-changes "$src" "$dst")
  if [[ -n "$diff_out" ]]; then
    bundle_changed=1
  fi
}

is_check_mode=0
is_release=0
is_preview=0
is_test=0
gui_groups=()
nongui_groups=()

usage_check() {
  echo '用法: ./build.sh --check js,tex,memory,library,reading,workspace,editing,drops,folders,files,scrolling,performance,fullscreen' >&2
  exit 2
}

if [[ "${1:-}" == "--check" ]]; then
  is_check_mode=1
  shift
  [[ "$#" -gt 0 ]] || usage_check
  raw_groups=""
  for arg in "$@"; do
    if [[ -n "$raw_groups" ]]; then raw_groups="$raw_groups,$arg"; else raw_groups="$arg"; fi
  done
  IFS=',' read -r -a requested_groups <<< "$raw_groups"
  for g in "${requested_groups[@]}"; do
    [[ -n "$g" ]] || continue
    case "$g" in
      js|tex) nongui_groups+=("$g") ;;
      memory|library|reading|workspace|editing|drops|folders|files|scrolling|performance|fullscreen) gui_groups+=("$g") ;;
      *) usage_check ;;
    esac
  done
  if [[ "${#nongui_groups[@]}" -eq 0 && "${#gui_groups[@]}" -eq 0 ]]; then usage_check; fi
  is_test=1
  set -- --test
elif [[ "${1:-}" == "--release" ]]; then
  is_release=1
elif [[ "${1:-}" == "--preview" ]]; then
  is_preview=1
elif [[ "${1:-}" == "--test" ]]; then
  is_test=1
fi

mkdir -p .build .build/stamps

ensure_web_dependencies() {
  if [[ ! -d node_modules ]]; then npm ci --no-audit --no-fund --ignore-scripts; fi
}

# Keep each mode's executable separate. Only sign copies inside the bundle.
compile_swift() {
  local mode="$1" bin="$2" key
  shift 2
  key=$(python3 Tools/build-key.py "$mode" "$@" "${cached_lib:-}")
  if [[ -x "$bin" && -f "$bin.inputs" && "$(cat "$bin.inputs")" == "$key" && "${CLIO_FORCE_REBUILD:-0}" != 1 ]]; then
    return
  fi
  mkdir -p "$(dirname "$bin")"
  bash Tools/swift.sh "$@" -o "$bin.next"
  mv -f "$bin.next" "$bin"
  printf '%s' "$key" > "$bin.inputs"
}

run_js_checks() {
  local t0=$SECONDS
  ensure_web_dependencies
  local pids=()
  node Tests/WritingMarkdown.mjs & pids+=($!)
  node Tests/WritingMode.mjs & pids+=($!)
  node Tests/Syntax.mjs & pids+=($!)
  local status=0
  for pid in "${pids[@]}"; do
    if ! wait "$pid"; then status=1; fi
  done
  if [[ "$status" -ne 0 ]]; then
    echo "[js] FAIL ($((SECONDS - t0))s)" >&2
    return 1
  fi
  echo "[js] PASS ($((SECONDS - t0))s)"
}

run_tex_checks() {
  local t0=$SECONDS
  local bin=.build/check-tex
  local tex_inputs=(Sources/UI.swift Sources/Prompts.swift Sources/FileVersion.swift Sources/SourceFile.swift Sources/TeX.swift Sources/ProjectArchive.swift Tests/WritingTeX.swift)
  compile_swift tex "$bin" -module-name WritingTeX -D CLIO_TEX_TESTS "${tex_inputs[@]}"
  if ! "$bin"; then
    echo "[tex] FAIL ($((SECONDS - t0))s)" >&2
    return 1
  fi
  echo "[tex] PASS ($((SECONDS - t0))s)"
}

if [[ "${#nongui_groups[@]}" -gt 0 ]]; then
  want_js=0
  want_tex=0
  for g in "${nongui_groups[@]}"; do
    [[ "$g" == "js" ]] && want_js=1
    [[ "$g" == "tex" ]] && want_tex=1
  done
  if [[ "$want_js" -eq 1 && "$want_tex" -eq 1 ]]; then
    run_js_checks & pid_js=$!
    run_tex_checks & pid_tex=$!
    ng_status=0
    wait "$pid_js" || ng_status=1
    wait "$pid_tex" || ng_status=1
    [[ "$ng_status" -eq 0 ]] || exit 1
  elif [[ "$want_js" -eq 1 ]]; then
    run_js_checks
  elif [[ "$want_tex" -eq 1 ]]; then
    run_tex_checks
  fi
  if [[ "$is_check_mode" -eq 1 && "${#gui_groups[@]}" -eq 0 ]]; then
    exit 0
  fi
fi

ensure_web_dependencies
web_is_stale() {
  local file
  for file in editor.js editor.css editor.html styles.css LICENSES.txt; do
    [[ -s ".build/web/$file" ]] || return 0
  done
  for file in node_modules/katex/dist/fonts/*.woff2; do
    [[ -s ".build/web/fonts/${file##*/}" ]] || return 0
  done
  local web_file
  while IFS= read -r web_file; do
    [[ "$web_file" -nt .build/web/editor.js ]] && return 0
  done < <(find Web -type f)
  is_stale .build/web/editor.js Tools/bundle.mjs package.json package-lock.json
}
if [[ "$is_release" -eq 1 ]] || web_is_stale; then
  node Tools/bundle.mjs
fi
if [[ ! -f Resources/Clio.icns || Tools/Icon.swift -nt Resources/Clio.icns ||
      Resources/ClioScroll.png -nt Resources/Clio.icns || Tools/icns.py -nt Resources/Clio.icns ]]; then
  bash Tools/swift.sh Tools/Icon.swift -o .build/icon
  .build/icon Resources/ClioScroll.png .build/Clio.iconset
  python3 Tools/icns.py .build/Clio.iconset Resources/Clio.icns
fi
if [[ ! -f Examples/圆柱绕流.pdf || Examples/圆柱绕流.tex -nt Examples/圆柱绕流.pdf ]]; then
  mkdir -p .build/sample
  (cd Examples && /Library/TeX/texbin/latexmk -norc -xelatex -silent -no-shell-escape -halt-on-error -interaction=nonstopmode -outdir=../.build/sample 圆柱绕流.tex)
  cp .build/sample/圆柱绕流.pdf Examples/
fi

cached_lib=.build/libpdfium.signed.dylib
if is_stale "$cached_lib" Vendor/PDFium/libpdfium.dylib; then
  cp -p Vendor/PDFium/libpdfium.dylib "$cached_lib"
  install_name_tool -id @rpath/libpdfium.dylib "$cached_lib"
  codesign -fs - "$cached_lib"
fi

bundle=.build/Clio.app
identity=local.nate.clio.reader
stamp_key=app
if [[ "$is_test" -eq 1 ]]; then
  bundle=.build/ClioChecks.app
  identity=local.nate.clio.checks
  stamp_key=checks
elif [[ "$is_preview" -eq 1 ]]; then
  bundle=.build/ClioPreview.app
  identity=local.nate.clio.preview
  stamp_key=preview
fi
app="$bundle/Contents"
bundle_changed=0

if [[ "$is_release" -eq 1 ]]; then
  rm -rf "$bundle/Contents"
  bundle_changed=1
fi
mkdir -p "$app"/{MacOS,Frameworks,Resources}

# Rename the bundled icon so Launch Services can distinguish the new art.
# Migrate the old build product only when it is our own unmodified icon.
migrate_bundle_icon() {
  local root="$1/Contents/Resources"
  if [[ -f "$root/Clio.icns" ]] && cmp -s Resources/Clio.icns "$root/Clio.icns"; then
    mv "$root/Clio.icns" "$root/ClioBook.icns"
  fi
}
migrate_bundle_icon "$bundle"
if [[ -f "$app/Resources/Clio.icns" ]]; then
  rm -f "$app/Resources/Clio.icns"
  bundle_changed=1
fi

need_plist=0
if is_stale "$app/Info.plist" Resources/Info.plist; then
  need_plist=1
else
  cur_id=$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$app/Info.plist" 2>/dev/null || true)
  if [[ "$cur_id" != "$identity" ]]; then
    need_plist=1
  elif [[ "$is_test" -eq 1 || "$is_preview" -eq 1 ]]; then
    if /usr/libexec/PlistBuddy -c "Print :CFBundleDocumentTypes" "$app/Info.plist" >/dev/null 2>&1; then
      need_plist=1
    fi
  fi
fi
if [[ "$need_plist" -eq 1 ]]; then
  cp -p Resources/Info.plist "$app/Info.plist"
  /usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $identity" "$app/Info.plist"
  if [[ "$is_test" -eq 1 || "$is_preview" -eq 1 ]]; then
    /usr/libexec/PlistBuddy -c "Delete :CFBundleDocumentTypes" "$app/Info.plist" >/dev/null 2>&1 || true
    /usr/libexec/PlistBuddy -c "Delete :UTExportedTypeDeclarations" "$app/Info.plist" >/dev/null 2>&1 || true
  fi
  bundle_changed=1
fi

copy_if_stale Resources/Clio.icns "$app/Resources/ClioBook.icns"
copy_if_stale Resources/ClioCameoLight.pdf "$app/Resources/ClioCameoLight.pdf"
copy_if_stale Resources/ClioCameoDark.pdf "$app/Resources/ClioCameoDark.pdf"
copy_if_stale GUIDE.md "$app/Resources/Clio使用指南.md"

sync_dir_if_changed Examples/ "$app/Resources/Examples/"
sync_dir_if_changed .build/web/ "$app/Resources/Web/"
sync_dir_if_changed Vendor/PDFium/BUILD_LICENSES/ "$app/Resources/BUILD_LICENSES/"
sync_dir_if_changed Vendor/PDFium/LICENSES/ "$app/Resources/LICENSES/"
copy_if_stale Vendor/PDFium/SOURCE "$app/Resources/SOURCE"

lib="$app/Frameworks/libpdfium.dylib"
if is_stale "$lib" "$cached_lib"; then
  if ! cp -c -p "$cached_lib" "$lib" 2>/dev/null; then
    cp -p "$cached_lib" "$lib"
  fi
  bundle_changed=1
fi

jobs=$(sysctl -n hw.ncpu 2>/dev/null || echo 8)
opts=()
inputs=(Sources/*.swift)
if [[ "$is_release" -eq 1 ]]; then
  mode=release-wmo
  opts=(-O -whole-module-optimization -num-threads "$jobs")
elif [[ "$is_test" -eq 1 ]]; then
  inputs+=(Tests/*.swift)
  if [[ "${CLIO_OPTIMIZED_CHECKS:-0}" == "1" ]]; then
    mode=qa-opt
    opts=(-D CLIO_QA -O -whole-module-optimization -num-threads "$jobs")
  else
    mode=qa-inc
    opts=(-D CLIO_QA -j "$jobs" -enable-batch-mode -incremental -output-file-map .build/qa-objects/map.json)
  fi
else
  mode=dev-inc
  opts=(-j "$jobs" -enable-batch-mode -incremental -output-file-map .build/dev-objects/map.json)
fi

compiled=".build/executables/$mode/Clio"
mode_stamp=".build/stamps/${stamp_key}.mode"
compile_swift "$mode" "$compiled" -import-objc-header Sources/PDFium.h -module-name Clio \
  -L "$app/Frameworks" -lpdfium -Xlinker -rpath -Xlinker @executable_path/../Frameworks \
  "${opts[@]}" "${inputs[@]}"
if [[ ! -x "$app/MacOS/Clio" || "$compiled" -nt "$app/MacOS/Clio" ]] ||
   ! cmp -s "$compiled.inputs" "$mode_stamp"; then
  cp -p "$compiled" "$app/MacOS/Clio"
  bundle_changed=1
fi

if [[ "$bundle_changed" -eq 1 ]]; then
  codesign --force --sign - --identifier "$identity" "$bundle"
  cp "$compiled.inputs" "$mode_stamp"
fi

if [[ "$is_check_mode" -eq 0 ]]; then
  codesign --verify --deep --strict "$bundle"
fi

if [[ "$is_preview" -eq 1 ]]; then
  echo "$bundle"
  exit 0
fi

if [[ "$is_check_mode" -eq 1 ]]; then
  for g in "${gui_groups[@]}"; do
    t0=$SECONDS
    if ! CLIO_CHECK_GROUP="$g" "$app/MacOS/Clio" --checks -ApplePersistenceIgnoreState YES; then
      echo "[$g] FAIL ($((SECONDS - t0))s)" >&2
      exit 1
    fi
    echo "[$g] PASS ($((SECONDS - t0))s)"
  done
  exit 0
fi

if [[ "$is_test" -eq 1 ]]; then
  exec "$app/MacOS/Clio" --checks -ApplePersistenceIgnoreState YES
fi

python3 Tools/publish-app.py
touch Clio.app
LSREG="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
if [[ -x "$LSREG" ]]; then
  "$LSREG" -u "$bundle" >/dev/null 2>&1 || true
  "$LSREG" -f Clio.app >/dev/null 2>&1 || true
fi
echo "Clio.app 已构建"
