import AppKit
import ImageIO

let source = URL(fileURLWithPath: CommandLine.arguments[1])
let dir = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
guard let file = CGImageSourceCreateWithURL(source as CFURL, nil),
    let artwork = CGImageSourceCreateImageAtIndex(file, 0, nil)
else { fatalError("无法读取卷轴图标原稿") }

// The homepage and macOS use the same artwork. Leave space for the dock shadow.
let face = CGRect(x: 98, y: 98, width: 828, height: 828)
let mask = CGPath(roundedRect: face, cornerWidth: 190, cornerHeight: 190, transform: nil)
let bleed = face.width * 0.016
let space = CGColorSpace(name: CGColorSpace.sRGB)!
for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let pixels = size * scale
        let cg = CGContext(
            data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
            space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let k = CGFloat(pixels) / 1024
        cg.scaleBy(x: k, y: k)
        cg.saveGState()
        cg.setShadow(
            offset: CGSize(width: 0, height: -12 * k), blur: 20 * k,
            color: CGColor(gray: 0, alpha: 0.21))
        cg.setFillColor(CGColor(gray: 0.4, alpha: 1))
        cg.addPath(mask)
        cg.fillPath()
        cg.restoreGState()
        cg.addPath(mask)
        cg.clip()
        cg.interpolationQuality = .high
        cg.draw(artwork, in: face.insetBy(dx: -bleed, dy: -bleed))
        let name = "icon_\(size)x\(size)" + (scale == 2 ? "@2x" : "") + ".png"
        let image = NSBitmapImageRep(cgImage: cg.makeImage()!)
        try image.representation(using: .png, properties: [:])!.write(to: dir.appendingPathComponent(name))
    }
}
