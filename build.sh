#!/bin/zsh
# Compila Sessione (app + widget) e la firma.
#
#   ./build.sh          compila, installa in /Applications (o ~/Applications) e avvia
#   ./build.sh --dmg    compila e crea build/Sessione-<versione>.dmg, senza installare
#   --adhoc             firma ad hoc anche se c'è Config/Signing.local (come la build pubblica)
#
# Firma: con Config/Signing.local (vedi Config/Signing.local.example) usa il tuo account
# sviluppatore Apple e un gruppo di app condiviso da app e widget. Senza, firma ad hoc (nessun
# account): i dati stanno in ~/Library/Application Support/Sessione.
# Variabili facoltative: SESSIONE_VERSION (es. 1.2.0), SESSIONE_BUILD (numero di build).
set -euo pipefail
cd "$(dirname "$0")"

MODE=install
ADHOC=0
for arg in "$@"; do
  case "$arg" in
    --dmg) MODE=dmg ;;
    --adhoc) ADHOC=1 ;;
    --no-content) ;;   # accettato per compatibilità
    *) echo "Opzione sconosciuta: $arg" >&2; exit 2 ;;
  esac
done

SESSIONE_SIGN_IDENTITY="-"
SESSIONE_APP_GROUP=""
[[ $ADHOC == 0 && -f Config/Signing.local ]] && source Config/Signing.local
IDENTITY="${SESSIONE_SIGN_IDENTITY:--}"
GROUP="${SESSIONE_APP_GROUP:-}"
BUNDLE_ID="${SESSIONE_BUNDLE_ID:-it.sessione.app}"

ARGS=(SYMROOT="$PWD/build" OBJROOT="$PWD/build/obj" CODE_SIGNING_ALLOWED=NO
      SESSIONE_APP_GROUP="$GROUP" SESSIONE_BUNDLE_ID="$BUNDLE_ID")
[[ -n "${SESSIONE_VERSION:-}" ]] && ARGS+=(MARKETING_VERSION="$SESSIONE_VERSION")
[[ -n "${SESSIONE_BUILD:-}" ]] && ARGS+=(CURRENT_PROJECT_VERSION="$SESSIONE_BUILD")

echo "→ Compilo"
xcodebuild -project Sessione.xcodeproj -target Sessione -configuration Release "${ARGS[@]}" build -quiet

APP="build/Release/Sessione.app"
WIDGET="$APP/Contents/PlugIns/SessioneWidget.appex"

if [[ -n "$GROUP" ]]; then
  ENT_DIR="build/entitlements"
  mkdir -p "$ENT_DIR"
  APP_ENT="$ENT_DIR/Sessione.entitlements"
  WIDGET_ENT="$ENT_DIR/SessioneWidget.entitlements"
  cat > "$APP_ENT" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>com.apple.security.application-groups</key>
	<array><string>$GROUP</string></array>
</dict>
</plist>
EOF
  cat > "$WIDGET_ENT" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>com.apple.security.app-sandbox</key>
	<true/>
	<key>com.apple.security.application-groups</key>
	<array><string>$GROUP</string></array>
</dict>
</plist>
EOF
  echo "→ Firmo con «$IDENTITY» (gruppo di app $GROUP)"
else
  APP_ENT="Config/Sessione.entitlements"
  WIDGET_ENT="Config/SessioneWidget.entitlements"
  echo "→ Firmo ad hoc (nessun account sviluppatore; dati in ~/Library/Application Support/Sessione)"
fi

codesign --force --sign "$IDENTITY" --timestamp=none --entitlements "$WIDGET_ENT" "$WIDGET"
codesign --force --sign "$IDENTITY" --timestamp=none --entitlements "$APP_ENT" "$APP"
codesign --verify --deep --strict "$APP"

if [[ "$MODE" == dmg ]]; then
  VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$APP/Contents/Info.plist")
  STAGE="build/dmg"
  DMG="build/Sessione-$VERSION.dmg"
  rm -rf "$STAGE" "$DMG"
  mkdir -p "$STAGE"
  ditto "$APP" "$STAGE/Sessione.app"
  ln -s /Applications "$STAGE/Applications"
  hdiutil create -quiet -volname "Sessione $VERSION" -srcfolder "$STAGE" -fs HFS+ -format UDZO -ov "$DMG"
  rm -rf "$STAGE"
  echo "✓ $DMG"
  exit 0
fi

DEST_DIR="/Applications"
[[ -w "$DEST_DIR" ]] || DEST_DIR="$HOME/Applications"
mkdir -p "$DEST_DIR"

echo "→ Installo in $DEST_DIR"
osascript -e "tell application id \"$BUNDLE_ID\" to quit" >/dev/null 2>&1 || true
sleep 1
rm -rf "$DEST_DIR/Sessione.app"
ditto "$APP" "$DEST_DIR/Sessione.app"
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$DEST_DIR/Sessione.app"
pluginkit -a "$DEST_DIR/Sessione.app/Contents/PlugIns/SessioneWidget.appex" 2>/dev/null || true

open "$DEST_DIR/Sessione.app"
echo "✓ Sessione installata in $DEST_DIR/Sessione.app"
