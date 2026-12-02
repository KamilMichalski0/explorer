#!/bin/zsh
# Builds Explorer.app and installs it to /Applications.
# Signs with a stable local certificate when one exists (set CERT, or "Explorer Local" from
# make-cert.sh), so folder access granted to the app (Desktop, Documents, Downloads)
# survives rebuilds; otherwise the build is ad-hoc signed and macOS asks again.
set -e
cd "${0:A:h}"
APP=build/Explorer.app
rm -rf build && mkdir -p $APP/Contents/MacOS $APP/Contents/Resources
swiftc -O -swift-version 5 -o $APP/Contents/MacOS/Explorer Sources/*.swift
cp Info.plist $APP/Contents/Info.plist
cp -R Resources/ $APP/Contents/Resources/
# App icon: the binary draws it (Sources/FolderArt.swift), iconutil packs it.
$APP/Contents/MacOS/Explorer --render-icon build/AppIcon.iconset
iconutil -c icns build/AppIcon.iconset -o $APP/Contents/Resources/AppIcon.icns
SIGN=-
for c in "$CERT" "Explorer Local" "DockMinimize Local"; do
  [[ -n $c ]] && security find-certificate -c "$c" >/dev/null 2>&1 && { SIGN=$c; break; }
done
codesign --force --sign "$SIGN" $APP
rm -rf /Applications/Explorer.app
ditto $APP /Applications/Explorer.app
# Quit the running copy (it would swallow the new launch), then restart through launchd.
pkill -x Explorer 2>/dev/null && sleep 0.5 || true
launchctl kickstart -k gui/$(id -u)/pl.spartcom.explorer 2>/dev/null || true
open /Applications/Explorer.app
echo "Installed /Applications/Explorer.app (signed: $SIGN)"
