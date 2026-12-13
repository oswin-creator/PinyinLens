#!/bin/zsh
set -euo pipefail
cd "$(dirname "$0")/.."

if [[ "${PINYINLENS_SKIP_XCODEGEN:-0}" != "1" ]]; then
  xcodegen generate
fi

quiet_args=()
if [[ "${PINYINLENS_BUILD_QUIET:-0}" == "1" ]]; then
  quiet_args=(-quiet)
fi

xcodebuild \
  -workspace PinyinLens.xcworkspace \
  -scheme PinyinLens \
  -configuration Debug \
  -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath build \
  ARCHS=arm64 \
  ONLY_ACTIVE_ARCH=YES \
  CODE_SIGNING_ALLOWED=NO \
  "${quiet_args[@]}" \
  build

app_bundle="$PWD/build/Build/Products/Debug/PinyinLens.app"
bundle_id=$(/usr/libexec/PlistBuddy \
  -c 'Print :CFBundleIdentifier' \
  "$app_bundle/Contents/Info.plist")
rime_helper="$app_bundle/Contents/Helpers/RimeCandidateBridge"

if [[ ! -x "$rime_helper" ]]; then
  echo "Missing Rime candidate bridge helper." >&2
  exit 1
fi

# Prefer a dedicated local code-signing identity ("PinyinLens Local Signer" or
# PINYINLENS_CODESIGN_IDENTITY) so macOS TCC (Accessibility) ties permissions to a
# stable certificate fingerprint instead of a per-build CDHash. Falls back to
# ad-hoc signing ("-") on machines without a local signing certificate.
sign_identity="${PINYINLENS_CODESIGN_IDENTITY:-}"
if [[ -z "$sign_identity" ]]; then
  if security find-identity -p codesigning 2>/dev/null \
    | grep -Fq '"PinyinLens Local Signer"'; then
    sign_identity="PinyinLens Local Signer"
  fi
fi
if [[ -z "$sign_identity" ]]; then
  sign_identity="-"
fi

codesign --force --sign "$sign_identity" "$app_bundle/Contents/Frameworks/Sparkle.framework"

codesign \
  --force \
  --sign "$sign_identity" \
  --identifier "com.local.pinyinlens.rime-candidate-bridge" \
  "$rime_helper"

if [[ "$sign_identity" == "-" ]]; then
  codesign \
    --force \
    --sign - \
    --identifier "$bundle_id" \
    --entitlements "$PWD/App/PinyinLens/PinyinLens.entitlements" \
    --requirements "=designated => identifier \"$bundle_id\"" \
    "$app_bundle"
else
  echo "Signing app with persistent identity: $sign_identity"
  codesign \
    --force \
    --sign "$sign_identity" \
    --identifier "$bundle_id" \
    --entitlements "$PWD/App/PinyinLens/PinyinLens.entitlements" \
    "$app_bundle"
fi

codesign --verify --deep --strict "$app_bundle"
./scripts/verify_app.sh "$app_bundle"
