// The signs of the files (Sources/GenACGT/UI/FileSign.swift) as pictures.
//   swiftc -O -parse-as-library tools/file_signs.swift Sources/GenACGT/UI/FileSign.swift -o /tmp/file_signs
//   /tmp/file_signs signs <folder>    every sign at 16, 32, and 128 pt (@2x), light and dark: for a look
//   /tmp/file_signs icons <folder>    Finder's document icons, one .icns a kind (build.sh puts them in the app)
import AppKit

@main struct FileSigns {
    static func image(_ width: Int, _ height: Int, _ draw: (CGContext) -> Void) -> CGImage {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.translateBy(x: 0, y: CGFloat(height)); context.scaleBy(x: 1, y: -1)
        draw(context)
        return context.makeImage()!
    }

    static func write(_ image: CGImage, _ url: URL) throws {
        try NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])!.write(to: url)
    }

    /// A document's page with a turned corner, the sign on it, and the kind's name under it where it can be read.
    static func page(_ sign: FileSign, _ pixels: Int) -> CGImage {
        image(pixels, pixels) { context in
            let s = CGFloat(pixels), small = pixels <= 32
            let page = small ? CGRect(x: s * 0.0625, y: 0, width: s * 0.875, height: s) : CGRect(x: s * 0.14, y: s * 0.05, width: s * 0.72, height: s * 0.9)
            let fold = small ? s * 0.19 : s * 0.17, radius = small ? s * 0.06 : s * 0.045
            let outline = CGMutablePath()
            outline.move(to: CGPoint(x: page.minX + radius, y: page.minY))
            outline.addLine(to: CGPoint(x: page.maxX - fold, y: page.minY))
            outline.addLine(to: CGPoint(x: page.maxX, y: page.minY + fold))
            outline.addArc(tangent1End: CGPoint(x: page.maxX, y: page.maxY), tangent2End: CGPoint(x: page.minX, y: page.maxY), radius: radius)
            outline.addArc(tangent1End: CGPoint(x: page.minX, y: page.maxY), tangent2End: CGPoint(x: page.minX, y: page.minY), radius: radius)
            outline.addArc(tangent1End: CGPoint(x: page.minX, y: page.minY), tangent2End: CGPoint(x: page.maxX, y: page.minY), radius: radius)
            outline.closeSubpath()
            context.saveGState()
            if !small { context.setShadow(offset: CGSize(width: 0, height: -s * 0.008), blur: s * 0.025, color: NSColor(white: 0, alpha: 0.35).cgColor) }
            context.setFillColor(.white); context.addPath(outline); context.fillPath()
            context.restoreGState()
            context.setStrokeColor(NSColor(white: 0, alpha: small ? 0.28 : 0.14).cgColor)
            context.setLineWidth(max(1, s * 0.004)); context.addPath(outline); context.strokePath()
            let turned = CGMutablePath()
            turned.move(to: CGPoint(x: page.maxX - fold, y: page.minY))
            turned.addArc(tangent1End: CGPoint(x: page.maxX - fold, y: page.minY + fold), tangent2End: CGPoint(x: page.maxX, y: page.minY + fold), radius: radius)
            turned.addLine(to: CGPoint(x: page.maxX, y: page.minY + fold)); turned.closeSubpath()
            context.setFillColor(NSColor(white: 0.86, alpha: 1).cgColor); context.addPath(turned); context.fillPath()
            let side = small ? s * 0.625 : s * 0.4
            sign.draw(in: context, rect: CGRect(x: page.midX - side / 2, y: small ? s * 0.27 : page.minY + s * 0.2, width: side, height: side), ink: .system(dark: false))
            guard !small else { return }
            let font = NSFont(name: "JostGenACGT-Medium", size: s * 0.105) ?? .systemFont(ofSize: s * 0.105, weight: .semibold)
            let text = NSAttributedString(string: sign.label, attributes: [.font: font, .foregroundColor: NSColor(white: 0.36, alpha: 1), .kern: s * 0.004])
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
            text.draw(at: CGPoint(x: page.midX - text.size().width / 2, y: page.maxY - s * 0.075 - text.size().height))
            NSGraphicsContext.restoreGraphicsState()
        }
    }

    static func main() throws {
        let arguments = CommandLine.arguments
        guard arguments.count >= 3 else { print("usage: file_signs signs|icons <folder> [fonts folder]"); exit(1) }
        let folder = URL(fileURLWithPath: arguments[2], isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if arguments.count > 3, let fonts = try? FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: arguments[3]), includingPropertiesForKeys: nil) {
            for font in fonts where font.pathExtension == "ttf" { CTFontManagerRegisterFontsForURL(font as CFURL, .process, nil) }
        }
        for sign in FileSign.allCases {
            if arguments[1] == "signs" {
                for (points, dark) in [(16, false), (16, true), (32, false), (32, true), (128, false), (128, true)] {
                    let picture = image(points * 2, points * 2) { sign.draw(in: $0, rect: CGRect(x: 0, y: 0, width: points * 2, height: points * 2), ink: .system(dark: dark)) }
                    try write(picture, folder.appending(path: "\(sign.rawValue)-\(points)-\(dark ? "dark" : "light").png"))
                }
            }
            let set = folder.appending(path: "\(sign.rawValue).iconset", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
            for points in [16, 32, 128, 256, 512] {
                try write(page(sign, points), set.appending(path: "icon_\(points)x\(points).png"))
                try write(page(sign, points * 2), set.appending(path: "icon_\(points)x\(points)@2x.png"))
            }
            guard arguments[1] == "icons" else { continue }
            let tool = Process()
            tool.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
            tool.arguments = ["-c", "icns", set.path, "-o", folder.appending(path: "File-\(sign.rawValue).icns").path]
            try tool.run(); tool.waitUntilExit()
            guard tool.terminationStatus == 0 else { print("iconutil failed for \(sign.rawValue)"); exit(1) }
            try FileManager.default.removeItem(at: set)
        }
        print("\(FileSign.allCases.count) signs in \(folder.path)")
    }
}
