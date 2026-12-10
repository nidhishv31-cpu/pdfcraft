#!/usr/bin/env bash
# Build, bundle and sign PdfCraft for iOS and iPadOS (on a Mac with Xcode):
#
#   $CARGO_TARGET_DIR/ios-package/<sdk>/PdfCraft.app   the app bundle
#   $DIST/pdfcraft-<version>-ios.ipa                    device builds only, for sideloading
#
# Usage: packaging/ios/package.sh [--simulator | --device [--unsigned]] [--skip-build] [--no-models] [--run]
#
#   --simulator   (default) arm64 iOS Simulator build, ad-hoc signed
#   --device      arm64 device build, signed with IOS_SIGN_IDENTITY and IOS_PROVISIONING_PROFILE
#   --unsigned    device build for signing elsewhere; writes $DIST/PdfCraft-unsigned.ipa
#   --skip-build  bundle what cargo built last
#   --no-models   leave the OCR models out (Recognize Text then says they are missing)
#   --run         install and launch a signed build on the simulator or IOS_DEVICE (devicectl)
#
# Environment:
#   IOS_BUNDLE_ID            bundle identifier (default ai.storyteller.pdfcraft); a device build
#                            needs one your provisioning profile covers
#   IOS_SIGN_IDENTITY        device builds: codesign identity ("Apple Development: ..." or SHA-1)
#   IOS_PROVISIONING_PROFILE device builds: path to a .mobileprovision for IOS_BUNDLE_ID
#   IOS_DEVICE               --run on a device: its identifier or name (xcrun devicectl list devices)
#   PDFCRAFT_SCANNER_LIBRARY optional static scanner library already built by Xcode
set -euo pipefail
# shellcheck source=../env.sh
. "$(dirname "${BASH_SOURCE[0]}")/../env.sh"
HERE="$ROOT/packaging/ios"

SDK=iphonesimulator
SKIP_BUILD=0
MODELS=1
RUN=0
UNSIGNED=0
while [ $# -gt 0 ]; do
  case "$1" in
    --simulator) SDK=iphonesimulator; shift ;;
    --device) SDK=iphoneos; shift ;;
    --unsigned) UNSIGNED=1; shift ;;
    --skip-build) SKIP_BUILD=1; shift ;;
    --no-models) MODELS=0; shift ;;
    --run) RUN=1; shift ;;
    -h | --help) sed -n '2,/^set -/p' "$0" | sed '$d'; exit 0 ;;
    *) echo "unknown argument: $1" >&2; exit 2 ;;
  esac
done
if [ "$UNSIGNED" = 1 ] && { [ "$SDK" != iphoneos ] || [ "$RUN" = 1 ]; }; then
  echo "error: --unsigned requires --device and cannot be used with --run" >&2
  exit 2
fi
case "$SDK" in
  iphonesimulator) TARGET=aarch64-apple-ios-sim; SUPPORTED_PLATFORM=iPhoneSimulator ;;
  iphoneos) TARGET=aarch64-apple-ios; SUPPORTED_PLATFORM=iPhoneOS ;;
esac

if ! xcrun --sdk "$SDK" --show-sdk-path >/dev/null 2>&1; then
  echo "error: the $SDK SDK was not found; install Xcode and run: sudo xcode-select -s /Applications/Xcode.app" >&2
  exit 1
fi

# Keep in sync with MinimumOSVersion in Info.plist.in.
MIN_IOS=15.0
export IPHONEOS_DEPLOYMENT_TARGET="$MIN_IOS"
BUNDLE_ID="${IOS_BUNDLE_ID:-ai.storyteller.pdfcraft}"
SHORT_VERSION="${VERSION%%-*}"
WORK="$CARGO_TARGET_DIR/ios-package/$SDK"
APP="$WORK/PdfCraft.app"

if [ "$SDK" = iphoneos ] && [ "$UNSIGNED" = 0 ]; then
  : "${IOS_SIGN_IDENTITY:?a device build needs IOS_SIGN_IDENTITY (security find-identity -v -p codesigning)}"
  : "${IOS_PROVISIONING_PROFILE:?a device build needs IOS_PROVISIONING_PROFILE (a .mobileprovision for $BUNDLE_ID)}"
  [ -f "$IOS_PROVISIONING_PROFILE" ] || { echo "error: no such profile: $IOS_PROVISIONING_PROFILE" >&2; exit 1; }
fi

echo "==> PdfCraft $VERSION for iOS ($SDK, $TARGET), bundle id $BUNDLE_ID"

# ---- build -------------------------------------------------------------------------------------
if [ "$SKIP_BUILD" = 0 ]; then
  rustup target add "$TARGET" >/dev/null
  SDK_PATH="$(xcrun --sdk "$SDK" --show-sdk-path)"
  SWIFT_PATH="$(dirname "$(xcrun --sdk "$SDK" --find swiftc)")/../lib/swift/$SDK"
  SWIFT_TARGET="arm64-apple-ios$MIN_IOS"
  if [ "$SDK" = iphonesimulator ]; then SWIFT_TARGET="$SWIFT_TARGET-simulator"; fi
  CLANG_RUNTIME="$(xcrun --sdk "$SDK" clang --target="$SWIFT_TARGET" -print-libgcc-file-name)"
  [ -f "$CLANG_RUNTIME" ] || { echo "error: no Clang runtime at $CLANG_RUNTIME" >&2; exit 1; }
  SCANNER="${PDFCRAFT_SCANNER_LIBRARY:-$CARGO_TARGET_DIR/ios-scanner/$SDK/libPdfCraftScanner.a}"
  if [ -z "${PDFCRAFT_SCANNER_LIBRARY:-}" ]; then
    mkdir -p "$(dirname "$SCANNER")"
    xcrun --sdk "$SDK" swiftc -O -sdk "$SDK_PATH" -target "$SWIFT_TARGET" \
      -emit-library -static -module-name PdfCraftScanner "$HERE/DocumentScanner.swift" -o "$SCANNER"
  fi
  [ -f "$SCANNER" ] || { echo "error: no Swift scanner library at $SCANNER" >&2; exit 1; }
  (
    cd "$ROOT"
    # This only applies to target crates. Host build scripts and the model downloader do not link Swift.
    # Rust passes -nodefaultlibs. Add the Clang runtime for Swift's #available checks.
    flags=(-L "native=$(dirname "$SCANNER")" -L "native=$SWIFT_PATH" -L "native=$SDK_PATH/usr/lib/swift"
      -C "link-arg=$CLANG_RUNTIME" -C "link-arg=-Wl,-rpath,/usr/lib/swift")
    if [ "$UNSIGNED" = 1 ]; then flags+=(-C "link-arg=-Wl,-no_adhoc_codesign"); fi
    printf -v CARGO_ENCODED_RUSTFLAGS '%s\x1f' "${flags[@]}"
    export CARGO_ENCODED_RUSTFLAGS="${CARGO_ENCODED_RUSTFLAGS%$'\x1f'}"
    cargo build --release --locked -p pdfcraft --target "$TARGET"
  )
fi
BIN="$CARGO_TARGET_DIR/$TARGET/release/pdfcraft"
[ -x "$BIN" ] || { echo "error: no $BIN; build without --skip-build" >&2; exit 1; }

# ---- PdfCraft.app ------------------------------------------------------------------------------
# iOS bundles are flat: the executable, Info.plist and resources side by side.
echo "==> assembling $APP"
rm -rf "$WORK"
mkdir -p "$APP"
cp "$BIN" "$APP/PdfCraft"
sed -e "s/@VERSION@/$VERSION/g" -e "s/@SHORT_VERSION@/$SHORT_VERSION/g" \
  -e "s/@BUILD_SHA@/${PDFCRAFT_BUILD_SHA:-unknown}/g" -e "s/@BUNDLE_ID@/$BUNDLE_ID/g" \
  -e "s/@PLATFORM@/$SDK/g" -e "s/@SUPPORTED_PLATFORM@/$SUPPORTED_PLATFORM/g" -e "s/@MIN_IOS@/$MIN_IOS/g" \
  "$HERE/Info.plist.in" >"$APP/Info.plist"
printf 'APPL????' >"$APP/PkgInfo"

# App icon: a one-size (1024 pt) asset catalogue compiled into Assets.car, as Xcode does.
ICONS="$WORK/Assets.xcassets"
mkdir -p "$ICONS/AppIcon.appiconset"
cp "$ROOT/assets/app-icon/pdfcraft-1024.png" "$ICONS/AppIcon.appiconset/AppIcon.png"
cat >"$ICONS/Contents.json" <<'JSON'
{ "info" : { "author" : "xcode", "version" : 1 } }
JSON
cat >"$ICONS/AppIcon.appiconset/Contents.json" <<'JSON'
{
  "images" : [ { "filename" : "AppIcon.png", "idiom" : "universal", "platform" : "ios", "size" : "1024x1024" } ],
  "info" : { "author" : "xcode", "version" : 1 }
}
JSON
xcrun actool --compile "$APP" --platform "$SDK" --minimum-deployment-target "$MIN_IOS" \
  --target-device iphone --target-device ipad --app-icon AppIcon \
  --output-partial-info-plist "$WORK/icon-info.plist" --output-format human-readable-text "$ICONS"
# actool's CFBundleIcons / CFBundleIcons~ipad entries (Info.plist.in names the icon set only).
/usr/libexec/PlistBuddy -c "Delete :CFBundleIcons" "$APP/Info.plist"
/usr/libexec/PlistBuddy -c "Merge $WORK/icon-info.plist" "$APP/Info.plist"
plutil -lint "$APP/Info.plist"

copy_font_licences "$APP"
for f in LICENSE-MIT LICENSE-APACHE NOTICE; do cp "$ROOT/$f" "$APP/"; done
# OCR models: pdfcraft_ocr::Models::dirs_beside_exe looks in `models/` beside the executable.
if [ "$MODELS" = 1 ]; then
  stage_models "$APP/models"
else
  warn "iOS: built without OCR models (--no-models)"
fi

# ---- signing -----------------------------------------------------------------------------------
if [ "$UNSIGNED" = 1 ]; then
  # --skip-build may have supplied a previously signed executable.
  if codesign -d "$APP/PdfCraft" >/dev/null 2>&1; then
    codesign --remove-signature "$APP/PdfCraft"
  fi
elif [ "$SDK" = iphoneos ]; then
  cp "$IOS_PROVISIONING_PROFILE" "$APP/embedded.mobileprovision"
  security cms -D -i "$IOS_PROVISIONING_PROFILE" >"$WORK/profile.plist"
  plutil -extract Entitlements xml1 -o "$WORK/entitlements.plist" "$WORK/profile.plist"
  APP_ID="$(plutil -extract application-identifier raw -o - "$WORK/entitlements.plist")"
  case "$APP_ID" in
    *."$BUNDLE_ID" | *.\*) ;;
    *) echo "error: the profile is for $APP_ID, not $BUNDLE_ID; set IOS_BUNDLE_ID to match it" >&2; exit 1 ;;
  esac
  # A wildcard profile signs this bundle id: name it in the entitlements.
  TEAM="${APP_ID%%.*}"
  plutil -replace application-identifier -string "$TEAM.$BUNDLE_ID" "$WORK/entitlements.plist"
  codesign --force --sign "$IOS_SIGN_IDENTITY" --entitlements "$WORK/entitlements.plist" --timestamp=none "$APP"
else
  codesign --force --sign - --timestamp=none "$APP"
fi
if [ "$UNSIGNED" = 0 ]; then codesign --verify --strict --verbose=2 "$APP"; fi

if [ "$SDK" = iphoneos ]; then
  IPA="$DIST/pdfcraft-$VERSION-ios.ipa"
  if [ "$UNSIGNED" = 1 ]; then IPA="$DIST/PdfCraft-unsigned.ipa"; fi
  rm -rf "$WORK/Payload" "$IPA"
  mkdir -p "$WORK/Payload"
  ditto "$APP" "$WORK/Payload/PdfCraft.app"
  (cd "$WORK" && ditto -c -k --keepParent Payload "$IPA")
  ls -lh "$IPA"
fi

# ---- run ---------------------------------------------------------------------------------------
if [ "$RUN" = 1 ]; then
  if [ "$SDK" = iphonesimulator ]; then
    if ! xcrun simctl list devices booted | grep -q Booted; then
      echo "error: no simulator is booted; open Simulator.app (or xcrun simctl boot <device>) first" >&2
      exit 1
    fi
    xcrun simctl install booted "$APP"
    # Standard output and error (PdfCraft's log) stream here until the app quits.
    xcrun simctl launch --console-pty --terminate-running-process booted "$BUNDLE_ID"
  else
    : "${IOS_DEVICE:?--run on a device needs IOS_DEVICE (xcrun devicectl list devices)}"
    xcrun devicectl device install app --device "$IOS_DEVICE" "$APP"
    xcrun devicectl device process launch --console --terminate-existing --device "$IOS_DEVICE" "$BUNDLE_ID"
  fi
fi
echo "==> done: $APP"
