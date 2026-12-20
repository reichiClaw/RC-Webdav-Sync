#!/usr/bin/env bash
# Baut „reichi Sync“ ohne Xcode-Projekt direkt mit SwiftPM und setzt ein
# startfähiges .app-Bundle zusammen (ad hoc signiert).
#
#   Scripts/build-app.sh [release|debug] [Zielordner]
#
# Voraussetzungen: macOS 14+, Xcode 15+ Command Line Tools (swift, codesign,
# iconutil, plutil). Für Distribution siehe docs/SIGNING.md.
set -euo pipefail

CONFIG="${1:-release}"
OUT_DIR="${2:-dist}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="reichi Sync"
BUNDLE_ID="de.reichi.sync"
EXECUTABLE="ReichiSync"
MARKETING_VERSION="${MARKETING_VERSION:-1.0.0}"
CURRENT_PROJECT_VERSION="${CURRENT_PROJECT_VERSION:-1}"

case "$CONFIG" in
  release|debug) ;;
  *)
    echo "Ungültige Konfiguration: $CONFIG (erlaubt: release, debug)" >&2
    exit 2
    ;;
esac

if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "Dieses Skript muss auf macOS ausgeführt werden (App-Bundle, codesign, iconutil)." >&2
  exit 1
fi

cd "$ROOT"
echo "▶ swift build -c $CONFIG (arm64 + x86_64)"
swift build -c "$CONFIG" --product "$EXECUTABLE" --arch arm64 --arch x86_64
BIN_DIR="$(swift build -c "$CONFIG" --arch arm64 --arch x86_64 --show-bin-path)"
SOURCE_BINARY="$BIN_DIR/$EXECUTABLE"
if [[ ! -x "$SOURCE_BINARY" ]]; then
  echo "Build erfolgreich gemeldet, aber Binary fehlt: $SOURCE_BINARY" >&2
  exit 1
fi
ARCHS="$(lipo -archs "$SOURCE_BINARY")"
for required in arm64 x86_64; do
  if [[ " $ARCHS " != *" $required "* ]]; then
    echo "Binary ist nicht universal (gefunden: $ARCHS; fehlt: $required)." >&2
    exit 1
  fi
done

APP="$OUT_DIR/$APP_NAME.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

cp "$SOURCE_BINARY" "$APP/Contents/MacOS/$EXECUTABLE"
# SwiftPM-Ressourcenbundle (Lokalisierung) mitnehmen, falls vorhanden
for bundle in "$BIN_DIR"/ReichiSync_ReichiSync.bundle "$BIN_DIR"/ReichiSyncCore_ReichiSyncCore.bundle; do
  [[ -d "$bundle" ]] && cp -R "$bundle" "$APP/Contents/Resources/"
done

# Info.plist mit aufgelösten Variablen
sed -e "s/\$(EXECUTABLE_NAME)/$EXECUTABLE/g" \
    -e "s/\$(PRODUCT_BUNDLE_IDENTIFIER)/$BUNDLE_ID/g" \
    -e "s/\$(MARKETING_VERSION)/$MARKETING_VERSION/g" \
    -e "s/\$(CURRENT_PROJECT_VERSION)/$CURRENT_PROJECT_VERSION/g" \
    "Sources/ReichiSyncApp/Info.plist" > "$APP/Contents/Info.plist"
plutil -lint "$APP/Contents/Info.plist"
# Schutz gegen eine überschriebene Vorlage: diese Einträge müssen vorhanden sein.
for key in CFBundleIconFile CFBundleDisplayName LSUIElement NSPrincipalClass; do
  if ! plutil -extract "$key" raw "$APP/Contents/Info.plist" >/dev/null 2>&1; then
    echo "Info.plist unvollständig: $key fehlt (Vorlage überschrieben?)" >&2
    exit 1
  fi
done
if [[ "$(plutil -extract CFBundleName raw "$APP/Contents/Info.plist")" != "$APP_NAME" ]]; then
  echo "Info.plist: CFBundleName ist nicht „$APP_NAME“." >&2
  exit 1
fi
echo -n "APPL????" > "$APP/Contents/PkgInfo"

# App-Icon: Asset-Katalog wie Xcode übersetzen (Assets.car + AppIcon.icns).
# Die Info.plist nennt CFBundleIconName; ohne Assets.car zeigt macOS sonst
# nur das neutrale Programmsymbol.
ICON_TMP="$(mktemp -d)"
trap 'rm -rf "$ICON_TMP"' EXIT
CATALOG="Sources/ReichiSyncApp/Resources/Assets.xcassets"
if xcrun --find actool >/dev/null 2>&1; then
  xcrun actool "$CATALOG" --compile "$APP/Contents/Resources" \
    --app-icon AppIcon --accent-color AccentColor \
    --platform macosx --target-device mac --minimum-deployment-target 14.0 \
    --output-partial-info-plist "$ICON_TMP/partial.plist" \
    --output-format human-readable-text --errors --warnings
else
  ICONSET="$ICON_TMP/AppIcon.iconset"
  mkdir -p "$ICONSET"
  cp "$CATALOG"/AppIcon.appiconset/icon_*.png "$ICONSET/"
  iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"
  # Ohne Assets.car darf die Info.plist nicht auf den Katalog verweisen.
  plutil -remove CFBundleIconName "$APP/Contents/Info.plist"
fi
for required in AppIcon.icns; do
  if [[ ! -s "$APP/Contents/Resources/$required" ]]; then
    echo "App-Icon fehlt im Bundle: $required" >&2
    exit 1
  fi
done
ls -l "$APP/Contents/Resources"
# Das Symbol muss sich wieder auspacken lassen und alle Größen enthalten.
iconutil -c iconset "$APP/Contents/Resources/AppIcon.icns" -o "$ICON_TMP/check.iconset"
ls "$ICON_TMP/check.iconset"
# Finder liest Symbole aus einem Zwischenspeicher; neues Änderungsdatum erzwingt das Neuladen.
touch "$APP"

# Unaufgelöste Platzhalter suchen: macOS zeigt sie sonst in Systemdialogen
# (z. B. „$(PRODUCT_NAME) möchte … im Schlüsselbund verwenden“).
echo "▶ Platzhalter-Prüfung"
while IFS= read -r -d '' plist; do
  if grep -q 'PRODUCT_NAME' "$plist" 2>/dev/null || plutil -p "$plist" 2>/dev/null | grep -q 'PRODUCT_NAME'; then
    echo "  Platzhalter in: $plist"
    plutil -p "$plist" | grep 'PRODUCT_NAME' || true
    plutil -convert xml1 "$plist"
    sed -i '' -e "s/\$(PRODUCT_NAME)/$APP_NAME/g" -e "s/\${PRODUCT_NAME}/$APP_NAME/g" "$plist"
  fi
done < <(find "$APP" -name "*.plist" -print0)
if otool -l "$APP/Contents/MacOS/$EXECUTABLE" | grep -q "__info_plist"; then
  echo "  Binary enthält eine eingebettete Info.plist:"
  otool -s __TEXT __info_plist -V "$APP/Contents/MacOS/$EXECUTABLE" | head -5 || true
fi
strings -a "$APP/Contents/MacOS/$EXECUTABLE" | grep -n 'PRODUCT_NAME' | head -5 || true
grep -rl 'PRODUCT_NAME' "$APP" || echo "  keine Platzhalter mehr im Bundle"

# Ad-hoc-Signatur mit Entitlements (Sandbox + Netzwerk + Benutzer-Dateien)
echo "▶ codesign (${CODESIGN_IDENTITY:-ad hoc})"
codesign --force --deep --options runtime \
  --entitlements "Sources/ReichiSyncApp/ReichiSync.entitlements" \
  --sign "${CODESIGN_IDENTITY:--}" "$APP"
codesign --verify --verbose=2 "$APP"
# Die Signatur muss die Sandbox-Berechtigungen wirklich enthalten.
SIGNED_ENTITLEMENTS="$(codesign -d --entitlements - --xml "$APP" 2>/dev/null || true)"
for key in com.apple.security.app-sandbox com.apple.security.files.user-selected.read-write com.apple.security.network.client; do
  if [[ "$SIGNED_ENTITLEMENTS" != *"$key"* ]]; then
    echo "Signatur ohne Berechtigung: $key (Entitlements-Datei überschrieben?)" >&2
    exit 1
  fi
done

echo "✔ Fertig: $APP"
echo "  Starten mit: open \"$APP\""
