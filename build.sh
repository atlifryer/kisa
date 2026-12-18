#!/bin/bash
# Builds Kisa.app.
#   ./build.sh          release build for this Mac  → build/Kisa.app
#   ./build.sh run      same, then (re)launch it
#   ./build.sh dist     universal (Apple Silicon + Intel) build, zipped for sharing → dist/Kisa-<version>.zip
#
# To launch without rebuilding:  open build/Kisa.app
#
# Screen Recording permission is tied to the code signature. With an ad-hoc signature
# macOS asks again after every rebuild. To keep the grant, create a self-signed
# "Code Signing" certificate named "Kisa Dev" (or the older "Shutter Dev") with
# /System/Library/CoreServices/Certificate Assistant.app; it is picked up automatically.
# Or pass SIGN_IDENTITY="My Cert Name".
set -euo pipefail
cd "$(dirname "$0")"

MODE="${1:-}"
ARCH_FLAGS=()
[ "$MODE" = "dist" ] && ARCH_FLAGS=(--arch arm64 --arch x86_64)

# Stop on a failed build: otherwise an older binary left in .build would get packaged.
LOG="$(mktemp)"
if ! swift build -c release ${ARCH_FLAGS[@]+"${ARCH_FLAGS[@]}"} >"$LOG" 2>&1; then
    grep -E "error:" "$LOG" | cut -c1-300 | head -20
    rm -f "$LOG"
    echo "build failed"
    exit 1
fi
grep -E "warning: " "$LOG" | grep -v deprecated | cut -c1-300 || true
rm -f "$LOG"
echo "Build complete"
BIN="$(swift build -c release ${ARCH_FLAGS[@]+"${ARCH_FLAGS[@]}"} --show-bin-path)/Kisa"
[ -x "$BIN" ] || { echo "build failed: no binary at $BIN"; exit 1; }

APP="build/Kisa.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Kisa"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
# The 3D cat photographer (optional: without it Kisa uses the drawn cat).
if [ -f Resources/Cat.usdz ]; then cp Resources/Cat.usdz "$APP/Contents/Resources/Cat.usdz"; fi
if [ -f Resources/CatSquish.bin ]; then cp Resources/CatSquish.bin "$APP/Contents/Resources/CatSquish.bin"; fi

# Prefer an explicit SIGN_IDENTITY, then a "Kisa Dev" / "Shutter Dev" certificate, else ad-hoc.
IDENTITY="${SIGN_IDENTITY:-}"
if [ -z "$IDENTITY" ]; then
    for name in "Kisa Dev" "Shutter Dev"; do
        if security find-identity -p codesigning 2>/dev/null | grep -q "\"$name\""; then IDENTITY="$name"; break; fi
    done
fi
codesign --force --sign "${IDENTITY:--}" --identifier local.kisa.app "$APP" >/dev/null
if [ -n "$IDENTITY" ]; then
    echo "Built $APP (signed with \"$IDENTITY\")"
else
    echo "Built $APP (ad-hoc signed: macOS will ask for permissions again after rebuilds, see README)"
fi

case "$MODE" in
run)
    pkill -x Kisa 2>/dev/null || true
    sleep 0.3
    open "$APP"
    ;;
dist)
    VERSION="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' Resources/Info.plist)"
    ARCHS="$(lipo -archs "$APP/Contents/MacOS/Kisa")"
    if [[ "$ARCHS" != *arm64* || "$ARCHS" != *x86_64* ]]; then
        echo "dist needs a universal binary (arm64 and x86_64), got: $ARCHS"
        exit 1
    fi
    mkdir -p dist
    ZIP="dist/Kisa-$VERSION.zip"
    STAGE="dist/Kisa"
    rm -rf "$ZIP" "$STAGE"
    mkdir -p "$STAGE"
    ditto "$APP" "$STAGE/Kisa.app"
    cp Resources/HowToInstall.txt "$STAGE/How to install.txt"
    # ditto keeps the code signature and extended attributes intact (plain zip can break the app).
    ditto -c -k --sequesterRsrc --keepParent "$STAGE" "$ZIP"
    rm -rf "$STAGE"
    echo "Packaged $ZIP ($(du -h "$ZIP" | cut -f1 | xargs), $(lipo -archs "$APP/Contents/MacOS/Kisa"))"
    ;;
esac
