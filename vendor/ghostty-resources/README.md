# Ghostty resources

Shade bundles these files so it works the same whether or not Ghostty is installed. They come from the Ghostty commit in `GHOSTTY_COMMIT`, which is the commit `vendor/ghostty` pins, so they match the libghostty Shade links.

- `shell-integration/`: Ghostty's shell integration scripts, copied from `src/shell-integration`.
- `ghostty.terminfo`: the `xterm-ghostty` terminfo source, generated from `src/terminfo/ghostty.zig` by `scripts/ghostty-terminfo.py`.
- `themes.lock`: the sha256 and URL of the themes archive that Ghostty's build downloads.

`scripts/build-install.sh` puts them in the app the way Ghostty.app lays them out: `Contents/Resources/ghostty/{shell-integration,themes}` and the compiled terminfo in `Contents/Resources/terminfo`. It also adds `Contents/MacOS/ghostty`, a link to Shade's binary, because the shell integration runs `$GHOSTTY_BIN_DIR/ghostty` for CLI actions such as `+ssh-cache`.

Don't edit these files by hand. After bumping the `vendor/ghostty` submodule, run `scripts/update-ghostty-resources.sh` and commit the result. CI runs it with `--check`.
