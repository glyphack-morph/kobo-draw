#!/usr/bin/env bash
# Installs the latest kobo-draw release on a Mac:
#   - the hub, kobodraw-hub, into ~/.local/bin (or KOBODRAW_BIN_DIR), and
#     kobodraw-reader beside it, which reads handwriting for the search in
#     Obsidian
#   - the Hammerspoon 2 Spoon, when ~/.config/Hammerspoon2 exists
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
if fetch kobodraw-reader-macos.zip 2>/dev/null; then
  unzip -qo "$tmp/kobodraw-reader-macos.zip" -d "$tmp/hub"
  install -m 755 "$tmp/hub/kobodraw-reader" "$bin_dir/kobodraw-reader"
else
  echo "This release has no handwriting reader (yet); an installed one stays. Run this again later to get it."
fi

config="$HOME/.config/Hammerspoon2"
if [ -d "$config" ]; then
  echo "Installing the Spoon into ~/.config/Hammerspoon2/Spoons"
  fetch KoboDraw.spoon2.zip
  unzip -qo "$tmp/KoboDraw.spoon2.zip" -d "$tmp"
  mkdir -p "$config/Spoons"
  rm -rf "$config/Spoons/KoboDraw"
  mv "$tmp/KoboDraw.spoon2" "$config/Spoons/KoboDraw"
  # The config may be split over several files.
  if grep -rq --include='*.js' --exclude-dir=Spoons KoboDraw "$config/"; then
    echo "Reload the Hammerspoon 2 config"
  else
    echo "Add these lines to ~/.config/Hammerspoon2/init.js and reload the config:"
    cat "$config/Spoons/KoboDraw/snippet.js"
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
