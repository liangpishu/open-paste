#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_NAME="OpenPaste"
BUNDLE_ID="com.openpaste.app"
APP_VERSION="${OPENPASTE_VERSION:-1.0.0}"
APP_BUILD="${OPENPASTE_BUILD:-1}"
UNIVERSAL="${OPENPASTE_UNIVERSAL:-0}"
DIST_DIR="$ROOT_DIR/dist"
APP_BUNDLE="$DIST_DIR/$APP_NAME.app"
CONTENTS_DIR="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"

cd "$ROOT_DIR"

if [[ "$UNIVERSAL" == "1" ]]; then
  echo "==> Building $APP_NAME v$APP_VERSION (release, universal arm64 + x86_64 via lipo)..."
  swift build -c release --triple arm64-apple-macosx
  swift build -c release --triple x86_64-apple-macosx
  ARM_BIN_DIR="$(swift build -c release --triple arm64-apple-macosx --show-bin-path)"
  X86_BIN_DIR="$(swift build -c release --triple x86_64-apple-macosx --show-bin-path)"
  ARM_BIN="$ARM_BIN_DIR/$APP_NAME"
  X86_BIN="$X86_BIN_DIR/$APP_NAME"
  if [[ ! -f "$ARM_BIN" || ! -f "$X86_BIN" ]]; then
    echo "Error: expected binaries at $ARM_BIN and $X86_BIN" >&2
    exit 1
  fi
  BIN_DIR="$ARM_BIN_DIR"
else
  echo "==> Building $APP_NAME v$APP_VERSION (release, native arch)..."
  swift build -c release
  BIN_DIR="$(swift build -c release --show-bin-path)"
  BIN_PATH="$BIN_DIR/$APP_NAME"
  if [[ ! -f "$BIN_PATH" ]]; then
    echo "Error: compiled binary not found at $BIN_PATH" >&2
    exit 1
  fi
fi

echo "==> Assembling $APP_BUNDLE..."
rm -rf "$APP_BUNDLE"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"
if [[ "$UNIVERSAL" == "1" ]]; then
  lipo -create "$ARM_BIN" "$X86_BIN" -output "$MACOS_DIR/$APP_NAME"
else
  cp "$BIN_PATH" "$MACOS_DIR/$APP_NAME"
fi
chmod +x "$MACOS_DIR/$APP_NAME"

# Copy app icon if present
if [[ -f "$ROOT_DIR/assets/AppIcon.icns" ]]; then
  cp "$ROOT_DIR/assets/AppIcon.icns" "$RESOURCES_DIR/AppIcon.icns"
fi

# Copy any SwiftPM resource bundles (e.g. KeyboardShortcuts & GRDB resources) into Contents/Resources
for bundle in "$BIN_DIR"/*.bundle; do
  if [[ -d "$bundle" ]]; then
    cp -R "$bundle" "$RESOURCES_DIR/"
  fi
done

cat > "$CONTENTS_DIR/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh_CN</string>
    <key>CFBundleExecutable</key>
    <string>$APP_NAME</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>$BUNDLE_ID</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>$APP_NAME</string>
    <key>CFBundleDisplayName</key>
    <string>$APP_NAME</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>$APP_VERSION</string>
    <key>CFBundleVersion</key>
    <string>$APP_BUILD</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
</dict>
</plist>
EOF

SIGN_IDENTITY="${OPENPASTE_SIGN_IDENTITY:-OpenPaste Dev}"
SIGN_KEYCHAIN="${OPENPASTE_SIGN_KEYCHAIN:-}"
if [[ -n "$SIGN_KEYCHAIN" ]]; then
  FIND_IDENTITY_OUT="$(security find-identity -v -p codesigning "$SIGN_KEYCHAIN" 2>/dev/null || true)"
else
  FIND_IDENTITY_OUT="$(security find-identity -v -p codesigning 2>/dev/null || true)"
fi

if printf '%s\n' "$FIND_IDENTITY_OUT" | grep -Fq "\"$SIGN_IDENTITY\""; then
  echo "==> Code signing $APP_BUNDLE with persistent identity \"$SIGN_IDENTITY\"..."
  if [[ -n "$SIGN_KEYCHAIN" ]]; then
    codesign --force --deep --keychain "$SIGN_KEYCHAIN" --sign "$SIGN_IDENTITY" "$APP_BUNDLE"
  else
    codesign --force --deep --sign "$SIGN_IDENTITY" "$APP_BUNDLE"
  fi
else
  if [[ "${OPENPASTE_REQUIRE_SIGNED:-0}" == "1" ]]; then
    echo "Error: required signing identity \"$SIGN_IDENTITY\" not found or not trusted for code signing." >&2
    exit 1
  fi
  echo "==> Ad-hoc code signing $APP_BUNDLE..."
  codesign --force --deep --sign - "$APP_BUNDLE"
  echo "    (Tip: ad-hoc rebuilds change CDHash; if Accessibility shows ON but doesn't paste,"
  echo "     remove old OpenPaste with '-' in System Settings or run:"
  echo "     tccutil reset Accessibility $BUNDLE_ID )"
fi

echo "==> Refreshing LaunchServices icon registration..."
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$APP_BUNDLE" >/dev/null 2>&1 || true

echo "==> Done! App bundle created at:"
echo "    $APP_BUNDLE"
