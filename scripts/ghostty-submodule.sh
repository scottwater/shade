# shellcheck shell=bash
# Sourced by download-ghosttykit.sh and build-ghostty.sh; not run directly.
#
# ghostty_submodule_sha PROJECT_ROOT
#   Prints the Ghostty commit the vendor/ghostty submodule is checked out at,
#   after checking that it is an initialized checkout at the commit the
#   superproject records. Otherwise prints an actionable error to stderr and
#   returns 1.
#
# Set GHOSTTY_ALLOW_UNPINNED=1 to accept a checkout at a different commit
# (for example while bumping the submodule). The mismatch is still reported.

GHOSTTY_SUBMODULE_PATH="vendor/ghostty"
GHOSTTY_SUBMODULE_INIT_CMD="git submodule update --init --recursive $GHOSTTY_SUBMODULE_PATH"

ghostty_submodule_sha() {
    local root="$1"
    local dir="$root/$GHOSTTY_SUBMODULE_PATH"

    # The commit the superproject pins, from its HEAD tree (mode 160000 = gitlink).
    local entry mode type expected
    entry="$(git -C "$root" ls-tree HEAD "$GHOSTTY_SUBMODULE_PATH" 2>/dev/null || true)"
    read -r mode type expected _ <<<"$entry"
    if [ "${mode:-}" != "160000" ] || [ "${type:-}" != "commit" ] || [ -z "${expected:-}" ]; then
        echo "Error: can't find the pinned $GHOSTTY_SUBMODULE_PATH commit in $root." >&2
        echo "This needs a git clone of macuake (not a source archive) with the submodule recorded at HEAD." >&2
        return 1
    fi

    # An uninitialized submodule is an empty directory (or one holding only an
    # untracked macos/ build output). Running git inside it would resolve the
    # parent repository, so require the checkout to be its own work tree.
    local toplevel physical
    physical="$(cd "$dir" 2>/dev/null && pwd -P || true)"
    toplevel="$(git -C "$dir" rev-parse --show-toplevel 2>/dev/null || true)"
    if [ ! -e "$dir/.git" ] || [ -z "$physical" ] || [ "$toplevel" != "$physical" ]; then
        echo "Error: the $GHOSTTY_SUBMODULE_PATH submodule is not initialized." >&2
        echo "Run: $GHOSTTY_SUBMODULE_INIT_CMD" >&2
        return 1
    fi

    local actual
    if ! actual="$(git -C "$dir" rev-parse --verify --quiet HEAD)"; then
        echo "Error: the $GHOSTTY_SUBMODULE_PATH submodule has no checked-out commit." >&2
        echo "Run: $GHOSTTY_SUBMODULE_INIT_CMD" >&2
        return 1
    fi

    if [ "$actual" != "$expected" ]; then
        if [ "${GHOSTTY_ALLOW_UNPINNED:-}" = "1" ]; then
            echo "Warning: $GHOSTTY_SUBMODULE_PATH is at ${actual:0:12}, not the pinned ${expected:0:12} (GHOSTTY_ALLOW_UNPINNED=1)." >&2
        else
            echo "Error: $GHOSTTY_SUBMODULE_PATH is at $actual," >&2
            echo "but this macuake commit pins $expected." >&2
            echo "Run: $GHOSTTY_SUBMODULE_INIT_CMD" >&2
            echo "(If you are bumping Ghostty on purpose, commit the new submodule pointer first.)" >&2
            return 1
        fi
    fi

    echo "$actual"
}
