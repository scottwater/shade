#!/usr/bin/env bash
set -euo pipefail

# Refresh vendor/ghostty-resources/ from the pinned Ghostty source, so the
# shell integration, terminfo and themes Shade bundles match the libghostty it
# links. Run this whenever the vendor/ghostty submodule is bumped.
#
# Usage: scripts/update-ghostty-resources.sh [--check] [--source DIR]
#
#   (no options)   Rewrite vendor/ghostty-resources/ from the vendor/ghostty
#                  submodule, which must be checked out at the pinned commit.
#   --check        Change nothing; exit 1 if vendor/ghostty-resources/ doesn't
#                  match the pinned source. CI runs this.
#   --source DIR   Read a Ghostty checkout at DIR instead of the submodule. Its
#                  HEAD must still be the commit this Shade commit pins.
#
# Themes are a separate download that Ghostty's build fetches. This records its
# URL (from the source's build.zig.zon) and sha256 in themes.lock;
# build-install.sh downloads it and refuses any file with another digest. When
# the URL changes, the new digest is taken from a fresh download, so check it
# against a source you trust before committing.

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
DEST="$PROJECT_ROOT/vendor/ghostty-resources"

# shellcheck source=scripts/ghostty-submodule.sh
. "$SCRIPT_DIR/ghostty-submodule.sh"

die() {
    echo "error: $*" >&2
    exit 1
}

usage() {
    sed -n '8,15p' "$0" | sed 's/^# \{0,1\}//'
}

MODE=update
SOURCE=""
while [ $# -gt 0 ]; do
    case "$1" in
        --check) MODE=check; shift ;;
        --source)
            [ $# -ge 2 ] || die "--source needs a directory"
            SOURCE="$2"
            shift 2
            ;;
        -h|--help) usage; exit 0 ;;
        *) usage >&2; die "unknown argument '$1'" ;;
    esac
done

# --- Find the source at the pinned commit ----------------------------------

if [ -n "$SOURCE" ]; then
    SOURCE="$(cd "$SOURCE" && pwd)" || die "no such directory: $SOURCE"
    read -r _ _ PINNED _ <<<"$(git -C "$PROJECT_ROOT" ls-tree HEAD vendor/ghostty)"
    [ -n "${PINNED:-}" ] || die "can't find the pinned vendor/ghostty commit"
    ACTUAL="$(git -C "$SOURCE" rev-parse --verify HEAD)" || die "$SOURCE is not a git checkout"
    [ "$ACTUAL" = "$PINNED" ] || die "$SOURCE is at $ACTUAL, but this Shade commit pins $PINNED"
    SHA="$PINNED"
else
    SHA="$(ghostty_submodule_sha "$PROJECT_ROOT")" || exit 1
    SOURCE="$PROJECT_ROOT/vendor/ghostty"
fi

THEMES_URL="$(awk '
    /\.iterm2_themes[[:space:]]*=/ { in_themes = 1 }
    in_themes && /\.url[[:space:]]*=/ {
        match($0, /"[^"]+"/)
        print substr($0, RSTART + 1, RLENGTH - 2)
        exit
    }
' "$SOURCE/build.zig.zon")"
[ -n "$THEMES_URL" ] || die "no iterm2_themes URL in $SOURCE/build.zig.zon"

# --- Generate into a private dir ---------------------------------------------

WORK="$(mktemp -d "${TMPDIR:-/tmp}/ghostty-resources.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
OUT="$WORK/ghostty-resources"
mkdir "$OUT"

# Ghostty's build installs src/shell-integration without its .md files.
rsync -a --exclude '*.md' "$SOURCE/src/shell-integration/" "$OUT/shell-integration/"
python3 -I "$SCRIPT_DIR/ghostty-terminfo.py" "$SOURCE" >"$OUT/ghostty.terminfo"
mkdir "$WORK/terminfo"
tic -x -o "$WORK/terminfo" "$OUT/ghostty.terminfo" 2>/dev/null \
    || die "tic rejected the generated terminfo"
echo "$SHA" >"$OUT/GHOSTTY_COMMIT"

# The digest only changes when the URL does; otherwise keep the pinned one.
OLD_URL="" OLD_DIGEST=""
if [ -f "$DEST/themes.lock" ]; then
    read -r OLD_DIGEST OLD_URL <"$DEST/themes.lock"
fi

if [ "$MODE" = check ]; then
    [ "$THEMES_URL" = "$OLD_URL" ] \
        || die "themes.lock names $OLD_URL, but Ghostty $SHA uses $THEMES_URL. Run scripts/update-ghostty-resources.sh."
    echo "$OLD_DIGEST  $OLD_URL" >"$OUT/themes.lock"
    cp "$DEST/README.md" "$OUT/README.md" 2>/dev/null || true
    if ! diff -r "$DEST" "$OUT" >&2; then
        die "vendor/ghostty-resources/ doesn't match Ghostty $SHA. Run scripts/update-ghostty-resources.sh and commit the result."
    fi
    echo "vendor/ghostty-resources/ matches Ghostty $SHA."
    exit 0
fi

if [ "$THEMES_URL" = "$OLD_URL" ]; then
    DIGEST="$OLD_DIGEST"
else
    echo "Themes URL changed; downloading $THEMES_URL to pin its digest..."
    curl -fsSL -o "$WORK/themes.tgz" "$THEMES_URL" || die "could not download $THEMES_URL"
    DIGEST="$(shasum -a 256 "$WORK/themes.tgz" | awk '{ print $1 }')"
    echo "Pinned themes digest $DIGEST. Check it against a source you trust before committing."
fi
echo "$DIGEST  $THEMES_URL" >"$OUT/themes.lock"

# --- Swap the new files in, keeping the hand-written README ------------------

mkdir -p "$DEST"
rm -rf "$DEST/shell-integration"
mv "$OUT/shell-integration" "$DEST/shell-integration"
for file in ghostty.terminfo GHOSTTY_COMMIT themes.lock; do
    mv "$OUT/$file" "$DEST/$file"
done
echo "Updated vendor/ghostty-resources/ from Ghostty $SHA."
