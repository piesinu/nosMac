// Draws the 1024×1024 app icon: a full-bleed blue gradient with the logo on top.
// macOS rounds the corners itself; a full square means it adds no grey plate.
// Usage: swift makeicon.swift <logo.png> <out.png>
import AppKit

let args = CommandLine.arguments
guard args.count == 3, let logo = NSImage(contentsOfFile: args[1])?
    .cgImage(forProposedRect: nil, context: nil, hints: nil) else {
    FileHandle.standardError.write(Data("usage: makeicon <logo.png> <out.png>\n".utf8))
    exit(1)
}

let size = 1024
let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                    space: CGColorSpace(name: CGColorSpace.sRGB)!,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!

// Light blue at the top to deep navy at the bottom, like NosTale's sky.
let colors = [CGColor(srgbRed: 0.24, green: 0.52, blue: 0.93, alpha: 1),
              CGColor(srgbRed: 0.05, green: 0.16, blue: 0.42, alpha: 1)] as CFArray
let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors, locations: [0, 1])!
ctx.drawLinearGradient(gradient, start: CGPoint(x: 0, y: size), end: .zero, options: [])

// Logo centred, 82% of the width (Apple's icon grid keeps art inside roughly that).
let width = Double(size) * 0.82
let height = width * Double(logo.height) / Double(logo.width)
ctx.draw(logo, in: CGRect(x: (Double(size) - width) / 2, y: (Double(size) - height) / 2,
                          width: width, height: height))

let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: args[2]))
