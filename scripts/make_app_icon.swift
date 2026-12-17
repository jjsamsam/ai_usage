import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let size = 1024
let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
let cg = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8,
                   bytesPerRow: size * 4, space: colorSpace,
                   bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
func color(_ hex: UInt32) -> CGColor {
    func channel(_ shift: UInt32) -> CGFloat { CGFloat((hex >> shift) & 255) / 255 }
    return CGColor(srgbRed: channel(16), green: channel(8), blue: channel(0), alpha: 1)
}
func angle(_ value: CGFloat) -> CGFloat { value * .pi / 180 }
let canvas = CGRect(x: 0, y: 0, width: size, height: size)
let surface = CGGradient(colorsSpace: colorSpace,
                         colors: [color(0x1B3041), color(0x101524), color(0x0B101D)] as CFArray,
                         locations: [0, 0.64, 1])!
cg.drawLinearGradient(surface, start: CGPoint(x: 56, y: 1000),
                      end: CGPoint(x: 902, y: 6), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])

let center = CGPoint(x: 512, y: 510)
let radius: CGFloat = 294
let outer = CGRect(x: center.x-radius, y: center.y-radius, width: radius*2, height: radius*2)
cg.setLineCap(.round)
cg.setLineWidth(69)
cg.setStrokeColor(color(0x293547))
cg.strokeEllipse(in: outer)

let gauge = CGMutablePath()
gauge.addArc(center: center, radius: radius, startAngle: angle(90), endAngle: angle(-170), clockwise: true)
cg.saveGState()
cg.addPath(gauge)
cg.replacePathWithStrokedPath()
cg.clip()
let meter = CGGradient(colorsSpace: colorSpace,
                      colors: [color(0xA1FCE0), color(0x50F0B7), color(0x24B98A)] as CFArray,
                      locations: [0, 0.55, 1])!
cg.drawLinearGradient(meter, start: CGPoint(x: 740, y: 800), end: CGPoint(x: 320, y: 218),
                      options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
cg.restoreGState()

let bars: [(CGFloat, CGFloat)] = [(397, 95), (482, 176), (567, 250)]
for (x, height) in bars {
    let rect = CGRect(x: x, y: 380, width: 60, height: height)
    cg.setFillColor(color(0xBFFFEA))
    cg.addPath(CGPath(roundedRect: rect, cornerWidth: 18, cornerHeight: 18, transform: nil))
    cg.fillPath()
}

let path = URL(fileURLWithPath: CommandLine.arguments[1])
let writer = CGImageDestinationCreateWithURL(path as CFURL, UTType.png.identifier as CFString, 1, nil)!
CGImageDestinationAddImage(writer, cg.makeImage()!, nil)
guard CGImageDestinationFinalize(writer) else {
    fatalError("Could not write app icon")
}
