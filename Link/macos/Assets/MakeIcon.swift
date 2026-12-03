import AppKit
import CoreGraphics

let out = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
for side in [16, 32, 128, 256, 512] {
    for multiplier in [1, 2] {
        let px = side * multiplier
        let rgb = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0,
                            space: rgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let factor = CGFloat(px) / 1024
        ctx.scaleBy(x: factor, y: factor)
        func round(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat) -> CGPath {
            CGPath(roundedRect: CGRect(x: x, y: y, width: w, height: h), cornerWidth: r, cornerHeight: r, transform: nil)
        }
        let slate = CGColor(srgbRed: 0.06, green: 0.09, blue: 0.13, alpha: 1)
        let teal = CGColor(srgbRed: 0.42, green: 0.89, blue: 0.76, alpha: 1)
        ctx.addPath(round(83, 83, 858, 858, 208))
        ctx.setFillColor(slate)
        ctx.fillPath()
        ctx.addPath(round(320, 235, 438, 520, 75))
        ctx.setFillColor(CGColor(srgbRed: 0.16, green: 0.37, blue: 0.38, alpha: 1))
        ctx.fillPath()
        ctx.addPath(round(265, 285, 435, 520, 75))
        ctx.setLineWidth(24)
        ctx.setStrokeColor(teal)
        ctx.setFillColor(slate)
        ctx.drawPath(using: .fillStroke)
        ctx.setFillColor(teal)
        ctx.addPath(round(380, 746, 205, 99, 42))
        ctx.addPath(round(340, 598, 284, 31, 15))
        ctx.addPath(round(340, 511, 284, 31, 15))
        ctx.addPath(round(340, 424, 202, 31, 15))
        ctx.fillPath()
        let bmp = NSBitmapImageRep(cgImage: ctx.makeImage()!)
        let suffix = multiplier == 2 ? "@2x" : ""
        let name = "icon_\(side)x\(side)\(suffix).png"
        try bmp.representation(using: .png, properties: [:])!.write(to: out.appendingPathComponent(name))
    }
}
