import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(red: r, green: g, blue: b, alpha: alpha)
}

func icon(pixels: Int) -> CGImage {
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8,
                        bytesPerRow: 0, space: space,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let scale = CGFloat(pixels) / 1024
    ctx.translateBy(x: 0, y: CGFloat(pixels))
    ctx.scaleBy(x: scale, y: -scale)

    let tile = CGPath(roundedRect: CGRect(x: 76, y: 76, width: 872, height: 872),
                      cornerWidth: 196, cornerHeight: 196, transform: nil)
    ctx.saveGState()
    ctx.addPath(tile)
    ctx.clip()
    let gradient = CGGradient(colorsSpace: space, colors: [
        color(0.11, 0.25, 0.29), color(0.035, 0.075, 0.12)
    ] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(gradient, start: CGPoint(x: 210, y: 96),
                           end: CGPoint(x: 780, y: 950), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    ctx.setFillColor(color(0.45, 0.83, 0.73, 0.09))
    for row in 0..<3 {
        for column in 0..<3 where (row + column).isMultiple(of: 2) {
            ctx.fill(CGRect(x: 622 + column * 108, y: 624 + row * 108, width: 108, height: 108))
        }
    }
    ctx.restoreGState()
    ctx.addPath(tile)
    ctx.setStrokeColor(color(0.47, 0.85, 0.75, 0.25))
    ctx.setLineWidth(6)
    ctx.strokePath()

    let horse = CGMutablePath()
    horse.move(to: CGPoint(x: 343, y: 699))
    horse.addQuadCurve(to: CGPoint(x: 447, y: 507), control: CGPoint(x: 352, y: 611))
    horse.addQuadCurve(to: CGPoint(x: 485, y: 440), control: CGPoint(x: 482, y: 471))
    horse.addQuadCurve(to: CGPoint(x: 542, y: 502), control: CGPoint(x: 517, y: 464))
    horse.addQuadCurve(to: CGPoint(x: 660, y: 493), control: CGPoint(x: 583, y: 544))
    horse.addLine(to: CGPoint(x: 701, y: 470))
    horse.addQuadCurve(to: CGPoint(x: 706, y: 429), control: CGPoint(x: 723, y: 454))
    horse.addLine(to: CGPoint(x: 595, y: 322))
    horse.addQuadCurve(to: CGPoint(x: 566, y: 306), control: CGPoint(x: 582, y: 310))
    horse.addLine(to: CGPoint(x: 556, y: 235))
    horse.addQuadCurve(to: CGPoint(x: 535, y: 227), control: CGPoint(x: 554, y: 215))
    horse.addLine(to: CGPoint(x: 479, y: 272))
    horse.addQuadCurve(to: CGPoint(x: 362, y: 327), control: CGPoint(x: 408, y: 282))
    horse.addQuadCurve(to: CGPoint(x: 288, y: 559), control: CGPoint(x: 277, y: 409))
    horse.addQuadCurve(to: CGPoint(x: 381, y: 473), control: CGPoint(x: 335, y: 505))
    horse.addQuadCurve(to: CGPoint(x: 294, y: 699), control: CGPoint(x: 307, y: 577))
    horse.closeSubpath()

    let foot = CGPath(roundedRect: CGRect(x: 278, y: 694, width: 409, height: 65),
                      cornerWidth: 25, cornerHeight: 25, transform: nil)
    let platform = CGPath(roundedRect: CGRect(x: 246, y: 776, width: 474, height: 45),
                          cornerWidth: 20, cornerHeight: 20, transform: nil)
    ctx.setFillColor(color(0.73, 0.98, 0.86))
    for path in [horse, foot, platform] {
        ctx.addPath(path)
        ctx.fillPath()
    }
    ctx.setFillColor(color(0.075, 0.15, 0.18))
    ctx.fillEllipse(in: CGRect(x: 560, y: 367, width: 34, height: 34))
    return ctx.makeImage()!
}

guard CommandLine.arguments.count == 2 else { exit(2) }
let output = URL(fileURLWithPath: CommandLine.arguments[1])

func appendLength(_ count: Int, to data: inout Data) {
    var bigEndian = UInt32(count).bigEndian
    withUnsafeBytes(of: &bigEndian) { data.append(contentsOf: $0) }
}

// Each ICNS element contains a four-byte type, a big-endian length including
// its header, and a PNG payload. Include both standard and Retina variants.
let sizes = [("icp4", 16), ("icp5", 32), ("ic11", 32), ("ic12", 64), ("ic07", 128),
             ("ic08", 256), ("ic13", 256), ("ic09", 512), ("ic14", 512), ("ic10", 1024)]
var elements = Data()
for (type, pixels) in sizes {
    let png = NSMutableData()
    let destination = CGImageDestinationCreateWithData(png, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, icon(pixels: pixels), nil)
    guard CGImageDestinationFinalize(destination) else { exit(1) }
    if type == "ic09" {
        let preview = output.deletingPathExtension().appendingPathExtension("png")
        try (png as Data).write(to: preview, options: .atomic)
    }
    elements.append(contentsOf: type.utf8)
    appendLength(png.length + 8, to: &elements)
    elements.append(png as Data)
}
var container = Data("icns".utf8)
appendLength(elements.count + 8, to: &container)
container.append(elements)
try container.write(to: output, options: .atomic)
