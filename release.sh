#!/bin/zsh
# Builds, checks and publishes the version in Resources/Info.plist as a release on GitHub.
#   ./release.sh notes.md
# Only on the Mac with the certificate: installed copies accept no update without it.
set -euo pipefail
cd "${0:A:h}"
NOTES="${1:?usage: ./release.sh notes.md}"; [[ -s "$NOTES" ]] || { echo "$NOTES is empty" >&2; exit 1; }
NOTES="${NOTES:A}"
source ./app.conf
[[ -f local.sh ]] && source ./local.sh
export BUILD_DIR="${BUILD_DIR:-$PWD/build.noindex}"
V=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" Resources/Info.plist)
[[ -z "$(git status --porcelain)" ]] || { echo "There are uncommitted changes" >&2; exit 1; }
git fetch -q --tags origin
[[ "$(git rev-parse HEAD)" == "$(git rev-parse origin/main)" ]] || { echo "main is not on GitHub yet" >&2; exit 1; }
! git rev-parse -q --verify "refs/tags/v$V" >/dev/null || { echo "v$V is out already: raise the version in Resources/Info.plist" >&2; exit 1; }
./build.sh --no-install
scripts/check.sh --certificate
gh release create "v$V" "$BUILD_DIR/$NAME.dmg" -R "zzuuuiii/$NAME" --title "$NAME $V" --notes-file "$NOTES" --target "$(git rev-parse HEAD)"
