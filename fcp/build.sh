#!/usr/bin/env bash
# Builds "Cutter for Final Cut.app". With --install, copies it to ~/Applications
# and registers the extension. No Apple SDK download or Xcode project needed.
set -euo pipefail
cd "$(dirname "$0")"

fcp="${FCP_APP:-}"
if [[ -z "$fcp" ]]; then
  for candidate in "/Applications/Final Cut Pro.app" "/Applications/Final Cut Pro Creator Studio.app"; do
    [[ -d "$candidate" ]] && fcp="$candidate" && break
  done
fi
[[ -d "$fcp" ]] || { echo "Final Cut Pro not found; set FCP_APP" >&2; exit 1; }
frameworks="$fcp/Contents/Frameworks"
identity="${SIGN_IDENTITY:--}" # "-" = ad-hoc, for this Mac only

app="build/Cutter for Final Cut.app"
appex="$app/Contents/PlugIns/CutterExtension.appex"
rm -rf build
mkdir -p "$app/Contents/MacOS" "$appex/Contents/MacOS"

swiftc -O -swift-version 5 -parse-as-library -application-extension \
  -module-name CutterExtension Sources/Shared/*.swift Sources/Extension/*.swift \
  -Xlinker -e -Xlinker _NSExtensionMain \
  -Xlinker -F"$frameworks" -Xlinker -needed_framework -Xlinker ProExtension \
  -Xlinker -rpath -Xlinker "$frameworks" \
  -o "$appex/Contents/MacOS/CutterExtension"
swiftc -O -swift-version 5 Sources/App/main.swift -o "$app/Contents/MacOS/Cutter"

plist() { # file, executable, identifier, type, extra
  cat > "$1" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>$2</string>
<key>CFBundleIdentifier</key><string>$3</string>
<key>CFBundlePackageType</key><string>$4</string>
<key>CFBundleName</key><string>Cutter</string>
<key>CFBundleDisplayName</key><string>Cutter</string>
<key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
<key>CFBundleSupportedPlatforms</key><array><string>MacOSX</string></array>
<key>CFBundleShortVersionString</key><string>0.1.0</string>
<key>CFBundleVersion</key><string>1</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
$5
</dict></plist>
PLIST
}
plist "$app/Contents/Info.plist" Cutter ee.cutter.finalcut APPL ""
plist "$appex/Contents/Info.plist" CutterExtension ee.cutter.finalcut.extension "XPC!" "
<key>NSExtension</key><dict>
<key>NSExtensionPointIdentifier</key><string>com.apple.FinalCut.WorkflowExtension</string>
<key>ProExtensionPrincipalViewControllerClass</key><string>ExtensionViewController</string>
<key>ProExtensionAttributes</key><dict>
<key>ContentViewMinimumWidth</key><integer>370</integer>
<key>ContentViewMinimumHeight</key><integer>440</integer>
</dict></dict>"

cat > build/extension.entitlements <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>com.apple.security.app-sandbox</key><true/>
<key>com.apple.security.files.user-selected.read-write</key><true/>
<key>com.apple.security.files.bookmarks.app-scope</key><true/>
<key>com.apple.security.assets.movies.read-only</key><true/>
</dict></plist>
PLIST

codesign --force --sign "$identity" --entitlements build/extension.entitlements "$appex"
codesign --force --sign "$identity" "$app"
echo "Built $PWD/$app"

if [[ "${1:-}" == "--install" ]]; then
  dest="$HOME/Applications/Cutter for Final Cut.app"
  mkdir -p "$HOME/Applications"
  rm -rf "$dest"
  cp -R "$app" "$dest"
  /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$dest"
  pluginkit -a "$dest/Contents/PlugIns/CutterExtension.appex"
  # Replacing an installed copy can drop the registration again shortly after.
  sleep 3
  if ! pluginkit -m -p com.apple.FinalCut.WorkflowExtension | grep -q ee.cutter.finalcut.extension; then
    pluginkit -a "$dest/Contents/PlugIns/CutterExtension.appex"
  fi
  echo "Installed $dest (restart Final Cut Pro if it is open)"
fi
