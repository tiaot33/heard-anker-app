#!/usr/bin/env python3
"""Generate iOS AppIcon assets for Heard Anker (Dual-Reel Capsule).

Matches the Heard brand identity from the main `heard` repository
(`apps/desktop/scripts/generate-icons.py`), adapted for iOS full-bleed opaque
1024x1024 icon guidelines (no baked squircle mask, shadow, or alpha channel):

- App/HeardAnker/Assets.xcassets/AppIcon.appiconset/AppIcon.png        (Default)
- App/HeardAnker/Assets.xcassets/AppIcon.appiconset/AppIcon-Dark.png   (iOS 18+ Dark)
- App/HeardAnker/Assets.xcassets/AppIcon.appiconset/AppIcon-Tinted.png (iOS 18+ Tinted)

Requires macOS built-in `swift` (zero third-party dependencies).
"""

from __future__ import annotations

import subprocess
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
APPICONSET = ROOT / "App" / "HeardAnker" / "Assets.xcassets" / "AppIcon.appiconset"

SWIFT_RENDERER = r"""
import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

struct Color {
    let r: CGFloat
    let g: CGFloat
    let b: CGFloat
    let a: CGFloat

    init(hex: UInt32, alpha: CGFloat = 1.0) {
        self.r = CGFloat((hex >> 16) & 0xFF) / 255.0
        self.g = CGFloat((hex >> 8) & 0xFF) / 255.0
        self.b = CGFloat(hex & 0xFF) / 255.0
        self.a = alpha
    }

    var cg: CGColor {
        CGColor(colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!, components: [r, g, b, a])!
    }
}

enum Variant {
    case standard
    case dark
    case tinted
}

func makeOpaqueContext(size: Int) -> CGContext {
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    // noneSkipLast produces an opaque RGB PNG (no alpha channel), required by iOS AppIcon HIG.
    let ctx = CGContext(
        data: nil,
        width: size,
        height: size,
        bitsPerComponent: 8,
        bytesPerRow: size * 4,
        space: cs,
        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
    )!
    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)
    ctx.interpolationQuality = .high
    // Flip to top-left origin so coordinates match SVG / design grid.
    ctx.translateBy(x: 0, y: CGFloat(size))
    ctx.scaleBy(x: 1, y: -1)
    return ctx
}

func savePNG(_ ctx: CGContext, to path: String) {
    guard let image = ctx.makeImage() else {
        fputs("Failed to make CGImage for \(path)\n", stderr)
        exit(1)
    }
    let url = URL(fileURLWithPath: path)
    guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
        fputs("Failed to create PNG destination for \(path)\n", stderr)
        exit(1)
    }
    CGImageDestinationAddImage(dest, image, nil)
    if !CGImageDestinationFinalize(dest) {
        fputs("Failed to finalize PNG \(path)\n", stderr)
        exit(1)
    }
}

func renderIOSAppIcon(size: Int, variant: Variant, outPath: String) {
    let ctx = makeOpaqueContext(size: size)
    let s = CGFloat(size)
    let rect = CGRect(x: 0, y: 0, width: s, height: s)
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!

    // 1. Full-bleed background gradient (iOS applies the squircle mask and rim itself)
    let bgColors: [CGColor]
    let sheenAlpha: CGFloat
    let fg: Color
    let fgMuted: Color
    let pinholeColor: Color
    let ledColor: Color
    let ledGlowColor: Color

    switch variant {
    case .standard:
        bgColors = [Color(hex: 0x252A34).cg, Color(hex: 0x161920).cg, Color(hex: 0x101217).cg]
        sheenAlpha = 0.11
        fg = Color(hex: 0xF5F7FA)
        fgMuted = Color(hex: 0xF5F7FA, alpha: 0.38)
        pinholeColor = Color(hex: 0x161920)
        ledColor = Color(hex: 0xE5484D)
        ledGlowColor = Color(hex: 0xEF4444, alpha: 0.45)
    case .dark:
        bgColors = [Color(hex: 0x1C2029).cg, Color(hex: 0x111319).cg, Color(hex: 0x0A0C10).cg]
        sheenAlpha = 0.08
        fg = Color(hex: 0xF5F7FA)
        fgMuted = Color(hex: 0xF5F7FA, alpha: 0.36)
        pinholeColor = Color(hex: 0x111319)
        ledColor = Color(hex: 0xEF4444)
        ledGlowColor = Color(hex: 0xEF4444, alpha: 0.55)
    case .tinted:
        bgColors = [Color(hex: 0x161616).cg, Color(hex: 0x0B0B0B).cg, Color(hex: 0x040404).cg]
        sheenAlpha = 0.06
        fg = Color(hex: 0xFFFFFF)
        fgMuted = Color(hex: 0xFFFFFF, alpha: 0.42)
        pinholeColor = Color(hex: 0x0B0B0B)
        ledColor = Color(hex: 0xE0E0E0)
        ledGlowColor = Color(hex: 0xFFFFFF, alpha: 0.30)
    }

    let bgGrad = CGGradient(
        colorsSpace: cs,
        colors: bgColors as CFArray,
        locations: [0.0, 0.55, 1.0]
    )!
    ctx.drawLinearGradient(
        bgGrad,
        start: CGPoint(x: rect.midX, y: rect.minY),
        end: CGPoint(x: rect.midX, y: rect.maxY),
        options: []
    )

    // Subtle top specular sheen
    let sheenGrad = CGGradient(
        colorsSpace: cs,
        colors: [Color(hex: 0xFFFFFF, alpha: sheenAlpha).cg, Color(hex: 0xFFFFFF, alpha: 0.0).cg] as CFArray,
        locations: [0.0, 1.0]
    )!
    ctx.drawLinearGradient(
        sheenGrad,
        start: CGPoint(x: rect.midX, y: rect.minY),
        end: CGPoint(x: rect.midX, y: rect.minY + s * 0.45),
        options: []
    )

    // 2. Dual-Reel Capsule mark (coordinates normalized to 0..100, matching heard desktop icon)
    func pt(_ nx: CGFloat, _ ny: CGFloat) -> CGPoint {
        CGPoint(x: s * (nx / 100.0), y: s * (ny / 100.0))
    }
    func dim(_ n: CGFloat) -> CGFloat {
        s * (n / 100.0)
    }

    // Capsule body
    let capRect = CGRect(x: pt(17.0, 31.0).x, y: pt(17.0, 31.0).y, width: dim(66.0), height: dim(40.0))
    let capPath = CGPath(roundedRect: capRect, cornerWidth: dim(14.5), cornerHeight: dim(14.5), transform: nil)
    ctx.saveGState()
    ctx.addPath(capPath)
    ctx.setStrokeColor(fg.cg)
    ctx.setLineWidth(dim(6.6))
    ctx.strokePath()
    ctx.restoreGState()

    // Connecting tape bridge under the two reels
    ctx.saveGState()
    ctx.move(to: pt(36.5, 59.5))
    ctx.addLine(to: pt(63.5, 59.5))
    ctx.setStrokeColor(fgMuted.cg)
    ctx.setLineWidth(dim(3.6))
    ctx.setLineCap(.round)
    ctx.strokePath()
    ctx.restoreGState()

    // Stereo left & right reels with spindle pinholes
    let reelRadius = dim(8.6)
    let hubRadius = dim(2.3)
    for center in [pt(36.5, 51.0), pt(63.5, 51.0)] {
        ctx.saveGState()
        ctx.setFillColor(fg.cg)
        ctx.fillEllipse(in: CGRect(x: center.x - reelRadius, y: center.y - reelRadius, width: reelRadius * 2, height: reelRadius * 2))
        ctx.setFillColor(pinholeColor.cg)
        ctx.fillEllipse(in: CGRect(x: center.x - hubRadius, y: center.y - hubRadius, width: hubRadius * 2, height: hubRadius * 2))
        ctx.restoreGState()
    }

    // Studio vermilion REC indicator LED at top-right above capsule
    let ledCenter = pt(72.0, 22.5)
    let ledR = dim(4.6)
    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: dim(4.5), color: ledGlowColor.cg)
    ctx.setFillColor(ledColor.cg)
    ctx.fillEllipse(in: CGRect(x: ledCenter.x - ledR, y: ledCenter.y - ledR, width: ledR * 2, height: ledR * 2))
    ctx.restoreGState()

    savePNG(ctx, to: outPath)
}

let args = CommandLine.arguments
if args.count < 2 {
    fputs("Usage: swift renderer <outDir>\n", stderr)
    exit(1)
}
let outDir = args[1]
try! FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)

renderIOSAppIcon(size: 1024, variant: .standard, outPath: (outDir as NSString).appendingPathComponent("AppIcon.png"))
renderIOSAppIcon(size: 1024, variant: .dark, outPath: (outDir as NSString).appendingPathComponent("AppIcon-Dark.png"))
renderIOSAppIcon(size: 1024, variant: .tinted, outPath: (outDir as NSString).appendingPathComponent("AppIcon-Tinted.png"))
"""


def main() -> None:
    APPICONSET.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="heard-anker-icon-") as tmp:
        swift_file = Path(tmp) / "render.swift"
        swift_file.write_text(SWIFT_RENDERER, encoding="utf-8")
        subprocess.run(["swift", str(swift_file), str(APPICONSET)], check=True)

    for name in ("AppIcon.png", "AppIcon-Dark.png", "AppIcon-Tinted.png"):
        p = APPICONSET / name
        print(f"generated: {p.relative_to(ROOT)} ({p.stat().st_size} bytes)")


if __name__ == "__main__":
    main()
