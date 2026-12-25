import AppKit
/// Candidates: haplogroup, export, Y, mtDNA, Make, the kit's folder. 16 by 16, y down.
enum Mark: String, CaseIterable {
    case haplo1, haplo2, haplo3, export1, export2, export3, y1, y2, y3, mt1, mt2, mt3, make1, make2, make3, folder1, folder2, folder3
    func draw(in c: CGContext, rect: CGRect, ink: FileSign.Ink) {
        c.saveGState(); defer { c.restoreGState() }
        c.translateBy(x: rect.minX, y: rect.minY); c.scaleBy(x: rect.width / 16, y: rect.height / 16)
        c.setLineCap(.round); c.setLineJoin(.round)
        func b(_ k: FileSign.Base) -> NSColor { ink.bases[k]! }
        func bar(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ color: NSColor) {
            c.setFillColor(color.cgColor); let r = min(w, h) / 2
            c.addPath(CGPath(roundedRect: CGRect(x: x, y: y, width: w, height: h), cornerWidth: r, cornerHeight: r, transform: nil)); c.fillPath() }
        func dot(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat, _ color: NSColor) { c.setFillColor(color.cgColor); c.fillEllipse(in: CGRect(x: x-r, y: y-r, width: 2*r, height: 2*r)) }
        func path(_ pts: [(CGFloat, CGFloat)], _ w: CGFloat, _ color: NSColor) {
            c.setStrokeColor(color.cgColor); c.setLineWidth(w); c.move(to: CGPoint(x: pts[0].0, y: pts[0].1))
            for p in pts.dropFirst() { c.addLine(to: CGPoint(x: p.0, y: p.1)) }; c.strokePath() }
        func arc(_ r: CGFloat, _ from: CGFloat, _ to: CGFloat, _ w: CGFloat, _ color: NSColor, cap: CGLineCap = .butt) {
            c.setLineCap(cap); c.setStrokeColor(color.cgColor); c.setLineWidth(w)
            c.addArc(center: CGPoint(x: 8, y: 8), radius: r, startAngle: from * .pi / 180, endAngle: to * .pi / 180, clockwise: false); c.strokePath(); c.setLineCap(.round) }
        switch self {
        case .haplo1: // a tree lying on its side: the branches' ends are reads, yours in colour
            path([(1, 8), (3.5, 8)], 1.5, ink.line)
            path([(3.5, 3.25), (3.5, 11)], 1.5, ink.line); path([(3.5, 3.25), (9, 3.25)], 1.5, ink.line); path([(3.5, 11), (7, 11)], 1.5, ink.line)
            path([(7, 8.25), (7, 13.75)], 1.5, ink.line); path([(7, 8.25), (9, 8.25)], 1.5, ink.line); path([(7, 13.75), (9, 13.75)], 1.5, ink.line)
            bar(9, 2, 6, 2.5, ink.faint); bar(9, 7, 6.5, 2.5, b(.t)); bar(9, 12.5, 5, 2.5, ink.faint)
        case .haplo2: // a tree standing up, a base at each end
            path([(8, 15), (8, 11)], 1.5, ink.line); path([(8, 11), (3, 7), (3, 4)], 1.5, ink.line); path([(8, 11), (11, 8)], 1.5, ink.line)
            path([(11, 8), (8.25, 4)], 1.5, ink.line); path([(11, 8), (13.5, 4)], 1.5, ink.line)
            dot(3, 3.5, 2.25, b(.a)); dot(8.25, 3, 2.25, b(.t)); dot(13.5, 3.5, 2.25, b(.c))
        case .haplo3: // the same tree, only your way down it in colour
            path([(8, 11), (3, 7), (3, 4)], 1.5, ink.line); path([(11, 8), (13.5, 4)], 1.5, ink.line)
            path([(8, 15), (8, 11), (11, 8), (8.25, 4)], 1.75, b(.t))
            dot(3, 3.5, 2.1, ink.line); dot(13.5, 3.5, 2.1, ink.line); dot(8.25, 3, 2.4, b(.t))
        case .export1: // reads on the reference, one of them leaving upwards
            path([(8, 10), (8, 2)], 2, b(.c)); path([(4.75, 5), (8, 1.75), (11.25, 5)], 2, b(.c))
            bar(0, 9.5, 5.5, 2.25, ink.faint); bar(10.5, 9.5, 5.5, 2.25, ink.faint); bar(0, 13, 16, 2, ink.line)
        case .export2: // reads, the middle one going out as an arrow
            bar(0, 2.25, 8, 2.5, ink.faint); bar(0, 11.25, 8, 2.5, ink.faint)
            path([(1.25, 8), (14, 8)], 2.5, b(.c)); path([(11, 4.5), (14.5, 8), (11, 11.5)], 2.25, b(.c))
        case .export3: // out of the open tray
            path([(1.25, 9.5), (1.25, 14.25), (14.75, 14.25), (14.75, 9.5)], 1.75, ink.line)
            path([(8, 10.5), (8, 2)], 2, b(.c)); path([(4.75, 5), (8, 1.75), (11.25, 5)], 2, b(.c))
        case .y1: // the chromosome as people draw it, one mutation on it
            path([(3.5, 2.5), (8, 7.5), (12.5, 2.5)], 3, ink.line); path([(8, 7.5), (8, 13.75)], 3, ink.line)
            c.setLineCap(.butt); path([(8, 9.25), (8, 12)], 3, b(.c)); c.setLineCap(.round)
        case .y2: // as on an ideogram: short arm, centromere, long arm with bands
            bar(5.5, 0.5, 5, 4.75, ink.line); bar(5.5, 5.75, 5, 9.75, ink.line)
            c.setFillColor(b(.c).cgColor); c.fill(CGRect(x: 5.5, y: 8.25, width: 5, height: 2)); c.setFillColor(b(.t).cgColor); c.fill(CGRect(x: 5.5, y: 11.25, width: 5, height: 1.5))
        case .y3: // two sister strands joined near the top
            path([(5, 1.75), (7, 5), (5.75, 14.25)], 2.75, ink.line); path([(11, 1.75), (9, 5), (10.25, 14.25)], 2.75, ink.line)
            c.setLineCap(.butt); path([(6.35, 9.4), (6.1, 11.6)], 2.75, b(.c)); path([(9.65, 9.4), (9.9, 11.6)], 2.75, b(.c)); c.setLineCap(.round)
        case .mt1: // the ring it is, one mutation on it
            arc(5.75, 0, 360, 3, ink.line); arc(5.75, -75, -25, 3, b(.t))
        case .mt2: // the ring in four bases
            for (i, k) in FileSign.Base.allCases.enumerated() { let a = CGFloat(i) * 90 - 90; arc(5.75, a + 7, a + 83, 3, b(k)) }
        case .mt3: // two strands, heavy and light
            arc(6.5, 0, 360, 1.75, ink.line); arc(3.5, 0, 360, 1.25, ink.faint); arc(6.5, -80, -20, 1.75, b(.t)); arc(3.5, -80, -20, 1.25, b(.a))
        case .make1: // a read coming down into its place among the others (the export's mirror)
            bar(4.25, 1, 7.5, 3, b(.g)); path([(5.75, 6), (8, 8), (10.25, 6)], 1.75, b(.g))
            bar(0, 9.5, 3.5, 2.25, ink.faint); bar(12.5, 9.5, 3.5, 2.25, ink.faint); bar(0, 13, 16, 2, ink.line)
        case .make2: // the double strand being put together: the partner's last bases still come
            for (i, k) in [FileSign.Base.a, .c, .g, .t].enumerated() {
                let y = 2.25 + CGFloat(i) * 3.85, off: CGFloat = i == 0 ? 2.5 : i == 1 ? 1 : 0
                bar(1, y - 1.1, 6.25, 2.2, ink.line); bar(8 + off, y - 1.1, 6.25 - off * 0.4, 2.2, b(k)) }
        case .make3: // loose reads above become one line below
            bar(0.5, 1.5, 5, 2.25, b(.a)); bar(8.5, 1.5, 7, 2.25, b(.t)); bar(2.5, 5.25, 6.5, 2.25, b(.g)); bar(11, 5.25, 4, 2.25, b(.c))
            path([(5.25, 9.5), (8, 11), (10.75, 9.5)], 1.5, ink.faint); bar(0, 12.75, 16, 2.5, ink.line)
        case .folder1, .folder2: // the kit's folder: its reads inside; or shut, with a base for its tab
            let open = self == .folder1
            let body = CGMutablePath(); body.move(to: CGPoint(x: 1.25, y: 4)); body.addLine(to: CGPoint(x: 1.25, y: 3.75))
            body.addArc(tangent1End: CGPoint(x: 1.25, y: 2), tangent2End: CGPoint(x: 3, y: 2), radius: 1.5); body.addLine(to: CGPoint(x: 5.75, y: 2))
            body.addLine(to: CGPoint(x: 7.5, y: 4)); body.addArc(tangent1End: CGPoint(x: 14.75, y: 4), tangent2End: CGPoint(x: 14.75, y: 6), radius: 1.5)
            body.addArc(tangent1End: CGPoint(x: 14.75, y: 14), tangent2End: CGPoint(x: 8, y: 14), radius: 1.5)
            body.addArc(tangent1End: CGPoint(x: 1.25, y: 14), tangent2End: CGPoint(x: 1.25, y: 8), radius: 1.5); body.closeSubpath()
            c.addPath(body); c.setLineWidth(1.5); c.setStrokeColor(ink.line.cgColor); c.strokePath()
            if open { bar(3.75, 6.35, 5, 2, b(.a)); bar(9.75, 6.35, 2.5, 2, b(.t)); bar(3.75, 9.65, 3, 2, b(.g)); bar(7.75, 9.65, 4.5, 2, b(.c))
            } else { path([(3, 2), (5.75, 2)], 2, b(.c)); path([(3.75, 10.75), (12.25, 10.75)], 1.75, ink.faint) }
        case .folder3: // Finder's window in our letters: two halves, two reads for eyes, the line smiling
            c.addPath(CGPath(roundedRect: CGRect(x: 1.25, y: 1.25, width: 13.5, height: 13.5), cornerWidth: 3.25, cornerHeight: 3.25, transform: nil))
            c.setLineWidth(1.5); c.setStrokeColor(ink.line.cgColor); c.strokePath()
            path([(8.75, 1.5), (7.25, 8.5), (9, 8.5)], 1.25, ink.line)
            bar(4, 4.5, 1.9, 3.25, b(.c)); bar(10.75, 4.5, 1.9, 3.25, b(.t))
            c.setStrokeColor(ink.line.cgColor); c.setLineWidth(1.5); c.move(to: CGPoint(x: 4, y: 10.75)); c.addQuadCurve(to: CGPoint(x: 12, y: 10.75), control: CGPoint(x: 8, y: 13.5)); c.strokePath()
        }
    }
}
