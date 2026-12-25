import AppKit
let folder = CommandLine.arguments[1], out = CommandLine.arguments[2]
let kinds = ["fastq","sam","bam","cram","index","vcf","gvcf","genotypes","bed","fasta","report","record"]
let W = 12*170+20, H = 760
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: W, pixelsHigh: H, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
let c = NSGraphicsContext(bitmapImageRep: rep)!; NSGraphicsContext.current = c
NSColor.white.setFill(); NSRect(x:0,y:0,width:W,height:H).fill()
NSColor(white:0.12,alpha:1).setFill(); NSRect(x:0,y:H-420,width:W,height:210).fill()
func put(_ p: String, _ x: Int, _ yTop: Int, _ w: Int, smooth: Bool = true) { guard let i = NSImage(contentsOfFile: p) else { print("no",p); return }
  c.imageInterpolation = smooth ? .high : .none
  i.draw(in: NSRect(x:x,y:H-yTop-w,width:w,height:w)) }
for (n,k) in kinds.enumerated() { let x = 20+n*170
  for (r,t) in ["light","dark"].enumerated() {
    put("\(folder)/\(k)-128-\(t).png", x, 20+r*210, 128)
    put("\(folder)/\(k)-16-\(t).png", x, 160+r*210, 32, smooth: false)
    put("\(folder)/\(k)-32-\(t).png", x+50, 156+r*210, 40)
  }
  put("\(folder)/\(k).iconset/icon_256x256.png", x-10, 430, 160)
  put("\(folder)/\(k).iconset/icon_16x16@2x.png", x, 610, 32, smooth: false)
  put("\(folder)/\(k).iconset/icon_32x32@2x.png", x+50, 600, 64, smooth: false)
  put("\(folder)/\(k).iconset/icon_16x16.png", x, 690, 48, smooth: false)
}
try! rep.representation(using:.png,properties:[:])!.write(to: URL(fileURLWithPath: out))
