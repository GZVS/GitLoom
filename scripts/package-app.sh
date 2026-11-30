#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DIST_DIR="$ROOT_DIR/dist"
APP_DIR="$DIST_DIR/GitLoom.app"
CONTENTS_DIR="$APP_DIR/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"
ICON_TMP="$(mktemp -d /tmp/gitloom-icon.XXXXXX)"

cleanup() {
    rm -rf "$ICON_TMP"
}
trap cleanup EXIT

echo "Building GitLoomApp (Release)..."
CLANG_MODULE_CACHE_PATH=/tmp/gitloom-clang-cache \
    swift build --package-path "$ROOT_DIR" --disable-sandbox \
    --cache-path /tmp/gitloom-spm-cache \
    --config-path /tmp/gitloom-spm-config \
    --security-path /tmp/gitloom-spm-sec \
    -c release --product GitLoomApp

BIN_DIR="$(CLANG_MODULE_CACHE_PATH=/tmp/gitloom-clang-cache \
    swift build --package-path "$ROOT_DIR" --disable-sandbox \
    --cache-path /tmp/gitloom-spm-cache \
    --config-path /tmp/gitloom-spm-config \
    --security-path /tmp/gitloom-spm-sec \
    -c release --show-bin-path)"
BUILT_BIN="$BIN_DIR/GitLoomApp"

if [[ ! -x "$BUILT_BIN" ]]; then
    echo "Error: Built binary not found at $BUILT_BIN" >&2
    exit 1
fi

echo "Generating AppIcon..."
cat > "$ICON_TMP/gen_icon.swift" << 'EOF'
import AppKit
import CoreGraphics
import Foundation

let outPath = CommandLine.arguments[1]
let size = 1024
let colorSpace = CGColorSpaceCreateDeviceRGB()
guard let ctx = CGContext(
    data: nil,
    width: size,
    height: size,
    bitsPerComponent: 8,
    bytesPerRow: size * 4,
    space: colorSpace,
    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
) else { exit(1) }

let rect = CGRect(x: 44, y: 44, width: 936, height: 936)
let bgPath = CGPath(roundedRect: rect, cornerWidth: 210, cornerHeight: 210, transform: nil)
ctx.addPath(bgPath)
ctx.setFillColor(CGColor(red: 11/255, green: 29/255, blue: 22/255, alpha: 1))
ctx.fillPath()

ctx.addPath(bgPath)
ctx.setStrokeColor(CGColor(red: 33/255, green: 71/255, blue: 55/255, alpha: 1))
ctx.setLineWidth(14)
ctx.strokePath()

func drawLane(_ points: [(CGFloat, CGFloat)], color: CGColor, width: CGFloat = 34) {
    ctx.saveGState()
    ctx.setStrokeColor(color)
    ctx.setLineWidth(width)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    ctx.move(to: CGPoint(x: points[0].0, y: points[0].1))
    for pt in points.dropFirst() {
        ctx.addLine(to: CGPoint(x: pt.0, y: pt.1))
    }
    ctx.strokePath()
    ctx.restoreGState()
}

func drawNode(x: CGFloat, y: CGFloat, r: CGFloat, fill: CGColor) {
    ctx.saveGState()
    let circle = CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2)
    ctx.setFillColor(CGColor(red: 11/255, green: 29/255, blue: 22/255, alpha: 1))
    ctx.fillEllipse(in: circle.insetBy(dx: -12, dy: -12))
    ctx.setFillColor(fill)
    ctx.fillEllipse(in: circle)
    ctx.restoreGState()
}

let mint = CGColor(red: 94/255, green: 234/255, blue: 212/255, alpha: 1)
let amber = CGColor(red: 251/255, green: 191/255, blue: 36/255, alpha: 1)
let lilac = CGColor(red: 192/255, green: 132/255, blue: 252/255, alpha: 1)

drawLane([(340, 210), (340, 814)], color: mint)
drawLane([(340, 320), (540, 440), (540, 640), (340, 740)], color: amber)
drawLane([(540, 440), (700, 540), (700, 690), (340, 790)], color: lilac, width: 28)

drawNode(x: 340, y: 210, r: 44, fill: mint)
drawNode(x: 340, y: 520, r: 38, fill: mint)
drawNode(x: 540, y: 540, r: 38, fill: amber)
drawNode(x: 700, y: 615, r: 36, fill: lilac)
drawNode(x: 340, y: 814, r: 50, fill: mint)

guard let image = ctx.makeImage() else { exit(1) }
let rep = NSBitmapImageRep(cgImage: image)
guard let png = rep.representation(using: .png, properties: [:]) else { exit(1) }
try png.write(to: URL(fileURLWithPath: outPath))
EOF

CLANG_MODULE_CACHE_PATH=/tmp/gitloom-clang-cache swift "$ICON_TMP/gen_icon.swift" "$ICON_TMP/icon_1024.png"

ICONSET_DIR="$ICON_TMP/AppIcon.iconset"
mkdir -p "$ICONSET_DIR"
sips -z 16 16     "$ICON_TMP/icon_1024.png" --out "$ICONSET_DIR/icon_16x16.png" >/dev/null
sips -z 32 32     "$ICON_TMP/icon_1024.png" --out "$ICONSET_DIR/icon_16x16@2x.png" >/dev/null
sips -z 32 32     "$ICON_TMP/icon_1024.png" --out "$ICONSET_DIR/icon_32x32.png" >/dev/null
sips -z 64 64     "$ICON_TMP/icon_1024.png" --out "$ICONSET_DIR/icon_32x32@2x.png" >/dev/null
sips -z 128 128   "$ICON_TMP/icon_1024.png" --out "$ICONSET_DIR/icon_128x128.png" >/dev/null
sips -z 256 256   "$ICON_TMP/icon_1024.png" --out "$ICONSET_DIR/icon_128x128@2x.png" >/dev/null
sips -z 256 256   "$ICON_TMP/icon_1024.png" --out "$ICONSET_DIR/icon_256x256.png" >/dev/null
sips -z 512 512   "$ICON_TMP/icon_1024.png" --out "$ICONSET_DIR/icon_256x256@2x.png" >/dev/null
sips -z 512 512   "$ICON_TMP/icon_1024.png" --out "$ICONSET_DIR/icon_512x512.png" >/dev/null
cp "$ICON_TMP/icon_1024.png" "$ICONSET_DIR/icon_512x512@2x.png"

echo "Assembling $APP_DIR..."
rm -rf "$APP_DIR"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"
cp "$BUILT_BIN" "$MACOS_DIR/GitLoom"
chmod +x "$MACOS_DIR/GitLoom"
iconutil -c icns "$ICONSET_DIR" -o "$RESOURCES_DIR/AppIcon.icns"

cat > "$CONTENTS_DIR/Info.plist" << 'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleDisplayName</key>
    <string>GitLoom</string>
    <key>CFBundleExecutable</key>
    <string>GitLoom</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>com.gitloom.desktop</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>GitLoom</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>15.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
</dict>
</plist>
EOF

plutil -lint "$CONTENTS_DIR/Info.plist"
codesign --force --deep --sign - "$APP_DIR"
codesign --verify --deep --strict --verbose=2 "$APP_DIR"

echo "Packaged: $APP_DIR"
shasum -a 256 "$MACOS_DIR/GitLoom"
