#!/usr/bin/env bash
# Makes server/web/excalidraw, which is kept in git: the hub builds without
# npm. Run it after a change of a version in package.json (npm install
# --package-lock-only --ignore-scripts writes the lock). Needs node.
set -euo pipefail
cd "$(dirname "$0")"
npm ci --ignore-scripts --no-audit --no-fund
out=../web/excalidraw
dist=node_modules/@excalidraw/excalidraw/dist/prod
rm -rf "$out"
# The package comes with the settings of excalidraw.com, a Google key for its
# storage among them. Nothing here reads that one, and GitHub warns of it.
perl -pi -e "s/(VITE_APP_FIREBASE_CONFIG:)'[^']*'/\$1\"\"/" "$dist"/chunk-*.js
bundle() {
  npx esbuild "$@" --bundle --format=esm --minify --target=es2022 --legal-comments=eof \
    --define:process.env.NODE_ENV='"production"' --log-level=warning
}
# The Mermaid dialog, loaded when it opens, in one file instead of a hundred.
bundle @excalidraw/mermaid-to-excalidraw --outfile="$out/mermaid.js"
# The page is in English: of the languages it gets that one.
bundle "$dist"/locales/en-*.js --outdir="$out/locales"
bundle excalidraw=entry.js --splitting --outdir="$out" --external:'./locales/*' \
  --alias:@excalidraw/mermaid-to-excalidraw=./mermaid.js --external:./mermaid.js
cp "$dist/index.css" "$out/excalidraw.css"
# Xiaolai, for Chinese and Japanese by hand, is 13 MB: the system's font does.
cp -R "$dist/fonts" "$out/fonts"
rm -r "$out/fonts/Xiaolai"
