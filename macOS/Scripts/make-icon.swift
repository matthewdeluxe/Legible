// Draws Legible's macOS app icon, the Windows icon's document glyph on a macOS-style rounded tile,
// and writes a 1024 px PNG. build-app.sh turns it into Legible.icns.
// Usage: swift Scripts/make-icon.swift <output.png>
import AppKit

let size: CGFloat = 1024
let output = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon.png"
let space = CGColorSpace(name: CGColorSpace.sRGB)!
let ctx = CGContext(data: nil, width: Int(size), height: Int(size), bitsPerComponent: 8, bytesPerRow: 0,
                    space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}
func rounded(_ r: CGRect, _ radius: CGFloat) -> CGPath { CGPath(roundedRect: r, cornerWidth: radius, cornerHeight: radius, transform: nil) }

// Tile: the macOS icon grid's 824 px rounded square with a soft shadow and a blue gradient.
let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: color(0x000000, 0.28))
ctx.addPath(rounded(tile, 185)); ctx.setFillColor(color(0x1E40AF)); ctx.fillPath()
ctx.restoreGState()
ctx.saveGState()
ctx.addPath(rounded(tile, 185)); ctx.clip()
let gradient = CGGradient(colorsSpace: space, colors: [color(0x60A5FA), color(0x2563EB), color(0x1E3A8A)] as CFArray, locations: [0, 0.55, 1])!
ctx.drawLinearGradient(gradient, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])
ctx.restoreGState()

// Document page with a folded corner, scaled from the Windows icon's 512 px artwork (y flipped).
let s: CGFloat = 1.25
func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: 512 + (x - 256) * s, y: 512 - (y - 256) * s) }
let page = CGMutablePath()
page.move(to: p(110, 30)); page.addLine(to: p(330, 30)); page.addLine(to: p(432, 132))
page.addLine(to: p(432, 448)); page.addArc(tangent1End: p(432, 482), tangent2End: p(398, 482), radius: 34 * s)
page.addLine(to: p(114, 482)); page.addArc(tangent1End: p(80, 482), tangent2End: p(80, 448), radius: 34 * s)
page.addLine(to: p(80, 64)); page.addArc(tangent1End: p(80, 30), tangent2End: p(114, 30), radius: 34 * s)
page.closeSubpath()
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: color(0x0B1B4D, 0.45))
ctx.addPath(page); ctx.setFillColor(color(0xFFFFFF)); ctx.fillPath()
ctx.restoreGState()
ctx.addPath(page); ctx.setStrokeColor(color(0x1E3A5F)); ctx.setLineWidth(18 * s); ctx.setLineJoin(.round); ctx.strokePath()

let fold = CGMutablePath()
fold.move(to: p(330, 30)); fold.addLine(to: p(330, 132)); fold.addLine(to: p(432, 132)); fold.closeSubpath()
ctx.addPath(fold); ctx.setFillColor(color(0xDCE3F2)); ctx.fillPath()
ctx.addPath(fold); ctx.strokePath()

// Text lines, one of them selected, and an I-beam cursor.
func bar(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ c: CGColor) {
    let a = p(x, y + h), b = p(x + w, y)
    ctx.addPath(rounded(CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y), h * s / 2)); ctx.setFillColor(c); ctx.fillPath()
}
let gray = color(0x8C98AC)
bar(130, 127, 175, 26, gray)
bar(130, 195, 250, 26, gray)
ctx.addPath(rounded(CGRect(x: p(120, 324).x, y: p(120, 324).y, width: 270 * s, height: 76 * s), 12 * s))
ctx.setFillColor(color(0x2563EB)); ctx.fillPath()
bar(138, 276, 184, 20, color(0xFFFFFF))
bar(130, 359, 250, 26, gray)
bar(130, 415, 182, 26, gray)

ctx.setStrokeColor(color(0x0F1F45)); ctx.setLineCap(.round); ctx.setLineWidth(16 * s)
ctx.move(to: p(380, 223)); ctx.addLine(to: p(428, 223))
ctx.move(to: p(380, 347)); ctx.addLine(to: p(428, 347))
ctx.move(to: p(404, 223)); ctx.addLine(to: p(404, 347))
ctx.strokePath()

let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: output))
print("Wrote \(output)")
