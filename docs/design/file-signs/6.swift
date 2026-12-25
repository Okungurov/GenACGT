import AppKit
import SwiftUI
for f in ["JostGenACGT-Regular","JostGenACGT-Medium"] { CTFontManagerRegisterFontsForURL(URL(fileURLWithPath: "BundledResources/fonts/\(f).ttf") as CFURL, .process, nil) }
struct Sign: View { let s: FileSign; let side: CGFloat; let dark: Bool
  var body: some View { Canvas { c, z in c.withCGContext { s.draw(in: $0, rect: CGRect(x: (z.width-side)/2, y: (z.height-side)/2, width: side, height: side), ink: .system(dark: dark)) } }.frame(width: 16, height: 16) } }
func side(_ k: Int, _ s: FileSign) -> CGFloat {
  switch k { case 0: 16; case 1: 13; case 2: 12
  default: s == .fastq || s == .sam || s == .fasta || s == .report || s == .vcf || s == .gvcf ? 11 : 13 } }
struct Sheet: View { let dark: Bool
  var body: some View { HStack(alignment: .top, spacing: 26) { ForEach(0..<4) { k in VStack(alignment: .leading, spacing: 7) {
    Text(["now: 16", "13", "12", "by eye: 13 / 11"][k]).font(.custom("JostGenACGT-Regular", size: 11)).foregroundStyle(.secondary)
    ForEach(Array([("37", Color.blue, FileSign.fastq, "S1_L001_R1.fastq"), ("37", .blue, .sam, "HG002.sam"), ("38", .green, .bam, "HG002.bam"), ("T2T", .red, .cram, "HG002.cram"), ("38", .green, .index, "HG002.bam.bai"), ("37", .blue, .vcf, "HG002.vcf.gz"), ("37", .blue, .gvcf, "HG002.g.vcf.gz"), ("37", .blue, .genotypes, "HG002.txt"), ("38", .green, .bed, "regions.bed"), ("38", .green, .fasta, "panel.fa"), ("38", .green, .report, "Health.pdf"), ("38", .green, .record, "run.log")].enumerated()), id: \.offset) { _, r in
      HStack(spacing: 4) { Text(r.0).font(.custom("JostGenACGT-Medium", size: 11)).foregroundStyle(r.1).frame(width: 24); Sign(s: r.2, side: side(k, r.2), dark: dark); Text(r.3).font(.custom("JostGenACGT-Regular", size: 12)) } } } } }
    .padding(16).background(dark ? Color(white: 0.13) : .white).environment(\.colorScheme, dark ? .dark : .light) } }
@MainActor func out(_ dark: Bool) { let r = ImageRenderer(content: Sheet(dark: dark)); r.scale = 2
  let b = NSBitmapImageRep(cgImage: r.cgImage!); try! b.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(CommandLine.arguments[1])/scale-\(dark ? "dark" : "light").png")) }
MainActor.assumeIsolated { out(false); out(true) }
