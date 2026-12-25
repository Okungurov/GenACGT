import AppKit
import SwiftUI
for f in ["JostGenACGT-Regular","JostGenACGT-Medium"] { CTFontManagerRegisterFontsForURL(URL(fileURLWithPath: "BundledResources/fonts/\(f).ttf") as CFURL, .process, nil) }
func reg(_ s: CGFloat) -> Font { .custom("JostGenACGT-Regular", size: s) }
func med(_ s: CGFloat) -> Font { .custom("JostGenACGT-Medium", size: s) }
struct M: View { let m: Mark; let side: CGFloat; let dark: Bool
  var body: some View { Canvas { c, z in c.withCGContext { m.draw(in: $0, rect: CGRect(origin: .zero, size: z), ink: .system(dark: dark)) } }.frame(width: side, height: side) } }
struct S: View { let s: FileSign; let side: CGFloat; let dark: Bool
  var body: some View { Canvas { c, z in c.withCGContext { s.draw(in: $0, rect: CGRect(origin: .zero, size: z), ink: .system(dark: dark)) } }.frame(width: side, height: side) } }
struct Sheet: View { let dark: Bool
  func big(_ t: String, _ ms: [Mark]) -> some View { VStack(alignment: .leading, spacing: 10) { Text(t).font(med(14))
    HStack(spacing: 34) { ForEach(Array(ms.enumerated()), id: \.offset) { i, m in VStack(spacing: 8) { M(m: m, side: 64, dark: dark); HStack(spacing: 10) { M(m: m, side: 20, dark: dark); M(m: m, side: 12, dark: dark) }; Text("\(i + 1)").font(reg(12)).foregroundStyle(.secondary) } } } } }
  func head<I: View>(_ t: String, _ icon: I) -> some View { HStack(spacing: 8) { icon; Text(t).font(med(14)); Spacer() }.padding(.horizontal, 10).frame(width: 330, height: 36).overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator)) }
  func row(_ m: Mark) -> some View { HStack(spacing: 5) { M(m: m, side: 11, dark: dark); Text("Yours").font(reg(11)); S(s: .bam, side: 13, dark: dark).padding(.leading, 14); Text("Lab_HG002_30x.bam").font(reg(12)) }.padding(.leading, 26) }
  var body: some View { VStack(alignment: .leading, spacing: 22) {
    HStack(alignment: .top, spacing: 60) { big("Make", [.make1, .make2, .make3]); big("Source (Finder)", [.folder1, .folder2, .folder3]) }
    HStack(alignment: .top, spacing: 18) { ForEach(0..<3) { k in VStack(alignment: .leading, spacing: 8) { Text("\(k + 1)").font(reg(12)).foregroundStyle(.secondary)
      head("Source", M(m: [.folder1, .folder2, .folder3][k], side: 20, dark: dark)); row([.make1, .make2, .make3][k])
      head("Make", M(m: [.make1, .make2, .make3][k], side: 18, dark: dark)) } } } }
    .padding(24).background(dark ? Color(white: 0.13) : .white).environment(\.colorScheme, dark ? .dark : .light) } }
@MainActor func out(_ dark: Bool) { let r = ImageRenderer(content: Sheet(dark: dark)); r.scale = 2
  try! NSBitmapImageRep(cgImage: r.cgImage!).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(CommandLine.arguments[1])/make-source-\(dark ? "dark" : "light").png")) }
MainActor.assumeIsolated { out(false); out(true) }
