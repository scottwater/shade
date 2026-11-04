#!/usr/bin/env bash
set -euo pipefail

# Download a prebuilt GhosttyKit.xcframework from GitHub Releases, verify it
# against a digest pinned in this repo, and install it into vendor/ghostty/macos/.
# Falls back to building from source when the release isn't available.
#
# Trust model: the only thing trusted is scripts/ghosttykit.sha256, which is
# committed here and keyed by the Ghostty submodule commit. The release asset
# itself, and any checksum GitHub or the release shows beside it, come from the
# same mutable place as the asset, so they are not independent trust and are
# never consulted. No pinned digest for the current commit means no install.

usage() {
    cat <<'EOF'
Usage: scripts/download-ghosttykit.sh [--print-digest [TARBALL]]

  (no options)          Install the prebuilt GhosttyKit.xcframework for the pinned
                        Ghostty commit, verified against scripts/ghosttykit.sha256.
  --print-digest        Download the release asset into a private temp dir, check its
                        layout, and print the line to add to scripts/ghosttykit.sha256.
                        Installs nothing.
  --print-digest FILE   Same, for a GhosttyKit.xcframework.tar.gz you already have.

Environment:
  GHOSTTYKIT_REPO       GitHub repo to download from (default: menemy/macuake).
  GHOSTTY_ALLOW_UNPINNED=1
                        Accept a vendor/ghostty checkout at a commit other than the
                        one this macuake commit pins. The digest is still required.
EOF
}

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
GHOSTTY_DIR="$PROJECT_ROOT/vendor/ghostty"
INSTALL_DIR="$GHOSTTY_DIR/macos"
FRAMEWORK="GhosttyKit.xcframework"
XCFRAMEWORK_DIR="$INSTALL_DIR/$FRAMEWORK"
ASSET="$FRAMEWORK.tar.gz"
DIGESTS_FILE="$SCRIPT_DIR/ghosttykit.sha256"
# Upstream publishes ghosttykit-<sha> releases from its build-ghosttykit workflow;
# this fork does not, so GITHUB_REPOSITORY is deliberately not used here.
REPO="${GHOSTTYKIT_REPO:-menemy/macuake}"

# shellcheck source=scripts/ghostty-submodule.sh
. "$SCRIPT_DIR/ghostty-submodule.sh"

die() {
    echo "Error: $*" >&2
    exit 1
}

MODE=install
LOCAL_TARBALL=""
case "${1:-}" in
    "") ;;
    --print-digest)
        MODE=print
        LOCAL_TARBALL="${2:-}"
        [ $# -le 2 ] || { usage >&2; exit 2; }
        ;;
    -h|--help) usage; exit 0 ;;
    *) usage >&2; exit 2 ;;
esac
[ "$MODE" = print ] || [ $# -le 1 ] || { usage >&2; exit 2; }

# 1. The submodule decides which release to use, so check it before anything else.
SHA="$(ghostty_submodule_sha "$PROJECT_ROOT")" || exit 1
TAG="ghosttykit-$SHA"

if [ "$MODE" = install ] && [ -d "$XCFRAMEWORK_DIR" ]; then
    echo "GhosttyKit.xcframework already exists, skipping download."
    echo "(It is not re-verified. Move it aside and rerun to replace it.)"
    exit 0
fi

# 2. Find the pinned digest before downloading anything.
pinned_digest() {
    [ -f "$DIGESTS_FILE" ] || return 0
    awk -v sha="$SHA" '$1 !~ /^#/ && $1 == sha { print $2 }' "$DIGESTS_FILE"
}

if [ "$MODE" = install ]; then
    EXPECTED="$(pinned_digest)"
    if [ "$(printf '%s\n' "$EXPECTED" | grep -c .)" -gt 1 ]; then
        die "${DIGESTS_FILE#"$PROJECT_ROOT"/} has more than one digest for Ghostty $SHA.
Keep exactly one line for that commit (check which digest you trust) and rerun."
    fi
    if [ -z "$EXPECTED" ]; then
        die "no pinned GhosttyKit digest for Ghostty $SHA in ${DIGESTS_FILE#"$PROJECT_ROOT"/}.
Refusing to install an unverified binary. Either build from source:
    ./scripts/build-ghostty.sh --universal
or pin a digest you trust:
    ./scripts/download-ghosttykit.sh --print-digest
then check that digest against a source you trust (for example a digest the
release's maintainer gives you out of band; builds aren't byte-for-byte
reproducible, so your own build won't match), add the printed line to
${DIGESTS_FILE#"$PROJECT_ROOT"/} and commit it."
    fi
    case "$EXPECTED" in
        *[!0-9a-f]*|"") die "malformed digest for $SHA in ${DIGESTS_FILE#"$PROJECT_ROOT"/}: '$EXPECTED'" ;;
    esac
    [ ${#EXPECTED} -eq 64 ] || die "malformed digest for $SHA in ${DIGESTS_FILE#"$PROJECT_ROOT"/}: '$EXPECTED'"
fi

# 3. Work in a private temp dir so concurrent runs can't clobber each other.
WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/ghosttykit.XXXXXX")"
PARTIAL=""
cleanup() {
    rm -rf "$WORK_DIR"
    [ -z "$PARTIAL" ] || rm -rf "$PARTIAL"
}
trap cleanup EXIT

TARBALL="$WORK_DIR/$ASSET"
if [ -n "$LOCAL_TARBALL" ]; then
    [ -f "$LOCAL_TARBALL" ] || die "no such file: $LOCAL_TARBALL"
    cp "$LOCAL_TARBALL" "$TARBALL"
else
    echo "Looking for prebuilt GhosttyKit in $REPO release $TAG..."
    if ! gh release download "$TAG" --repo "$REPO" --pattern "$ASSET" --dir "$WORK_DIR"; then
        if [ "$MODE" = print ]; then
            die "could not download $ASSET from $REPO release $TAG."
        fi
        echo "No prebuilt release found for $TAG"
        echo "Falling back to building from source..."
        echo "Installing zig@0.15 (Ghostty requires 0.15.x)..."
        brew install zig@0.15 2>/dev/null || true
        PATH="$(brew --prefix zig@0.15)/bin:$PATH"
        export PATH
        "$SCRIPT_DIR/build-ghostty.sh"
        exit 0
    fi
    [ -f "$TARBALL" ] || die "the $TAG release has no $ASSET."
fi

ACTUAL="$(shasum -a 256 "$TARBALL" | awk '{ print $1 }')"

# 4. Verify the digest before the archive is even listed.
if [ "$MODE" = install ] && [ "$ACTUAL" != "$EXPECTED" ]; then
    die "$ASSET from $REPO release $TAG does not match the pinned digest.
    expected: $EXPECTED
    got:      $ACTUAL
Nothing was installed. The release asset may have been replaced; don't repin
without finding out why. Build from source instead: ./scripts/build-ghostty.sh --universal"
fi

# 5. Check the archive holds only GhosttyKit.xcframework/..., with no links,
#    absolute paths or '..' components, before extracting it.
ENTRIES="$WORK_DIR/entries"
tar -tzf "$TARBALL" >"$ENTRIES" 2>/dev/null || die "$ASSET is not a readable gzip tar archive."
[ -s "$ENTRIES" ] || die "$ASSET is empty."
# Compare the first path component literally (a regex would let '.' match anything).
if awk -F/ -v fw="$FRAMEWORK" '$1 != fw { bad = 1 } END { exit !bad }' "$ENTRIES" \
    || grep -E '(^|/)\.\.(/|$)' "$ENTRIES" >/dev/null; then
    die "$ASSET has entries outside $FRAMEWORK/; refusing to extract it."
fi
if tar -tvzf "$TARBALL" 2>/dev/null | grep -Ev '^[-d]' >/dev/null \
    || tar -tvzf "$TARBALL" 2>/dev/null | grep -F ' link to ' >/dev/null; then
    die "$ASSET contains links or special files; refusing to extract it."
fi

STAGE="$WORK_DIR/stage"
mkdir "$STAGE"
tar -xzf "$TARBALL" -C "$STAGE" || die "could not extract $ASSET."
STAGED="$STAGE/$FRAMEWORK"

# 6. Check the extracted framework against its own Info.plist: every library it
#    declares must be present with its headers and architectures, and at least
#    one must be for macOS. Fails closed, naming the first missing piece.
plist_value() { # KEYPATH -> prints the raw value (an array prints its count)
    plutil -extract "$1" raw -o - "$STAGED/Info.plist" 2>/dev/null
}
plist_type() {
    plutil -type "$1" "$STAGED/Info.plist" 2>/dev/null
}
# A plist-supplied name must be one plain path component inside the framework.
plain_component() {
    case "$1" in
        ""|.|..|*/*) return 1 ;;
    esac
}
check_layout() {
    local count i key id lib headers platform archs macos=0
    [ -d "$STAGED" ] || { echo "no $FRAMEWORK directory"; return 1; }
    plutil -lint -s "$STAGED/Info.plist" >/dev/null 2>&1 || { echo "missing or invalid Info.plist"; return 1; }
    [ "$(plist_type AvailableLibraries)" = array ] || { echo "Info.plist has no AvailableLibraries array"; return 1; }
    count="$(plist_value AvailableLibraries)"
    [ "${count:-0}" -gt 0 ] || { echo "Info.plist lists no libraries"; return 1; }

    for ((i = 0; i < count; i++)); do
        key="AvailableLibraries.$i"
        id="$(plist_value "$key.LibraryIdentifier")" || { echo "library $i has no LibraryIdentifier"; return 1; }
        lib="$(plist_value "$key.LibraryPath")" || { echo "library $id has no LibraryPath"; return 1; }
        headers="$(plist_value "$key.HeadersPath")" || { echo "library $id has no HeadersPath"; return 1; }
        platform="$(plist_value "$key.SupportedPlatform")" || { echo "library $id has no SupportedPlatform"; return 1; }
        [ "$(plist_type "$key.SupportedArchitectures")" = array ] \
            || { echo "library $id has no SupportedArchitectures"; return 1; }
        archs="$(plist_value "$key.SupportedArchitectures")"
        [ "${archs:-0}" -gt 0 ] || { echo "library $id has empty SupportedArchitectures"; return 1; }
        plain_component "$id" && plain_component "$lib" && plain_component "$headers" \
            || { echo "library '$id' has a path that escapes the framework"; return 1; }
        [ -d "$STAGED/$id" ] || { echo "missing declared library directory $id"; return 1; }
        [ -f "$STAGED/$id/$lib" ] || { echo "missing $id/$lib"; return 1; }
        [ -d "$STAGED/$id/$headers" ] || { echo "missing $id/$headers"; return 1; }
        [ -f "$STAGED/$id/$headers/ghostty.h" ] || { echo "missing $id/$headers/ghostty.h"; return 1; }
        [ -f "$STAGED/$id/$headers/module.modulemap" ] || { echo "missing $id/$headers/module.modulemap"; return 1; }
        [ "$platform" = macos ] && macos=1
    done
    [ "$macos" = 1 ] || { echo "Info.plist declares no macos library"; return 1; }
}
if ! problem="$(check_layout)"; then
    die "$ASSET doesn't have the expected $FRAMEWORK layout ($problem). Nothing was installed."
fi

if [ "$MODE" = print ]; then
    {
        echo "Digest of $ASSET for Ghostty $SHA"
        if [ -n "$LOCAL_TARBALL" ]; then
            echo "(from $LOCAL_TARBALL)."
        else
            echo "(from $REPO release $TAG)."
        fi
        echo "This only says what the file is, not that it is safe. Confirm it against a"
        echo "source you trust before adding this line to ${DIGESTS_FILE#"$PROJECT_ROOT"/}:"
    } >&2
    echo "$SHA  $ACTUAL"
    exit 0
fi

# 7. Install: move into a private dir beside the destination (same filesystem),
#    then rename into place so an interrupted run never leaves a half-copied
#    framework at the final path. BSD mv moves a directory *into* an existing
#    one, so the existence check and rename happen under a mkdir lock.
mkdir -p "$INSTALL_DIR"
PARTIAL="$(mktemp -d "$INSTALL_DIR/.ghosttykit-partial.XXXXXX")"
mv "$STAGED" "$PARTIAL/$FRAMEWORK"
LOCK="$INSTALL_DIR/.ghosttykit-install.lock"
waited=0
until mkdir "$LOCK" 2>/dev/null; do
    [ "$waited" -lt 60 ] || die "another install holds $LOCK. If none is running, remove that directory and rerun."
    sleep 1
    waited=$((waited + 1))
done
trap 'rmdir "$LOCK" 2>/dev/null || true; cleanup' EXIT
if [ -e "$XCFRAMEWORK_DIR" ]; then
    echo "GhosttyKit.xcframework appeared while downloading (another run?); leaving it in place."
    exit 0
fi
mv "$PARTIAL/$FRAMEWORK" "$XCFRAMEWORK_DIR"
echo "Verified $ASSET (sha256 $ACTUAL) from $REPO release $TAG"
echo "Installed $XCFRAMEWORK_DIR"
