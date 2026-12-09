#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SRC_IMAGE="${1:-$ROOT_DIR/assets/AppIcon-source.jpg}"
MASKED_PNG="$ROOT_DIR/assets/AppIcon-1024.png"
ICONSET_DIR="$ROOT_DIR/assets/AppIcon.iconset"
OUT_ICNS="$ROOT_DIR/assets/AppIcon.icns"

if [[ ! -f "$SRC_IMAGE" ]]; then
  echo "Source image not found: $SRC_IMAGE" >&2
  exit 1
fi

echo "==> Rendering Apple macOS HIG rounded-square 1024x1024 icon..."
swift - "$SRC_IMAGE" "$MASKED_PNG" <<'SWIFT'
import AppKit
import Foundation

let args = CommandLine.arguments
let srcPath = args[1]
let dstPath = args[2]

guard let srcImage = NSImage(contentsOfFile: srcPath) else {
    fputs("Failed to load source image\n", stderr)
    exit(1)
}

let canvasSize = NSSize(width: 1024, height: 1024)
let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil,
    pixelsWide: 1024,
    pixelsHigh: 1024,
    bitsPerSample: 8,
    samplesPerPixel: 4,
    hasAlpha: true,
    isPlanar: false,
    colorSpaceName: .calibratedRGB,
    bytesPerRow: 1024 * 4,
    bitsPerPixel: 32
)!

NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
let ctx = NSGraphicsContext.current!.cgContext
ctx.interpolationQuality = .high

// macOS HIG icon body: 824x824 centered inside 1024x1024 with ~186pt rounded corners
let inset: CGFloat = 100
let iconRect = CGRect(x: inset, y: inset, width: 1024 - inset * 2, height: 1024 - inset * 2)
let cornerRadius: CGFloat = 186
let path = NSBezierPath(roundedRect: iconRect, xRadius: cornerRadius, yRadius: cornerRadius)

// Soft macOS ambient drop shadow
ctx.saveGState()
let shadow = NSShadow()
shadow.shadowOffset = NSSize(width: 0, height: -12)
shadow.shadowBlurRadius = 26
shadow.shadowColor = NSColor.black.withAlphaComponent(0.32)
shadow.set()
NSColor.black.setFill()
path.fill()
ctx.restoreGState()

// Clip and draw artwork
ctx.saveGState()
path.addClip()
srcImage.draw(in: iconRect, from: .zero, operation: .sourceOver, fraction: 1.0)
ctx.restoreGState()

// Crisp subtle specular edge highlight
ctx.saveGState()
NSColor.white.withAlphaComponent(0.22).setStroke()
path.lineWidth = 3.0
path.stroke()
ctx.restoreGState()

NSGraphicsContext.restoreGraphicsState()

guard let pngData = rep.representation(using: .png, properties: [:]) else {
    fputs("Failed to encode PNG\n", stderr)
    exit(1)
}
try pngData.write(to: URL(fileURLWithPath: dstPath))
SWIFT

echo "==> Generating multi-resolution AppIcon.iconset..."
rm -rf "$ICONSET_DIR"
mkdir -p "$ICONSET_DIR"

declare -a SIZES=(
  "16 icon_16x16.png"
  "32 icon_16x16@2x.png"
  "32 icon_32x32.png"
  "64 icon_32x32@2x.png"
  "128 icon_128x128.png"
  "256 icon_128x128@2x.png"
  "256 icon_256x256.png"
  "512 icon_256x256@2x.png"
  "512 icon_512x512.png"
  "1024 icon_512x512@2x.png"
)

for entry in "${SIZES[@]}"; do
  size="${entry%% *}"
  name="${entry#* }"
  sips -z "$size" "$size" "$MASKED_PNG" --out "$ICONSET_DIR/$name" >/dev/null
done

echo "==> Building $OUT_ICNS via iconutil..."
iconutil -c icns "$ICONSET_DIR" -o "$OUT_ICNS"
rm -rf "$ICONSET_DIR"

echo "==> Done: $OUT_ICNS"
