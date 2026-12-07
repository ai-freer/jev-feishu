#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."
uv sync --python 3.12 --no-dev --quiet
version="$(awk -F '"' '/^__version__ =/ {print $2}' src/jev_feishu/__init__.py)"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "Invalid app version" >&2; exit 1; }

build_root="$(mktemp -d -t jev-feishu-build)"
trap 'rm -rf "$build_root"' EXIT
output_app="$PWD/dist/build.noindex/Jev 飞书助手.app"
app_path="$build_root/Jev 飞书助手.app"
runtime_source="$(uv run --python 3.12 python -c 'import sys; print(sys.base_prefix)')"
runtime_target="$app_path/Contents"
site_target="$runtime_target/lib/python3.12/site-packages"

mkdir -p "$app_path/Contents/MacOS" "$app_path/Contents/Resources" "$site_target"
cp LICENSE "$app_path/Contents/Resources/LICENSE"
cp packaging/assets/JevFeishu.icns "$app_path/Contents/Resources/JevFeishu.icns"
cp "$runtime_source/bin/python3.12" "$app_path/Contents/MacOS/JevFeishuPython"
rsync -a --exclude='__pycache__' --exclude='*.pyc' --exclude='direct_url.json' "$runtime_source/lib/" "$runtime_target/lib/"
site_excludes=(--exclude='__pycache__' --exclude='*.pyc' --exclude='direct_url.json'
  --exclude='__editable__*.pth' --exclude='jev_feishu-*.dist-info')
if [[ "${1:-}" == "--distribution" ]]; then
  site_excludes+=(--exclude='/PyObjCTest/' --exclude='*.dSYM')
fi
rsync -a "${site_excludes[@]}" .venv/lib/python3.12/site-packages/ "$site_target/"
rsync -a --exclude='__pycache__' --exclude='*.pyc' src/jev_feishu/ "$site_target/jev_feishu/"

cat > "$site_target/sitecustomize.py" <<'PYTHON'
import sys

if sys.argv == [""]:
    from jev_feishu.app import main
    main()
PYTHON

cat > "$app_path/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>Jev 飞书助手</string>
  <key>CFBundleDisplayName</key><string>Jev 飞书助手</string>
  <key>CFBundleExecutable</key><string>JevFeishu</string>
  <key>CFBundleIdentifier</key><string>com.danielpan.jevfeishu</string>
  <key>CFBundleIconFile</key><string>JevFeishu.icns</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$version</string>
  <key>CFBundleVersion</key><string>$version</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>LSUIElement</key><true/>
</dict></plist>
PLIST

sdk_root="${SDKROOT:-/Library/Developer/CommandLineTools/SDKs/MacOSX.sdk}"
if [[ ! -d "$sdk_root" ]]; then
  sdk_root=/Applications/Xcode.app/Contents/Developer/Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk
fi
SDKROOT="$sdk_root" rustc --edition 2021 -C linker=rust-lld packaging/launcher.rs \
  -o "$app_path/Contents/MacOS/JevFeishu"

"$app_path/Contents/MacOS/JevFeishuPython" -B -c \
  'import AppKit, ApplicationServices, jev_feishu.app, sys; assert sys.prefix.endswith("/Contents")'
plutil -lint "$app_path/Contents/Info.plist"
xattr -rc "$app_path"
signing_identity="${JEV_FEISHU_SIGN_IDENTITY:-}"
if [[ "${1:-}" == "--distribution" ]]; then
  : "${signing_identity:?Set JEV_FEISHU_SIGN_IDENTITY to a Developer ID Application identity.}"
  # Sign Python and its native libraries before sealing the enclosing app.
  find "$app_path/Contents/lib" -type f \( -name '*.so' -o -name '*.dylib' \) \
    -exec codesign --force --sign "$signing_identity" --timestamp {} +
  codesign --force --sign "$signing_identity" --timestamp --options runtime \
    "$app_path/Contents/MacOS/JevFeishuPython" "$app_path"
  codesign --verify --test-requirement='=anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.13] exists' \
    "$app_path"
  "$app_path/Contents/MacOS/JevFeishuPython" -B -c \
    'import AppKit, ApplicationServices, jev_feishu.app'
else
  if [[ -z "$signing_identity" ]]; then
    development_identities="$(security find-identity -v -p codesigning \
      | awk '/"Apple Development:/ { print $2 }')"
    if [[ -z "$development_identities" ]]; then
      signing_identity="-"
    elif [[ "$development_identities" == *$'\n'* ]]; then
      echo "Multiple Apple Development identities; set JEV_FEISHU_SIGN_IDENTITY." >&2
      exit 1
    else
      signing_identity="$development_identities"
    fi
  fi
  codesign --force --deep --sign "$signing_identity" "$app_path"
fi
xattr -rc "$app_path"
codesign --verify --deep --strict "$app_path"

# Managed output directories can reacquire FinderInfo after cleanup. Check the
# published bytes in a clean copy, as the /Applications installer does.
verification_app="$build_root/published/Jev 飞书助手.app"
mkdir -p "$output_app" "$verification_app"
rsync -a --delete "$app_path/" "$output_app/"
rsync -a "$output_app/" "$verification_app/"
codesign --verify --deep --strict "$verification_app"
