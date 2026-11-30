// Draws Box Mail's app icon: swift scripts/make-icon.swift OUT.png
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let s = 1024.0
let ctx = CGContext(data: nil, width: 1024, height: 1024, bitsPerComponent: 8, bytesPerRow: 0,
                    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
ctx.setFillColor(CGColor(red: 0.047, green: 0.047, blue: 0.055, alpha: 1))
ctx.fill(CGRect(x: 0, y: 0, width: s, height: s))

// A square-cornered envelope in one stroke weight, like a glyph from a terminal face.
let ink = CGColor(red: 0.945, green: 0.937, blue: 0.925, alpha: 1)
let w = 60.0
let box = CGRect(x: 212, y: 302, width: 600, height: 420)
ctx.setStrokeColor(ink)
ctx.setLineWidth(w)
ctx.setLineJoin(.miter)
ctx.setLineCap(.butt)
ctx.stroke(box)
// The flap: from the top corners down to the middle.
ctx.saveGState()
ctx.clip(to: box)
ctx.move(to: CGPoint(x: box.minX, y: box.maxY))
ctx.addLine(to: CGPoint(x: box.midX, y: box.midY - 20))
ctx.addLine(to: CGPoint(x: box.maxX, y: box.maxY))
ctx.strokePath()
ctx.restoreGState()

let url = URL(fileURLWithPath: CommandLine.arguments[1])
let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
precondition(CGImageDestinationFinalize(dest))
