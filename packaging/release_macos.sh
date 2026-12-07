#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
[[ "$(uname -m)" == "arm64" ]] || { echo "This release supports Apple Silicon only." >&2; exit 1; }
: "${JEV_FEISHU_SIGN_IDENTITY:?Set JEV_FEISHU_SIGN_IDENTITY to a Developer ID Application identity.}"
: "${JEV_FEISHU_NOTARY_PROFILE:?Set JEV_FEISHU_NOTARY_PROFILE to a notarytool keychain profile.}"
version="$(awk -F '"' '/^__version__ =/ {print $2}' src/jev_feishu/__init__.py)"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || exit 1
bash packaging/build_app.sh --distribution
work="$(mktemp -d -t jev-feishu-release)"
trap 'rm -rf "$work"' EXIT
staging="$work/payload"
app="$staging/Jev 飞书助手.app"
mkdir -p "$app"
rsync -a "dist/build.noindex/Jev 飞书助手.app/" "$app/"
xattr -rc "$app"
codesign --verify --deep --strict "$app"
ln -s /Applications "$staging/Applications"
cp packaging/INSTALL.zh-CN.md "$staging/安装说明.md"
cp LICENSE "$staging/LICENSE"
filename="Jev-Feishu-${version}-macOS-arm64.dmg"
dmg="$work/$filename"
hdiutil create -volname "Jev Feishu $version" -srcfolder "$staging" -format UDZO "$dmg"
codesign --force --sign "$JEV_FEISHU_SIGN_IDENTITY" --timestamp \
  --identifier com.danielpan.jevfeishu.dmg "$dmg"
codesign --verify --strict "$dmg"

xcrun notarytool submit "$dmg" --keychain-profile "$JEV_FEISHU_NOTARY_PROFILE" \
  --output-format plist > "$work/submission.plist"
request_id="$(/usr/libexec/PlistBuddy -c 'Print :id' "$work/submission.plist")"
echo "Waiting for Apple notarization (request $request_id)."
xcrun notarytool wait "$request_id" --keychain-profile "$JEV_FEISHU_NOTARY_PROFILE" \
  --output-format plist > "$work/result.plist"
status="$(/usr/libexec/PlistBuddy -c 'Print :status' "$work/result.plist")"
if [[ "$status" != Accepted ]]; then
  echo "Notarization returned $status (request $request_id)." >&2
  xcrun notarytool log "$request_id" --keychain-profile "$JEV_FEISHU_NOTARY_PROFILE" >&2
  exit 1
fi
echo "Apple notarization accepted (request $request_id)."
xcrun stapler staple "$dmg"
xcrun stapler validate "$dmg"
spctl --assess --type open --context context:primary-signature --verbose=2 "$dmg"
(cd "$work" && shasum -a 256 "$filename" > "$filename.sha256")
mkdir -p dist/releases.noindex
mv "$dmg" "$dmg.sha256" dist/releases.noindex/
