#!/bin/zsh
# Builds Queet.app (Apple silicon and Intel).
#   ./build.sh              install into /Applications and restart quietly
#   ./build.sh dmg [file]   create Queet.dmg for distribution
# Signing: if QUEET_IDENTITY is set (e.g. in local.sh), that certificate is used, otherwise ad hoc.
# With a fixed certificate the Accessibility permission survives a rebuild.
set -e; cd "${0:a:h}"
[[ -f local.sh ]] && source ./local.sh
B=~/Library/Caches/Queet-Build; A=$B/Queet.app
rm -rf $B; mkdir -p $A/Contents/MacOS $A/Contents/Resources
cp Info.plist $A/Contents/
cp -R en.lproj de.lproj $A/Contents/Resources/
# Icon with light and dark appearance
# Compile under its own name: actool remembers icons by name, otherwise another app's icon
# with the same name ("Symbol") can end up in the build
cp -R Symbol.icon $B/Queet.icon
xcrun actool $B/Queet.icon --compile $A/Contents/Resources --platform macosx --minimum-deployment-target 14.0 \
  --app-icon Queet --output-partial-info-plist $B/icon.plist >/dev/null
for arch in arm64 x86_64; do
  swiftc -O -target $arch-apple-macos14.0 main.swift Settings.swift Style.swift Updater.swift -o $B/queet-$arch
done
lipo -create $B/queet-arm64 $B/queet-x86_64 -output $A/Contents/MacOS/queet
K=(); [[ -n $QUEET_KEYCHAIN ]] && K=(--keychain $QUEET_KEYCHAIN)
codesign --force -s "${QUEET_IDENTITY:--}" $K $A

if [[ "$1" == dmg ]]; then
  # App, arrow to /Applications and a note about the first launch (layout in dmg/)
  Z="${2:-$PWD/Queet.dmg}"; rm -f "$Z"
  DMGBUILD=$(command -v dmgbuild || true)
  [[ -z $DMGBUILD ]] && python3 -m venv "$B/venv" >/dev/null && "$B/venv/bin/pip" install -q dmgbuild && DMGBUILD="$B/venv/bin/dmgbuild"
  if [[ -n $DMGBUILD ]]; then
    "$DMGBUILD" -s dmg/settings.py -D app=$A -D filesystem=HFS+ -D format=UDZO Queet "$Z" >/dev/null
  else
    S=$B/dmg; mkdir -p $S; cp -R $A $S/; ln -s /Applications $S/Applications
    hdiutil create -volname Queet -srcfolder $S -fs HFS+ -format UDZO -ov "$Z" >/dev/null
  fi
  echo "$Z"; exit 0
fi
# Quit the running helper, replace it (don't overwrite in place: macOS kills it for an
# invalid signature) and restart without a window
pkill -x queet 2>/dev/null || true
rm -rf /Applications/Queet.app; ditto $A /Applications/Queet.app
# Clean environment: "open" passes on the caller's, and tools that tidy up their own processes by
# environment variable (terminals, coding agents) would otherwise quit Queet with them later
env -i HOME="$HOME" USER="$USER" PATH=/usr/bin:/bin open -g /Applications/Queet.app --args --quiet
