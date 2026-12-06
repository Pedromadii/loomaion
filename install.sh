#!/bin/bash
# Instala (o actualiza) Loomaion sin el bloqueo de Gatekeeper.
# Uso:  curl -fsSL https://github.com/Pedromadii/loomaion/releases/download/app-latest/install.sh | bash
set -euo pipefail

URL="https://github.com/Pedromadii/loomaion/releases/download/app-latest/Loomaion.dmg"
APP="/Applications/Loomaion.app"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

echo "⬇️  Descargando Loomaion…"
curl -fL --progress-bar "$URL" -o "$TMP/Loomaion.dmg"

echo "🛑 Cerrando la versión anterior (si está abierta)…"
pkill -x Loomaion 2>/dev/null || true
sleep 1

echo "📦 Instalando en Aplicaciones…"
MOUNT="$(hdiutil attach -nobrowse -readonly -noautoopen "$TMP/Loomaion.dmg" | awk -F'\t' '/\/Volumes\//{print $NF}' | tail -1)"
rm -rf "$APP"
cp -R "$MOUNT/Loomaion.app" "$APP"
hdiutil detach "$MOUNT" -quiet || true

# Sin la marca de "descargado de internet", macOS no bloquea la app.
xattr -dr com.apple.quarantine "$APP" 2>/dev/null || true

# Cada versión nueva es una app "distinta" para macOS: limpiamos los permisos viejos
# para que vuelva a pedirlos bien (si no, aparecen activados pero no funcionan).
for service in ScreenCapture Camera Microphone; do
  tccutil reset "$service" com.loomaion.app >/dev/null 2>&1 || true
done

echo "🚀 Abriendo Loomaion…"
open "$APP"
echo "✅ Listo. Busca el icono ⏺ en la barra de menús (arriba a la derecha)."
