#!/bin/bash
# Build MacAIMagic.app: the SwiftUI app + the engine binaries + the download script, ad-hoc signed.
# Output: dist/MacAIMagic.app
# PORTABLE=1: dist/portable/MacAIMagic Portable.app, the same program with its own bundle id; it keeps everything in a
# folder MacAIMagic-data next to itself on a USB drive and starts offline (App/Sources/MacAIMagic/Support/Portable.swift).
# TEST=1: dist/test/MacAIMagic Test.app, to try a version beside the installed app, with its own bundle id, folders and
# ports (App/Sources/MacAIMagic/Support/TestBuild.swift). scripts/install_test_app.sh puts it in ~/Applications.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
if [ "${PORTABLE:-0}" = "1" ]; then
  NAME="MacAIMagic Portable"; BUNDLE_ID="app.fremen.macaimagic.portable"; APP="$ROOT/dist/portable/MacAIMagic Portable.app"
  PORTABLE_KEY="<key>MacAIMagicPortable</key><true/>"
elif [ "${TEST:-0}" = "1" ]; then
  NAME="MacAIMagic Test"; BUNDLE_ID="app.fremen.macaimagic.test"; APP="$ROOT/dist/test/MacAIMagic Test.app"
  PORTABLE_KEY="<key>MacAIMagicTest</key><true/>"; ICON_ARGS=(--test); NOTARIZE=0
else
  NAME="MacAIMagic"; BUNDLE_ID="app.fremen.macaimagic"; APP="$ROOT/dist/MacAIMagic.app"; PORTABLE_KEY=""
fi

cd "$ROOT/App"
swift build -c release --arch arm64
BIN="$(swift build -c release --arch arm64 --show-bin-path)/MacAIMagic"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/engine"
cp "$BIN" "$APP/Contents/MacOS/MacAIMagic"
cp "$ROOT/tools/download_model.sh" "$ROOT/tools/models.json" "$ROOT/LICENSE" "$ROOT/THIRD_PARTY_NOTICES.md" "$APP/Contents/Resources/"
cp -R "$ROOT/skills" "$APP/Contents/Resources/Skills"
cp -R "$ROOT/help" "$APP/Contents/Resources/Help"
cp -R "$ROOT/web" "$APP/Contents/Resources/Web"
cp "$ROOT/licenses/Supertonic-3.txt" "$ROOT/licenses/Kleoth.txt" "$APP/Contents/Resources/"

if [ -x "$ROOT/engine/bin/image-engine" ]; then
  cp "$ROOT/engine/bin/image-engine" "$APP/Contents/Resources/engine/"
else
  echo "let op: engine/bin/image-engine ontbreekt; draai scripts/build_image_engine.sh, anders werkt de pagina Beeld niet"
fi

if [ -x "$ROOT/engine/bin/llama-server" ]; then
  cp "$ROOT"/engine/bin/llama-* "$ROOT"/engine/bin/ggml-rpc-server "$APP/Contents/Resources/engine/"
else
  echo "let op: engine/bin/llama-server ontbreekt; draai eerst scripts/build_engine.sh"
fi

ICONSET="$ROOT/dist/AppIcon.iconset"
swift "$ROOT/scripts/make_icon.swift" "$ICONSET" ${ICON_ARGS[@]+"${ICON_ARGS[@]}"}
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"
rm -rf "$ICONSET"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>$NAME</string>
  <key>CFBundleDisplayName</key><string>$NAME</string>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
  $PORTABLE_KEY
  <key>CFBundleExecutable</key><string>MacAIMagic</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.14.65</string>
  <key>CFBundleVersion</key><string>101</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.productivity</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSDocumentsFolderUsageDescription</key><string>MacAIMagic bewaart de concepten en documenten van een project in de map die je kiest.</string>
  <key>NSPicturesFolderUsageDescription</key><string>MacAIMagic bewaart de afbeeldingen die je maakt in Afbeeldingen/MacAIMagic.</string>
  <key>NSAppleEventsUsageDescription</key><string>MacAIMagic vraagt je wachtwoord om de GPU-geheugenlimiet te verhogen, en laat het model je mail lezen via de Mail-app als je dat aanzet (Instellingen → Agent).</string>
  <key>NSMicrophoneUsageDescription</key><string>MacAIMagic luistert alleen als je op de microfoon drukt om je vraag in te spreken, of als je een gesprek opneemt bij Opnames. Het geluid blijft op deze Mac.</string>
  <key>NSAudioCaptureUsageDescription</key><string>MacAIMagic neemt het geluid van Teams, Zoom of een andere app alleen op als je bij Opnames een online gesprek opneemt. Het geluid blijft op deze Mac.</string>
  <key>NSSpeechRecognitionUsageDescription</key><string>MacAIMagic maakt van je ingesproken vraag en van spraakberichten in Telegram tekst, op deze Mac.</string>
  <key>NSCalendarsFullAccessUsageDescription</key><string>MacAIMagic laat het model je afspraken tonen en maken, als je dat vraagt (connector Agenda en Herinneringen).</string>
  <key>NSCalendarsUsageDescription</key><string>MacAIMagic laat het model je afspraken tonen en maken, als je dat vraagt (connector Agenda en Herinneringen).</string>
  <key>NSRemindersFullAccessUsageDescription</key><string>MacAIMagic laat het model je herinneringen tonen, maken en afvinken, als je dat vraagt (connector Agenda en Herinneringen).</string>
  <key>NSRemindersUsageDescription</key><string>MacAIMagic laat het model je herinneringen tonen, maken en afvinken, als je dat vraagt (connector Agenda en Herinneringen).</string>
  <key>NSAppTransportSecurity</key><dict><key>NSAllowsLocalNetworking</key><true/></dict>
</dict>
</plist>
PLIST

# Signing: with a Developer ID certificate when this Mac has one (or SIGN_ID names it), otherwise ad hoc.
# Hardened runtime on every binary, as notarization requires; inner binaries first, the app last.
SIGN_ID="${SIGN_ID:-$(security find-identity -v -p codesigning | grep -o '"Developer ID Application[^"]*"' | head -1 | tr -d '"' || true)}"
if [ -n "$SIGN_ID" ]; then SIGN=(--sign "$SIGN_ID" --timestamp); else SIGN=(--sign -); fi
for b in "$APP"/Contents/Resources/engine/*; do codesign --force --options runtime "${SIGN[@]}" "$b"; done
codesign --force --options runtime --entitlements "$ROOT/scripts/MacAIMagic.entitlements" "${SIGN[@]}" "$APP"
codesign --verify --strict --deep "$APP"
echo "ondertekend: ${SIGN_ID:-ad hoc}"

# Notarization by Apple, when signed with Developer ID and the credentials are stored
# (once: xcrun notarytool store-credentials macaimagic --apple-id … --team-id … --password <app-specific password>)
# NOTARIZE=0: a quick build to look at on this Mac (signed, not notarized); a release always notarizes.
NOTARY_PROFILE="${NOTARY_PROFILE:-macaimagic}"
if [ "${NOTARIZE:-1}" = "0" ]; then
  echo "niet genotariseerd (NOTARIZE=0): alleen voor deze Mac"
elif [ -n "$SIGN_ID" ] && xcrun notarytool history --keychain-profile "$NOTARY_PROFILE" >/dev/null 2>&1; then
  ZIP="$ROOT/dist/MacAIMagic-notarize.zip"
  ditto -c -k --keepParent "$APP" "$ZIP"
  xcrun notarytool submit "$ZIP" --keychain-profile "$NOTARY_PROFILE" --wait
  xcrun stapler staple "$APP"
  rm -f "$ZIP"
  spctl --assess --type execute -vv "$APP"
elif [ -n "$SIGN_ID" ]; then
  echo "let op: niet genotariseerd, er zijn geen notarytool-gegevens onder '$NOTARY_PROFILE'"
fi
# The app was built in place: a Finder window on dist/ saw the bundle before its icon was in it and keeps showing the
# blank placeholder. A new date on the bundle and a fresh registration make Finder and the Dock read the icon again.
touch "$APP"
[ "${PORTABLE:-0}" = "1" ] || [ "${TEST:-0}" = "1" ] || /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$APP" || true
echo "klaar: $APP"
