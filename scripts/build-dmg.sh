#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_NAME="OpenPaste"
APP_VERSION="${OPENPASTE_VERSION:-1.0.0}"
UNIVERSAL="${OPENPASTE_UNIVERSAL:-1}"
DIST_DIR="$ROOT_DIR/dist"
APP_BUNDLE="$DIST_DIR/$APP_NAME.app"

ARCH_LABEL="universal"
if [[ "$UNIVERSAL" != "1" ]]; then
  ARCH_LABEL="$(uname -m)"
fi

DMG_NAME="${APP_NAME}-v${APP_VERSION}-${ARCH_LABEL}.dmg"
DMG_PATH="$DIST_DIR/$DMG_NAME"
SHA_PATH="$DIST_DIR/SHA256SUMS.txt"

echo "==> Building app bundle before packaging DMG..."
OPENPASTE_VERSION="$APP_VERSION" OPENPASTE_UNIVERSAL="$UNIVERSAL" "$ROOT_DIR/scripts/build-app.sh"

if [[ ! -d "$APP_BUNDLE" ]]; then
  echo "Error: $APP_BUNDLE not found" >&2
  exit 1
fi

STAGING_DIR="$(mktemp -d)"
cleanup() {
  rm -rf "$STAGING_DIR"
}
trap cleanup EXIT

echo "==> Preparing DMG staging directory..."
cp -R "$APP_BUNDLE" "$STAGING_DIR/$APP_NAME.app"
ln -s /Applications "$STAGING_DIR/Applications"

rm -f "$DMG_PATH"
echo "==> Creating compressed DMG at $DMG_PATH..."
hdiutil create \
  -volname "$APP_NAME $APP_VERSION" \
  -srcfolder "$STAGING_DIR" \
  -ov \
  -format UDZO \
  "$DMG_PATH"

(
  cd "$DIST_DIR"
  shasum -a 256 "$DMG_NAME" > "$SHA_PATH"
)

echo "==> DMG ready:"
echo "    $DMG_PATH"
cat "$SHA_PATH"
