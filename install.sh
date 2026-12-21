#!/usr/bin/env bash
# Installs the latest kobo-draw release on a Mac:
#   - the hub, kobodraw-hub, into ~/.local/bin (or KOBODRAW_BIN_DIR)
#   - the Hammerspoon Spoon, when ~/.hammerspoon exists
#   - the KOReader plugin, when a Kobo is connected over USB
# Run it again to update. Nothing here needs sudo.
# KOBODRAW_VERSION=v0.14.0-book.1 installs that version (a release or a
# test version) instead of the latest release.
set -euo pipefail

repo="${KOBODRAW_REPO:-glyphack-morph/kobo-draw}"
version="${KOBODRAW_VERSION:-}"
if [ -z "$version" ]; then
  base="https://github.com/$repo/releases/latest/download"
else
  tag_pattern='^v[0-9A-Za-z.+_-]+$'
  if [[ ! "$version" =~ $tag_pattern ]]; then
    echo "KOBODRAW_VERSION=$version is not a version tag like v0.13.0 or v0.14.0-book.1." >&2
    exit 1
  fi
  base="https://github.com/$repo/releases/download/$version"
fi
bin_dir="${KOBODRAW_BIN_DIR:-$HOME/.local/bin}"
kobo="${KOBODRAW_KOBO:-/Volumes/KOBOeReader}"

if [ "$(uname -s)" != "Darwin" ]; then
  echo "This installer is for macOS. On other systems build the hub from source, see README.md." >&2
  exit 1
fi

if [ -z "$version" ]; then
  echo "Installing the latest kobo-draw release"
else
  echo "Installing kobo-draw $version"
fi

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

fetch() {
  curl -fsSL "$base/$1" -o "$tmp/$1"
}

echo "Installing the hub into $bin_dir"
case "$(uname -m)" in
  arm64|aarch64) hub_asset=kobodraw-hub-macos-arm64.zip ;;
  x86_64|amd64) hub_asset=kobodraw-hub-macos-amd64.zip ;;
  *) echo "Unsupported Mac architecture: $(uname -m)" >&2; exit 1 ;;
esac
if ! curl -fsSL "$base/$hub_asset" -o "$tmp/$hub_asset"; then
  # Older releases shipped one universal binary under this name.
  hub_asset=kobodraw-hub-macos.zip
  fetch "$hub_asset"
fi
mkdir -p "$bin_dir"
unzip -qo "$tmp/$hub_asset" -d "$tmp/hub"
install -m 755 "$tmp/hub/kobodraw-hub" "$bin_dir/kobodraw-hub"

if [ -d "$HOME/.hammerspoon" ]; then
  echo "Installing the Spoon into ~/.hammerspoon/Spoons"
  fetch KoboDraw.spoon.zip
  mkdir -p "$HOME/.hammerspoon/Spoons"
  rm -rf "$HOME/.hammerspoon/Spoons/KoboDraw.spoon"
  unzip -qo "$tmp/KoboDraw.spoon.zip" -d "$HOME/.hammerspoon/Spoons"
  if [ -f "$HOME/.hammerspoon/init.lua" ] && grep -q 'KoboDraw' "$HOME/.hammerspoon/init.lua"; then
    echo "Reload the Hammerspoon config"
  else
    echo "Add these lines to ~/.hammerspoon/init.lua and reload the config:"
    cat "$HOME/.hammerspoon/Spoons/KoboDraw.spoon/snippet.lua"
  fi
else
  "$bin_dir/kobodraw-hub" help quickstart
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
  *) echo "Note: $bin_dir is not on your PATH." ;;
esac
echo "Done."
