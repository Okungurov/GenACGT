import AppKit
import SwiftUI
for f in ["JostGenACGT-Regular","JostGenACGT-Medium","Jost-Light"] { CTFontManagerRegisterFontsForURL(URL(fileURLWithPath: "BundledResources/fonts/\(f).ttf") as CFURL, .process, nil) }
func reg(_ s: CGFloat) -> Font { .custom("JostGenACGT-Regular", size: s) }
func med(_ s: CGFloat) -> Font { .custom("JostGenACGT-Medium", size: s) }
struct M: View { let m: Mark; let side: CGFloat; let dark: Bool
  var body: some View { Canvas { c, z in c.withCGContext { m.draw(in: $0, rect: CGRect(origin: .zero, size: z), ink: .system(dark: dark)) } }.frame(width: side, height: side) } }
struct S: View { let s: FileSign; let side: CGFloat; let dark: Bool
  var body: some View { Canvas { c, z in c.withCGContext { s.draw(in: $0, rect: CGRect(origin: .zero, size: z), ink: .system(dark: dark)) } }.frame(width: side, height: side) } }
struct Sheet: View { let dark: Bool
  func big(_ t: String, _ ms: [Mark]) -> some View { VStack(alignment: .leading, spacing: 8) { Text(t).font(med(13))
    HStack(spacing: 22) { ForEach(Array(ms.enumerated()), id: \.offset) { i, m in VStack(spacing: 8) { M(m: m, side: 56, dark: dark); HStack(spacing: 8) { M(m: m, side: 18, dark: dark); M(m: m, side: 13, dark: dark) }; Text("\(i + 1)").font(reg(11)).foregroundStyle(.secondary) } } } } }
  func button<I: View>(_ t: String, _ icon: I) -> some View { HStack(spacing: 7) { icon; Text(t).font(reg(14)) }.frame(width: 150, height: 40).background(RoundedRectangle(cornerRadius: 7).fill(dark ? Color(white: 0.2) : Color(white: 0.95))) }
  func set(_ k: Int) -> [Mark] { [[.haplo1, .export1, .y1, .mt1], [.haplo2, .export2, .y2, .mt2], [.haplo3, .export3, .y3, .mt3]][k] }
  var body: some View { VStack(alignment: .leading, spacing: 22) {
    HStack(spacing: 48) { big("Haplogroup", [.haplo1, .haplo2, .haplo3]); big("Export", [.export1, .export2, .export3]) }
    HStack(spacing: 48) { big("Y", [.y1, .y2, .y3]); big("mtDNA", [.mt1, .mt2, .mt3]) }
    ForEach(0..<3) { k in let s = set(k); VStack(alignment: .leading, spacing: 8) { Text("Set \(k + 1)").font(reg(11)).foregroundStyle(.secondary)
      HStack(spacing: 8) { button("Make FASTQ…", S(s: .fastq, side: 15, dark: dark)); button("Build BAM…", S(s: .bam, side: 17, dark: dark)); button("Export…", M(m: s[1], side: 16, dark: dark)); button("Haplogroup Data", M(m: s[0], side: 16, dark: dark)); button("Health Report", S(s: .report, side: 15, dark: dark)) }
      HStack(spacing: 28) { ForEach(0..<2) { i in VStack(spacing: 1) { HStack(spacing: 4) { M(m: s[2 + i], side: 12, dark: dark); Text(i == 0 ? "Y" : "mtDNA").font(reg(11)).foregroundStyle(.secondary) }; Text(i == 0 ? "E-V13" : "H2a1").font(reg(13)) } } } } } }
    .padding(22).background(dark ? Color(white: 0.13) : .white).environment(\.colorScheme, dark ? .dark : .light) } }
@MainActor func out(_ dark: Bool) { let r = ImageRenderer(content: Sheet(dark: dark)); r.scale = 2
  try! NSBitmapImageRep(cgImage: r.cgImage!).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(CommandLine.arguments[1])/marks-\(dark ? "dark" : "light").png")) }
MainActor.assumeIsolated { out(false); out(true) }
