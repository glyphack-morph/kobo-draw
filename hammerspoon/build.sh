#!/usr/bin/env bash
# Makes the Spoon that Hammerspoon 2 loads, build/KoboDraw.spoon2, from the
# TypeScript in KoboDraw.spoon2. Needs node. The version of spoon.json
# becomes the one given, as the release workflow does with its tag:
#   build.sh [<version>]
set -euo pipefail
cd "$(dirname "$0")"

typescript=7.0.2
# The Hammerspoon 2 version whose API the Spoon is checked against.
hammerspoon=2.0.0-rc.5

types="types/hammerspoon-$hammerspoon.d.ts"
if [ ! -s "$types" ]; then
  rm -rf types
  mkdir types
  curl -fsSL "https://www.hammerspoon.org/2/$hammerspoon/hammerspoon.d.ts" -o types/download
  mv types/download "$types"
fi

rm -rf build
npx --yes -p "typescript@$typescript" tsc -p .
cp KoboDraw.spoon2/{panel.html,spoon.json,snippet.js} build/KoboDraw.spoon2/
if [ -n "${1:-}" ]; then
  sed -i.bak "s/\"version\": \"[^\"]*\"/\"version\": \"${1#v}\"/" build/KoboDraw.spoon2/spoon.json
  rm build/KoboDraw.spoon2/spoon.json.bak
fi
