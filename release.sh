#!/bin/bash
# Publishes a new LockIt build to GitHub Releases and its Sparkle feed.
# Usage: ./release.sh "Release notes"
set -euo pipefail
cd "$(dirname "$0")"

repo="manavponnekanti/LockIt"
notes="${1:-}"
[[ -n "$notes" ]] || { printf 'Usage: %s "Release notes"\n' "$0" >&2; exit 1; }
[[ -z "$(git status --porcelain)" ]] || { echo "Commit or stash changes first." >&2; exit 1; }

plist=Info.plist
version=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" "$plist")
build=$(( $(/usr/libexec/PlistBuddy -c "Print CFBundleVersion" "$plist") + 1 ))
/usr/libexec/PlistBuddy -c "Set CFBundleVersion $build" "$plist"
tag="v$version-$build"

./build-app.sh

# The feed lists only this build; Sparkle needs just the newest item.
staging="dist/release-$build"
rm -rf "$staging"
mkdir -p "$staging/feed"
cp dist/LockIt.dmg "$staging/feed/LockIt-$version-$build.dmg"
cp dist/LockIt.dmg "$staging/LockIt.dmg"
printf '%s\n' "$notes" > "$staging/feed/LockIt-$version-$build.txt"
sparkle_bin=".build/native-$(uname -m)/artifacts/sparkle/Sparkle/bin"
[[ -x "$sparkle_bin/generate_appcast" ]] || sparkle_bin=".build/native-arm64/artifacts/sparkle/Sparkle/bin"
"$sparkle_bin/generate_appcast" --account LockIt --embed-release-notes \
    --download-url-prefix "https://github.com/$repo/releases/download/$tag/" "$staging/feed"

git commit -qm "Release $tag" -- "$plist"
git tag "$tag"
git push -q origin HEAD "$tag"

# LockIt.dmg gives first-time installs a stable link: releases/latest/download/LockIt.dmg
gh release create "$tag" --repo "$repo" --title "LockIt $version ($build)" --notes "$notes" --latest \
    "$staging/feed/LockIt-$version-$build.dmg" "$staging/feed/appcast.xml" "$staging/LockIt.dmg"
echo "Published $tag"
