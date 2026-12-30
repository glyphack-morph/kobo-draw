#!/usr/bin/env bash
# Attaches the files in dist/ to the GitHub release of the tag being built.
# The build jobs of the release workflow run it: whichever comes first
# makes the release, the others add their files. A tag with a pre-release
# part (v0.14.0-book.1) is published as a pre-release.
set -eo pipefail

# Empty or --prerelease, expanded unquoted on purpose.
pre=""
if [[ "$GITHUB_REF_NAME" == *-* ]]; then
  pre="--prerelease"
fi
gh release create "$GITHUB_REF_NAME" dist/* --title "$GITHUB_REF_NAME" --generate-notes $pre \
  || gh release upload "$GITHUB_REF_NAME" dist/* --clobber
