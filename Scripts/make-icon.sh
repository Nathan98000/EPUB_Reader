#!/bin/zsh
# Builds Assets/AppIcon.icns from source artwork (default: Assets/icon-source.png).
# The artwork is a rounded-square icon on an opaque background; this script
# crops to the square, clears the background to transparency with a matching
# rounded-rect mask, and emits a full macOS iconset. The artwork itself is
# never redrawn or distorted.
set -euo pipefail
cd "$(dirname "$0")/.."

SRC="${1:-Assets/icon-source.png}"
OUT_PNG="Assets/icon-1024.png"
mkdir -p Assets

swift /dev/stdin "$SRC" "$OUT_PNG" <<'EOF'
import AppKit
import CoreGraphics

let args = CommandLine.arguments
guard args.count >= 3,
      let source = NSImage(contentsOf: URL(filePath: args[1])),
      let cg = source.cgImage(forProposedRect: nil, context: nil, hints: nil)
else {
    print("cannot read source image"); exit(1)
}

let width = cg.width, height = cg.height
guard let data = cg.dataProvider?.data, let ptr = CFDataGetBytePtr(data) else { exit(1) }
let bpр = cg.bitsPerPixel / 8
let bytesPerRow = cg.bytesPerRow

// Find the bounding box of non-background pixels. The background is sampled
// from the corners (near-white); anything sufficiently different is artwork.
func pixel(_ x: Int, _ y: Int) -> (r: Int, g: Int, b: Int) {
    let o = y * bytesPerRow + x * bpр
    return (Int(ptr[o]), Int(ptr[o + 1]), Int(ptr[o + 2]))
}
let bg = pixel(2, 2)
func isArtwork(_ x: Int, _ y: Int) -> Bool {
    let p = pixel(x, y)
    return abs(p.r - bg.r) + abs(p.g - bg.g) + abs(p.b - bg.b) > 60
}
var minX = width, minY = height, maxX = 0, maxY = 0
for y in stride(from: 0, to: height, by: 2) {
    for x in stride(from: 0, to: width, by: 2) where isArtwork(x, y) {
        minX = min(minX, x); maxX = max(maxX, x)
        minY = min(minY, y); maxY = max(maxY, y)
    }
}
guard minX < maxX, minY < maxY else { print("no artwork found"); exit(1) }
let side = max(maxX - minX + 1, maxY - minY + 1)
let cropRect = CGRect(x: minX, y: minY, width: side, height: side)
guard let cropped = cg.cropping(to: cropRect) else { exit(1) }

// Compose: scale the square to fill a 1024 canvas edge-to-edge and clip with a
// rounded rect slightly larger-radius than the artwork's own corners, so the
// opaque background corners become transparent without visibly cutting the art.
let canvas = 1024
let radius = Double(canvas) * 0.235
guard let ctx = CGContext(
    data: nil, width: canvas, height: canvas,
    bitsPerComponent: 8, bytesPerRow: 0,
    space: CGColorSpace(name: CGColorSpace.sRGB)!,
    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
) else { exit(1) }
let rect = CGRect(x: 0, y: 0, width: canvas, height: canvas)
ctx.beginPath()
ctx.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
ctx.clip()
ctx.interpolationQuality = .high
ctx.draw(cropped, in: rect)
guard let result = ctx.makeImage() else { exit(1) }

let rep = NSBitmapImageRep(cgImage: result)
guard let png = rep.representation(using: .png, properties: [:]) else { exit(1) }
try! png.write(to: URL(filePath: args[2]))
print("wrote \(args[2])")
EOF

# Build the iconset.
ICONSET=$(mktemp -d)/AppIcon.iconset
mkdir -p "$ICONSET"
for size in 16 32 128 256 512; do
    sips -z $size $size "$OUT_PNG" --out "$ICONSET/icon_${size}x${size}.png" >/dev/null
    double=$((size * 2))
    sips -z $double $double "$OUT_PNG" --out "$ICONSET/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o Assets/AppIcon.icns
echo "wrote Assets/AppIcon.icns"
