#!/usr/bin/env bash
set -euo pipefail

# Build Macuake as a signed .app bundle, and optionally install it.
#
# Usage: ./scripts/build-install.sh [--arch arm64|x86_64 | --universal] [--install]
#
#   (no flags)     Build build/Macuake.app for this Mac's architecture. Nothing
#                  outside the repository is touched.
#   --arch ARCH    Build for ARCH (arm64 or x86_64) instead of the native one.
#   --universal    Build for arm64 and x86_64.
#   --install      Build build/Macuake_dev.app, quit a running Macuake_dev, and
#                  replace /Applications/Macuake_dev.app with it. The _dev name
#                  keeps it apart from a Homebrew-installed Macuake.app.
#
# Signing: uses the Developer ID identity below (override with SIGNING_IDENTITY,
# a name or SHA-1 from `security find-identity -v -p codesigning`)
# with the hardened runtime when it is in the keychain. If the default identity
# is missing, the app is signed ad-hoc, which runs on this Mac only. If
# SIGNING_IDENTITY is set explicitly and missing, the build fails.
#
# Prerequisites: full Xcode with a Swift 6.x toolchain, and
# vendor/ghostty/macos/GhosttyKit.xcframework (see the error message for how to
# get it). Sparkle is fetched by SwiftPM.

DEFAULT_SIGNING_IDENTITY="Developer ID Application: Denti.AI Technology Inc (45N4N4R4C3)"

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
RESOURCES_SRC="$PROJECT_ROOT/MaQuake/Resources"
ENTITLEMENTS="$RESOURCES_SRC/MaQuake.entitlements"
GHOSTTYKIT="$PROJECT_ROOT/vendor/ghostty/macos/GhosttyKit.xcframework"
PRODUCTS_DIR="$PROJECT_ROOT/.build/apple/Products/Release"
SPARKLE_SRC="$PROJECT_ROOT/.build/artifacts/sparkle/Sparkle/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework"
PLISTBUDDY=/usr/libexec/PlistBuddy

die() {
    echo "error: $*" >&2
    exit 1
}

usage() {
    sed -n '4,14p' "$0" | sed 's/^# \{0,1\}//'
}

# --- Arguments ---------------------------------------------------------------

ARCHS=()
INSTALL=0
while [ $# -gt 0 ]; do
    case "$1" in
        --arch)
            [ $# -ge 2 ] || die "--arch needs a value (arm64 or x86_64)"
            case "$2" in
                arm64|x86_64) ARCHS=("$2") ;;
                *) die "unsupported architecture '$2' (use arm64 or x86_64, or --universal)" ;;
            esac
            shift 2
            ;;
        --arch=*)
            set -- --arch "${1#--arch=}" "${@:2}"
            ;;
        --universal)
            ARCHS=(arm64 x86_64)
            shift
            ;;
        --install)
            INSTALL=1
            shift
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            usage >&2
            die "unknown argument '$1'"
            ;;
    esac
done

if [ ${#ARCHS[@]} -eq 0 ]; then
    case "$(uname -m)" in
        arm64) ARCHS=(arm64) ;;
        x86_64) ARCHS=(x86_64) ;;
        *) die "unsupported host architecture '$(uname -m)'; pass --arch" ;;
    esac
fi

if [ "$INSTALL" -eq 1 ]; then
    APP_NAME="Macuake_dev"
else
    APP_NAME="Macuake"
fi
APP_BUNDLE="$PROJECT_ROOT/build/$APP_NAME.app"
INSTALL_PATH="/Applications/$APP_NAME.app"

# --- Prerequisites -----------------------------------------------------------

for tool in xcrun swift codesign install_name_tool otool lipo plutil ditto; do
    command -v "$tool" >/dev/null 2>&1 \
        || die "'$tool' not found. Install Xcode from the App Store or developer.apple.com."
done
# swift build --build-system xcode needs full Xcode, not just the command line tools.
xcodebuild -version >/dev/null 2>&1 \
    || die "full Xcode is required (active developer dir: $(xcode-select -p 2>/dev/null || echo none)).
Install Xcode and select it with: sudo xcode-select -s /Applications/Xcode.app"

if [ ! -d "$GHOSTTYKIT" ]; then
    zig_note="zig is not installed (brew install zig@0.15)"
    command -v zig >/dev/null 2>&1 && zig_note="zig found: $(zig version 2>/dev/null || echo unknown version)"
    die "GhosttyKit.xcframework not found at ${GHOSTTYKIT#"$PROJECT_ROOT"/}.
Get it with:
    git submodule update --init vendor/ghostty
    ./scripts/download-ghosttykit.sh    # prebuilt, falls back to building from source
or build it from source (needs zig 0.15.x; $zig_note):
    ./scripts/build-ghostty.sh --universal"
fi

GHOSTTY_ARCHS="$(plutil -extract AvailableLibraries.0.SupportedArchitectures json -o - "$GHOSTTYKIT/Info.plist" 2>/dev/null || true)"
for arch in "${ARCHS[@]}"; do
    case "$GHOSTTY_ARCHS" in
        *"\"$arch\""*) ;;
        *) die "GhosttyKit.xcframework has no $arch slice (has: ${GHOSTTY_ARCHS:-unknown}).
Rebuild it with ./scripts/build-ghostty.sh --universal, or build for an architecture it has." ;;
    esac
done

# Signing mode, decided up front so the log says what kind of app this is.
if [ -n "${SIGNING_IDENTITY:-}" ]; then
    security find-identity -v -p codesigning | grep -qF "$SIGNING_IDENTITY" \
        || die "SIGNING_IDENTITY '$SIGNING_IDENTITY' is not a valid codesigning identity in the keychain.
List them with: security find-identity -v -p codesigning"
    SIGN_ID="$SIGNING_IDENTITY"
elif security find-identity -v -p codesigning | grep -qF "\"$DEFAULT_SIGNING_IDENTITY\""; then
    SIGN_ID="$DEFAULT_SIGNING_IDENTITY"
else
    SIGN_ID="-"
fi
if [ "$SIGN_ID" = "-" ]; then
    RUNTIME_OPTS=()
    echo "==> Signing mode: ad-hoc (no Developer ID identity found); runs on this Mac only"
else
    RUNTIME_OPTS=(--options runtime)
    echo "==> Signing mode: $SIGN_ID (hardened runtime)"
fi

# --- Build -------------------------------------------------------------------

cd "$PROJECT_ROOT"

ARCH_FLAGS=()
for arch in "${ARCHS[@]}"; do
    ARCH_FLAGS+=(--arch "$arch")
done

# The pinned MCP swift-sdk does not compile in the Swift 6 language mode that
# newer toolchains apply to it. Macuake itself is already Swift 5 mode
# (tools-version 5.10), so forcing 5 for every target is safe on older
# toolchains and required on newer ones.
SWIFT_MODE_FLAGS=(-Xswiftc -swift-version -Xswiftc 5)

echo "==> Building release (${ARCHS[*]})..."
swift build --build-system xcode -c release "${ARCH_FLAGS[@]}" "${SWIFT_MODE_FLAGS[@]}"

BUILT_BINARY="$PRODUCTS_DIR/Macuake"
[ -f "$BUILT_BINARY" ] || die "build succeeded but $BUILT_BINARY is missing"
for arch in "${ARCHS[@]}"; do
    lipo "$BUILT_BINARY" -verify_arch "$arch" || die "built binary has no $arch slice"
done
[ -d "$SPARKLE_SRC" ] || die "Sparkle.framework not found at ${SPARKLE_SRC#"$PROJECT_ROOT"/}.
SwiftPM should have downloaded it; try: swift package resolve"

# --- Assemble the bundle (everything that changes it happens before signing) --

echo "==> Assembling $APP_BUNDLE..."
rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources" "$APP_BUNDLE/Contents/Frameworks"

BINARY="$APP_BUNDLE/Contents/MacOS/$APP_NAME"
cp "$BUILT_BINARY" "$BINARY"

PLIST="$APP_BUNDLE/Contents/Info.plist"
cp "$RESOURCES_SRC/Info.plist" "$PLIST"
set_plist() { # key type value
    "$PLISTBUDDY" -c "Set :$1 $3" "$PLIST" 2>/dev/null \
        || "$PLISTBUDDY" -c "Add :$1 $2 $3" "$PLIST"
}
set_plist CFBundleExecutable string "$APP_NAME"
set_plist CFBundlePackageType string APPL

cp "$RESOURCES_SRC/maquake.icns" "$APP_BUNDLE/Contents/Resources/"

for bundle in "$PRODUCTS_DIR"/*.bundle; do
    [ -d "$bundle" ] || continue
    name="$(basename "$bundle")"
    # A bundle without Info.plist can't be signed as a bundle; it would fail
    # strict verification, so leave it out loudly rather than silently.
    if [ ! -f "$bundle/Info.plist" ] && [ ! -f "$bundle/Contents/Info.plist" ]; then
        echo "    warning: skipping $name (no Info.plist)"
        continue
    fi
    ditto "$bundle" "$APP_BUNDLE/Contents/Resources/$name"
    echo "    resources: $name"
done

ditto "$SPARKLE_SRC" "$APP_BUNDLE/Contents/Frameworks/Sparkle.framework"
echo "    framework: Sparkle.framework"

if ! otool -l "$BINARY" | grep -q "path @executable_path/../Frameworks "; then
    install_name_tool -add_rpath "@executable_path/../Frameworks" "$BINARY"
fi

# Swift runtime libraries the binary loads through @rpath (back-deployment
# shims such as libswiftCompatibilitySpan) are missing from /usr/lib/swift on
# older macOS releases, so embed them the way Xcode does, then check that every
# one the binary names is present with every architecture being built.
FRAMEWORKS_DIR="$APP_BUNDLE/Contents/Frameworks"
xcrun swift-stdlib-tool --copy --platform macosx \
    --scan-executable "$BINARY" --destination "$FRAMEWORKS_DIR" \
    || die "swift-stdlib-tool could not copy the Swift runtime libraries"
for lib in $(otool -L "$BINARY" | awk '$1 ~ /^@rpath\/libswift.*\.dylib$/ { sub("@rpath/", "", $1); print $1 }'); do
    [ -f "$FRAMEWORKS_DIR/$lib" ] \
        || die "$BINARY links @rpath/$lib, but the toolchain at $(xcrun --find swift) doesn't provide it.
Install full Xcode with a Swift 6.x toolchain and select it with: sudo xcode-select -s /Applications/Xcode.app"
    for arch in "${ARCHS[@]}"; do
        lipo "$FRAMEWORKS_DIR/$lib" -verify_arch "$arch" \
            || die "embedded $lib has no $arch slice"
    done
    echo "    swift runtime: $lib"
done

# --- Sign inside-out and verify ----------------------------------------------

echo "==> Signing..."
sign() {
    codesign --force --sign "$SIGN_ID" "$@"
}

for bundle in "$APP_BUNDLE"/Contents/Resources/*.bundle; do
    [ -d "$bundle" ] || continue
    sign "$bundle"
done

for dylib in "$FRAMEWORKS_DIR"/*.dylib; do
    [ -f "$dylib" ] || continue
    sign "$dylib"
done

SPARKLE_B="$APP_BUNDLE/Contents/Frameworks/Sparkle.framework/Versions/B"
for component in \
    "$SPARKLE_B/XPCServices/Installer.xpc" \
    "$SPARKLE_B/XPCServices/Downloader.xpc" \
    "$SPARKLE_B/Autoupdate" \
    "$SPARKLE_B/Updater.app" \
    "$APP_BUNDLE/Contents/Frameworks/Sparkle.framework"; do
    [ -e "$component" ] || die "expected Sparkle component missing: ${component#"$APP_BUNDLE"/}"
    sign ${RUNTIME_OPTS[@]+"${RUNTIME_OPTS[@]}"} "$component"
done

sign ${RUNTIME_OPTS[@]+"${RUNTIME_OPTS[@]}"} --entitlements "$ENTITLEMENTS" "$APP_BUNDLE"

codesign --verify --deep --strict --verbose=2 "$APP_BUNDLE"
echo "==> Built and verified: $APP_BUNDLE"

if [ "$INSTALL" -eq 0 ]; then
    echo "Done (build only; pass --install to install to /Applications)."
    exit 0
fi

# --- Install -----------------------------------------------------------------

# Quit the installed copy the normal way so it can ask about running work.
# It is addressed by path because a Homebrew Macuake may share its bundle id.
# Never force-kill: if it is still running (the quit was cancelled, or this
# terminal isn't allowed to send it Apple Events), stop and let the user decide.
if pgrep -x "$APP_NAME" >/dev/null; then
    echo "==> Asking $APP_NAME to quit (answer its prompt if it shows one)..."
    # One 30-second deadline covers both the Apple Event and the wait. The app
    # may hold the quit reply while its confirmation is up, so don't let
    # osascript sit out the default two-minute Apple Event timeout.
    quit_deadline=$((SECONDS + 30))
    osascript \
        -e "with timeout of 5 seconds" \
        -e "tell application \"$INSTALL_PATH\" to quit" \
        -e "end timeout" >/dev/null 2>&1 || true
    while [ "$SECONDS" -lt "$quit_deadline" ] && pgrep -x "$APP_NAME" >/dev/null; do
        sleep 0.5
    done
    if pgrep -x "$APP_NAME" >/dev/null; then
        die "$APP_NAME is still running, so nothing was installed. Quit it and run again.
The new build is ready at $APP_BUNDLE."
    fi
fi

# Stage the copy beside the target (same volume, so the swaps are renames),
# verify it, then swap it in, keeping the old install until the new one is in
# place and restoring it if the swap fails.
echo "==> Installing to $INSTALL_PATH..."
INSTALL_DIR="$(dirname "$INSTALL_PATH")"

# Only one --install may swap this destination at a time: if two interleave,
# `mv` moves one bundle inside the other's and both report success. mkdir is
# atomic, so the lock is a directory beside the target holding the owner's PID.
INSTALL_LOCK="$INSTALL_DIR/.$APP_NAME.install.lock"
if ! mkdir "$INSTALL_LOCK" 2>/dev/null; then
    lock_pid="$(cat "$INSTALL_LOCK/pid" 2>/dev/null || true)"
    if [ -n "$lock_pid" ] && kill -0 "$lock_pid" 2>/dev/null; then
        die "another install to $INSTALL_PATH is running (PID $lock_pid). Wait for it, then run again.
The new build is ready at $APP_BUNDLE."
    fi
    die "an install lock exists at $INSTALL_LOCK${lock_pid:+ (left by PID $lock_pid, no longer running)}.
If no other install is running, remove that directory and run again. The new build is ready at $APP_BUNDLE."
fi
echo "$$" > "$INSTALL_LOCK/pid"
release_install_lock() {
    rm -rf "$INSTALL_LOCK"
}
trap release_install_lock EXIT
trap 'release_install_lock; exit 130' INT HUP TERM

STAGE_DIR="$(mktemp -d "$INSTALL_DIR/.$APP_NAME.install.XXXXXX")" \
    || die "can't write to $INSTALL_DIR"
STAGED="$STAGE_DIR/$APP_NAME.app"
PREVIOUS="$STAGE_DIR/previous.app"

if ! ditto "$APP_BUNDLE" "$STAGED" \
    || ! codesign --verify --deep --strict --verbose=2 "$STAGED"; then
    rm -rf "$STAGE_DIR"
    die "copying or verifying the new app failed; $INSTALL_PATH was left as it was"
fi

# macOS has no command-line atomic directory exchange, so the swap is two
# renames. If the script exits or is interrupted between them, put the previous
# app back. (Only a SIGKILL or power loss in that instant can still leave the
# old app inside $STAGE_DIR.)
restore_previous_install() {
    if [ ! -e "$INSTALL_PATH" ] && [ -e "$PREVIOUS" ]; then
        if ! mv "$PREVIOUS" "$INSTALL_PATH"; then
            echo "error: restoring the previous app failed; it is at $PREVIOUS" >&2
            return 1
        fi
    fi
    rm -rf "$STAGE_DIR"
}
trap 'restore_previous_install; release_install_lock' EXIT
trap 'restore_previous_install; release_install_lock; exit 130' INT HUP TERM

if [ -e "$INSTALL_PATH" ] && ! mv "$INSTALL_PATH" "$PREVIOUS"; then
    die "couldn't move the existing $INSTALL_PATH aside; it was left as it was"
fi
# If the target reappeared, mv would put the new app inside it rather than in its place.
if [ -e "$INSTALL_PATH" ] || ! mv "$STAGED" "$INSTALL_PATH"; then
    if [ -e "$INSTALL_PATH" ] && [ -e "$PREVIOUS" ]; then
        trap release_install_lock EXIT
        trap 'release_install_lock; exit 130' INT HUP TERM
        die "something else created $INSTALL_PATH during the install, so the new app was not moved in.
The previous app is kept at $PREVIOUS."
    fi
    restore_previous_install || exit 1
    die "moving the new app into place failed; $INSTALL_PATH is as it was before"
fi
# Keep the previous app until the new one is really in place.
if [ ! -x "$INSTALL_PATH/Contents/MacOS/$APP_NAME" ]; then
    trap release_install_lock EXIT
    trap 'release_install_lock; exit 130' INT HUP TERM
    kept=""
    [ -e "$PREVIOUS" ] && kept="
The previous app is kept at $PREVIOUS."
    die "$INSTALL_PATH has no Contents/MacOS/$APP_NAME after the move, so the install is incomplete.$kept"
fi
trap - EXIT INT HUP TERM
rm -rf "$STAGE_DIR"
release_install_lock

echo "==> Installed and verified: $INSTALL_PATH"
echo "Done."
