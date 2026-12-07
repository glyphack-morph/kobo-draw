#!/usr/bin/env bash
# Installs the latest kobo-draw release on a Mac:
#   - the hub, kobodraw-hub, into ~/.local/bin (or KOBODRAW_BIN_DIR)
#   - the Hammerspoon Spoon, when ~/.hammerspoon exists
#   - the KOReader plugin, when a Kobo is connected over USB
# Run it again to update. Nothing here needs sudo.
set -euo pipefail

repo="${KOBODRAW_REPO:-glyphack-morph/kobo-draw}"
base="https://github.com/$repo/releases/latest/download"
bin_dir="${KOBODRAW_BIN_DIR:-$HOME/.local/bin}"
kobo="${KOBODRAW_KOBO:-/Volumes/KOBOeReader}"

if [ "$(uname -s)" != "Darwin" ]; then
  echo "This installer is for macOS. On other systems build the hub from source, see README.md." >&2
  exit 1
fi

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

fetch() {
  curl -fsSL "$base/$1" -o "$tmp/$1"
}

echo "Installing the hub into $bin_dir"
fetch kobodraw-hub-macos.zip
mkdir -p "$bin_dir"
unzip -qo "$tmp/kobodraw-hub-macos.zip" -d "$tmp/hub"
install -m 755 "$tmp/hub/kobodraw-hub" "$bin_dir/kobodraw-hub"

if [ -d "$HOME/.hammerspoon" ]; then
  echo "Installing the Spoon into ~/.hammerspoon/Spoons"
  fetch KoboDraw.spoon.zip
  mkdir -p "$HOME/.hammerspoon/Spoons"
  rm -rf "$HOME/.hammerspoon/Spoons/KoboDraw.spoon"
  unzip -qo "$tmp/KoboDraw.spoon.zip" -d "$HOME/.hammerspoon/Spoons"
else
  echo "No ~/.hammerspoon folder: skipping the Spoon. Install Hammerspoon and run this again to get it."
fi

plugins="$kobo/.adds/koreader/plugins"
if [ -d "$plugins" ]; then
  echo "Installing the plugin on the Kobo"
  fetch kobodraw.koplugin.zip
  rm -rf "$plugins/kobodraw.koplugin"
  unzip -qo "$tmp/kobodraw.koplugin.zip" -d "$plugins"
  echo "Eject the Kobo and restart KOReader."
else
  echo "No Kobo with KOReader at $kobo: skipping the plugin. Connect it over USB and run this again,"
  echo "or unzip kobodraw.koplugin.zip from the release page into .adds/koreader/plugins on the Kobo."
fi

case ":$PATH:" in
  *":$bin_dir:"*) ;;
  *) echo "Note: $bin_dir is not on your PATH. Hammerspoon finds the hub there anyway." ;;
esac
echo "Done. If the hub was already running, pick Restart hub in the KoboDraw chooser and reload the Hammerspoon config."
