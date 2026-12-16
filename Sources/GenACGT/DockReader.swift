import AppKit
import GenACGTKit
import SwiftUI

/// The Dock icon sequences its ladder while GenACGT works (whatever Active in the title bar shows: a run, a download,
/// the first analysis): the strand flows up, and at the read line near the bottom each new base's partner arrives and
/// lights in its dye's colour, as a sequencer reads by synthesis (Kit `DockReading`). What flows are the kit's own reads
/// where a tool is reading them now (Kit `LiveReads`: the file and the byte it reached, every few seconds, written into the
/// strand just below the window), their first bases as the sequencer read them; while no tool reads any (a download, an
/// index build), short reads of the human mitochondrion, rCRS, from the bundled haplogroup data. The icon comes alive from
/// itself and, when the work ends or pauses, comes to rest on itself (Kit `DockReading.Landing`) before the Dock's own icon
/// takes over. A paused run, and Reduce Motion, show no motion: the pairs lit by the share done.
///
/// The picture is macOS's own rendering of the app icon in the person's icon style (Default, Dark, Clear, Tinted): each
/// pair shown is cut from the row of the icon that draws it, so the letters keep their glass in every style. It asks only
/// `baseActivity` once a second, never `runs.active`'s changes, so no view is drawn again for it.
@MainActor
final class DockReader {
    static let shared = DockReader()

    private weak var model: AppModel?
    private var watch: Timer?
    private var frames: Timer?
    /// The tile shows this view (the flow, or a still picture).
    private var showing = false
    /// When the flow began (its frames count from it), and its landing on the icon once the work ended or paused.
    private var flowStart: Date?
    private var landing: DockReading.Landing?
    /// The flow's own clock: real seconds, each worth `rate` of them, the rate following the CPU's load (eased) and, once
    /// it lands, easing back to 1 (the landing's speed then falls to nothing from where it was, with no jolt).
    private var flowTime: TimeInterval = 0
    private var rate = 1.0
    private var lastTick = Date.now
    private var landingFrom = 1.0
    private var landedSince: Date?
    private let view = DockReadingView()
    /// The reads flowing: rCRS's to begin with (`reference`), the kit's own written in as tools read them.
    private var strand: [Int?] = []
    private var reference: [Int?] = []
    /// The kit's reads where a tool reads them, asked every few seconds off the main thread.
    private let live = LiveReads()
    private var sampling = false
    private var sampled = Date.distantPast
    private static let sampleEvery: TimeInterval = 20, readsPerSample = 12

    /// The Dock shows the reading now (the self-test asks).
    var isReading: Bool { showing && NSApp.dockTile.contentView === view }

    /// The screens are dark or the session is not on screen (locked, another user).
    private var unseen = false
    private var observers: [NSObjectProtocol] = []

    func start(model: AppModel) {
        guard watch == nil else { return }
        self.model = model
        let center = NSWorkspace.shared.notificationCenter
        for (name, value) in [(NSWorkspace.screensDidSleepNotification, true), (NSWorkspace.screensDidWakeNotification, false),
                              (NSWorkspace.sessionDidResignActiveNotification, true), (NSWorkspace.sessionDidBecomeActiveNotification, false)] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.unseen = value }
            })
        }
        watch = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.check() }
        }
    }

    /// The reads shown: short pieces of rCRS from the bundled haplogroup data, else of its first bases.
    static func strand(haplogroupData: URL?) -> [Int?] {
        let fasta = haplogroupData.flatMap { try? String(contentsOf: $0.appending(path: "rCRS.fa"), encoding: .utf8) }
        return DockReading.reads(fasta.map(MTAlignment.sequence(fasta:)) ?? DockReading.fallbackSequence)
    }

    /// Once a second: is there work, and may the picture move.
    private func check() {
        guard let model else { return }
        let activity = model.baseActivity(at: .now)
        // Nobody sees the Dock with the screens dark or the Mac locked: the strand comes to rest and waits (a night's
        // build drew 30 frames a second for hours, the Dock's process about 15% of a core on the M1).
        let moves = activity.map { $0.kind != "Paused" } == true && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            && !unseen
        if flowStart != nil {
            // Flowing: on while the work goes; when it ends or pauses, the strand comes to rest on the icon, and `tick`
            // takes it from there (work that comes back meanwhile starts it again once it stands).
            if !moves, landing == nil {
                landing = DockReading.Landing(stoppingAt: flowTime)
                landingFrom = rate
                landedSince = .now
            }
            if landing == nil { sampleIfDue() }
            return
        }
        guard let activity else { return end() }
        if !showing { begin(model) }
        if moves {
            // Alive from the icon as it is.
            flowStart = .now
            flowTime = 0
            rate = 1
            lastTick = .now
            landing = nil
            model.hardware.dockFlows = true
            frames = Timer.scheduledTimer(withTimeInterval: 1 / DockReading.framesPerSecond, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.tick() }
            }
        } else {
            show(DockReading.still(fraction: activity.fraction))
        }
    }

    private func begin(_ model: AppModel) {
        showing = true
        if reference.isEmpty { reference = Self.strand(haplogroupData: model.tools.haplogroupData) }
        strand = reference
        // Taken again for every piece of work: the person may have changed the icon style since.
        view.prepare(icon: Self.appIcon, size: NSApp.dockTile.size)
        NSApp.dockTile.contentView = view
    }

    private func tick() {
        guard flowStart != nil else { return }
        let now = Date.now
        let dt = min(0.25, now.timeIntervalSince(lastTick))
        lastTick = now
        if let landedSince {
            // Landing: the pace eases back to 1 over the first second, so the stop's slowing starts from the pace it had.
            let u = min(1, now.timeIntervalSince(landedSince))
            rate = landingFrom + (1 - landingFrom) * u * u * (3 - 2 * u)
        } else {
            // Following the load a little at a time: a twentieth of the way a frame, about a second to settle.
            let target = DockReading.tempo(cpuLoad: model?.hardware.history.last?.cpu ?? 0.5)
            rate += (target - rate) * min(1, dt * 1.5)
        }
        flowTime += dt * rate
        let elapsed = flowTime
        show(DockReading.frame(at: elapsed, strand: strand, landing: landing))
        // At rest on the icon: the flow is over; the work ended (the Dock's icon again) or paused (the still picture).
        if let landing, elapsed >= landing.ends {
            model?.hardware.dockFlows = false
            frames?.invalidate()
            frames = nil
            self.flowStart = nil
            self.landing = nil
            landedSince = nil
            check()
        }
    }

    /// Every few seconds while the strand flows: the kit's own reads where a tool reads them now, off the main thread;
    /// none found (no tool reads reads), it flows on with what it has.
    private func sampleIfDue() {
        guard !sampling, Date.now.timeIntervalSince(sampled) >= Self.sampleEvery else { return }
        sampling = true
        sampled = .now
        let live = live, count = Self.readsPerSample
        // Only the kit's own files (Source, its results) and a FASTQ in Temp: never a build's work in Temp (15 December
        // 2026: the bins' FIFO s0005.bam was read here and two builds failed).
        let sessions = [model?.runs.runningSession, model?.selectedSessionID].compactMap { id in model?.sessions.first { $0.id == id } }
        let kit = sessions.flatMap { [$0.folders[.input]?.url, $0.kitResultsFolder].compactMap { $0 } }
        let temp = sessions.first?.tempFolder
        Task.detached(priority: .utility) { [weak self] in
            let reads = LiveReads.place(ToolLog.shared.snapshot().running, kit: kit, temp: temp).map { live.reads(at: $0, count: count) } ?? []
            await self?.take(reads)
        }
    }

    /// The reads written into the strand just below the window, where they show without a visible base changing.
    private func take(_ reads: [LiveReads.Read]) {
        sampling = false
        guard flowStart != nil, landing == nil, !reads.isEmpty, !strand.isEmpty else { return }
        let from = DockReading.unseen(at: flowTime)
        for (offset, base) in DockReading.tape(reads).enumerated() { strand[(from + offset) % strand.count] = base }
    }

    private func show(_ frame: DockReading.Frame) {
        guard view.reading != frame else { return }
        view.reading = frame
        view.needsDisplay = true
        NSApp.dockTile.display()
    }

    /// The work ended: the icon as macOS draws it.
    private func end() {
        guard showing else { return }
        model?.hardware.dockFlows = false
        frames?.invalidate()
        frames = nil
        showing = false
        flowStart = nil
        landing = nil
        // The kit's reads go with the work: the next starts from rCRS's.
        strand = reference
        // Off the main thread: a sample still reading holds the lock a moment.
        let live = live
        Task.detached(priority: .utility) { live.forget() }
        NSApp.dockTile.contentView = nil
        NSApp.dockTile.display()
    }

    /// Pictures of the reading for the snapshots (dock-reading.png, .gif): `icon` `size` points wide at each moment (with
    /// `landing`, coming to rest from its stop on), then Reduce Motion's at half done, each on a transparent bitmap as the
    /// Dock gets it.
    static func pictures(icon: NSImage, size: CGFloat, at moments: [TimeInterval], strand: [Int?],
                         landing: DockReading.Landing? = nil) -> [NSBitmapImageRep] {
        let view = DockReadingView()
        view.prepare(icon: icon, size: NSSize(width: size, height: size))
        view.frame = NSRect(x: 0, y: 0, width: size, height: size)
        let pixels = Int(size * 2)
        let frames = moments.map { DockReading.frame(at: $0, strand: strand, landing: landing) } + [DockReading.still(fraction: 0.5)]
        return frames.compactMap { frame in
            view.reading = frame
            guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4,
                                             hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
            rep.size = view.bounds.size
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            view.draw(view.bounds)
            NSGraphicsContext.restoreGraphicsState()
            return rep
        }
    }

    /// This app's icon as macOS draws it now, in the person's icon style.
    static var appIcon: NSImage { NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath) }
}

/// The Dock tile's picture: the icon, the ladder redrawn where the strand flows (the plate, the pairs, the dyes' light),
/// and Reduce Motion's veils.
final class DockReadingView: NSView {
    var reading = DockReading.still(fraction: nil)
    private var icon: CGImage?
    private var pixels = 0
    /// Each row's pair cut from the icon and lifted off its plate, its left half (the template's base) and its right half
    /// (the partner).
    private var halves: [(left: CGImage, right: CGImage)] = []
    /// Each half's letters and bond as a mask (white where they are, not their pale circle or shadow): the shimmer runs
    /// over them only, as it runs over a word's letters.
    private var letters: [(left: CGImage, right: CGImage)] = []
    /// Where those lie in the icon's pixels (top-left origin), and the ladder's area the flow redraws.
    private var leftRects: [CGRect] = [], rightRects: [CGRect] = []
    private var ladderRect: CGRect = .zero
    /// The plate's colour down the ladder's middle, at `plateStops` (0 its top, 1 its bottom): the ladder is filled with it
    /// under the flowing strand.
    private var plate: [CGColor] = [], plateStops: [CGFloat] = []
    /// The plate at the edges of the icon's four rows' bands, top to bottom: Reduce Motion's veils.
    private var bandPlate: [CGColor] = []
    /// The dyes' colours by base, A C G T: the nucleotides' own, or, in a style that draws the icon in one colour (Clear,
    /// Tinted), that colour, read from the icon's letters.
    private var dyes: [CGColor] = []

    /// The icon drawn once at the tile's pixel size (an icon image renders again each time it is drawn), cut into its
    /// pairs' halves, and its plate's and letters' colours read from it.
    func prepare(icon image: NSImage, size: NSSize) {
        let pixels = Int((max(size.width, size.height) * 2).rounded())
        guard pixels > 0, let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
                                                     samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                                     bytesPerRow: 0, bitsPerPixel: 0) else { return }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image.draw(in: NSRect(x: 0, y: 0, width: pixels, height: pixels))
        NSGraphicsContext.restoreGraphicsState()
        guard let icon = rep.cgImage else { return }
        let g = DockReading.Geometry.self
        func px(_ x: Double, _ y: Double) -> CGPoint {
            let at = g.inImage(x, y, size: Double(pixels))
            return CGPoint(x: at.x.rounded(), y: at.y.rounded())
        }
        func rect(_ left: Double, _ top: Double, _ right: Double, _ bottom: Double) -> CGRect {
            let a = px(left, top), b = px(right, bottom)
            return CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y)
        }
        // The plate down the middle, where nothing is drawn: above the pairs, at the rows' bands' edges, below the pairs.
        let edges = [g.ladder.top] + g.rows.indices.map { g.band($0).top } + [g.window.bottom, g.ladder.bottom]
        let samples = edges.map { y in
            let at = px(g.middle, y)
            return Self.average(rep, x: Int(at.x), y: Int(at.y))
        }
        // A pair cut from its row carries that row's plate, a shade off another row's (the glass is lighter at the top):
        // each piece keeps only what differs from the plate, and is drawn over the plate where it goes.
        func plateAt(pixelY: Double) -> NSColor {
            let canvasY = (pixelY - Double(pixels) * (1 - g.body) / 2) / (Double(pixels) * g.body / g.canvas)
            guard let upper = edges.firstIndex(where: { $0 >= canvasY }), upper > 0 else {
                return canvasY < edges[0] ? samples[0] : samples[samples.count - 1]
            }
            let fraction = (canvasY - edges[upper - 1]) / (edges[upper] - edges[upper - 1])
            return samples[upper - 1].blended(withFraction: fraction, of: samples[upper]) ?? samples[upper]
        }
        func piece(_ area: CGRect) -> (image: CGImage, letters: CGImage)? {
            icon.cropping(to: area).flatMap { Self.lifted($0, top: area.minY, plate: plateAt) }
        }
        var lefts: [CGRect] = [], rights: [CGRect] = [], cut: [(left: CGImage, right: CGImage)] = [], masks: [(left: CGImage, right: CGImage)] = []
        for row in g.rows.indices {
            let band = g.band(row)
            let left = rect(g.left, band.top, g.middle, band.bottom), right = rect(g.middle, band.top, g.right, band.bottom)
            guard let leftPiece = piece(left), let rightPiece = piece(right) else { return }
            lefts.append(left)
            rights.append(right)
            cut.append((leftPiece.image, rightPiece.image))
            masks.append((leftPiece.letters, rightPiece.letters))
        }
        self.icon = icon
        self.pixels = pixels
        (leftRects, rightRects, halves, letters) = (lefts, rights, cut, masks)
        ladderRect = rect(g.ladder.left, g.ladder.top, g.ladder.right, g.ladder.bottom)
        plate = samples.map { $0.withAlphaComponent(1).cgColor }
        plateStops = edges.map { CGFloat(($0 - g.ladder.top) / (g.ladder.bottom - g.ladder.top)) }
        bandPlate = Array(plate[1..<(plate.count - 1)])
        // The T at the top right is red in a style that colours the icon; else its colour is the style's one colour.
        let t = px(g.rightBase, g.rows[0] + 42)
        let letter = Self.average(rep, x: Int(t.x), y: Int(t.y))
        let coloured = letter.saturationComponent > 0.45 && (letter.hueComponent < 0.06 || letter.hueComponent > 0.94)
        let nucleotides: [NSColor] = [.systemGreen, .systemBlue, .systemOrange, .systemRed]
        dyes = nucleotides.map { (coloured ? $0 : letter.withAlphaComponent(1)).usingColorSpace(.sRGB)?.cgColor ?? letter.cgColor }
        needsDisplay = true
    }

    /// A 5 × 5 patch's colour and opacity.
    private static func average(_ rep: NSBitmapImageRep, x: Int, y: Int) -> NSColor {
        var sum = [CGFloat](repeating: 0, count: 4), count: CGFloat = 0
        for dy in -2...2 {
            for dx in -2...2 {
                guard let colour = rep.colorAt(x: x + dx, y: y + dy)?.usingColorSpace(.sRGB) else { continue }
                sum[0] += colour.redComponent
                sum[1] += colour.greenComponent
                sum[2] += colour.blueComponent
                sum[3] += colour.alphaComponent
                count += 1
            }
        }
        guard count > 0 else { return .windowBackgroundColor }
        return NSColor(srgbRed: sum[0] / count, green: sum[1] / count, blue: sum[2] / count, alpha: sum[3] / count)
    }

    /// A half pair without its plate: each pixel kept by how far it is from the plate behind it (the plate itself goes,
    /// the letters, circles, bonds, and their shadows stay; their soft edges fade). With it the letters' mask: what stands
    /// far from the plate (the letters and the bond; a circle is its colour at 18%, a shadow grey, both near the plate in
    /// every icon style), white there, black elsewhere.
    private static func lifted(_ image: CGImage, top: CGFloat, plate: (Double) -> NSColor) -> (image: CGImage, letters: CGImage)? {
        let width = image.width, height = image.height
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let data = context.data,
              let maskContext = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue),
              let maskData = maskContext.data else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let bytes = data.bindMemory(to: UInt8.self, capacity: width * height * 4)
        let mask = maskData.bindMemory(to: UInt8.self, capacity: width * height)
        for y in 0..<height {
            // The context's rows run top to bottom in memory.
            guard let behind = plate(Double(top) + Double(y) + 0.5).usingColorSpace(.sRGB) else { continue }
            let p = [behind.redComponent, behind.greenComponent, behind.blueComponent, behind.alphaComponent].map(Double.init)
            for x in 0..<width {
                let i = (y * width + x) * 4
                let alpha = Double(bytes[i + 3]) / 255
                var distance = abs(alpha - p[3])
                if alpha > 0 {
                    for c in 0..<3 { distance = max(distance, abs(Double(bytes[i + c]) / 255 / alpha - p[c])) }
                }
                let letter = min(1, max(0, (distance - 0.3) / 0.25))
                mask[y * width + x] = UInt8((255 * letter * letter * (3 - 2 * letter)).rounded())
                let keep = min(1, max(0, (distance - 0.03) / 0.07))
                guard keep < 1 else { continue }
                for c in 0..<4 { bytes[i + c] = UInt8((Double(bytes[i + c]) * keep).rounded()) }
            }
        }
        guard let lifted = context.makeImage(), let letters = maskContext.makeImage() else { return nil }
        return (lifted, letters)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let icon, pixels > 0, halves.count == DockReading.Geometry.rows.count,
              let context = NSGraphicsContext.current?.cgContext else { return }
        context.draw(icon, in: bounds)
        let g = DockReading.Geometry.self
        let k = bounds.width / CGFloat(pixels)
        // The icon's pixels (y down) to the view's points (y up), and canvas points the same way.
        func inView(_ rect: CGRect) -> CGRect {
            CGRect(x: bounds.minX + rect.minX * k, y: bounds.maxY - rect.maxY * k, width: rect.width * k, height: rect.height * k)
        }
        let unit = bounds.width * g.body / g.canvas, margin = bounds.width * (1 - g.body) / 2
        func point(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: bounds.minX + margin + x * unit, y: bounds.maxY - margin - y * unit) }
        // A piece moved at its own size from `from` (where it lies in the icon) to `to`.
        func placed(_ rect: CGRect, from: CGPoint, to: CGPoint) -> CGRect { rect.offsetBy(dx: to.x - from.x, dy: to.y - from.y) }
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        context.saveGState()
        // Only where the icon is: its corners and Clear's glass keep their own alpha.
        context.setBlendMode(.sourceAtop)
        if reading.flows {
            let area = inView(ladderRect)
            context.saveGState()
            context.clip(to: area)
            // The ladder emptied to its plate, then the strand drawn where it is now, and its light.
            if let gradient = CGGradient(colorsSpace: space, colors: plate as CFArray, locations: plateStops) {
                context.drawLinearGradient(gradient, start: CGPoint(x: area.midX, y: area.maxY), end: CGPoint(x: area.midX, y: area.minY), options: [])
            }
            for rung in reading.rungs {
                let from = point(g.middle, g.rows[rung.base]), to = point(g.middle, rung.y)
                let left = placed(inView(leftRects[rung.base]), from: from, to: to)
                let right = placed(inView(rightRects[rung.base]), from: from, to: to)
                context.setAlpha(rung.opacity)
                context.draw(halves[rung.base].left, in: left)
                if rung.paired > 0 {
                    context.setAlpha(rung.opacity * rung.paired)
                    context.draw(halves[rung.base].right, in: right)
                }
                guard rung.shine > 0.01 else { continue }
                // A band of light leaning as it runs from the left base to its partner, over their letters and bond only,
                // as a shimmer runs along a word.
                let band = g.radius * 0.9 * unit, lean = band * 0.35
                let x = left.minX - band + (right.maxX - left.minX + 2 * band) * rung.sweep
                let light = NSColor.white.cgColor
                let colours = [light.copy(alpha: 0) ?? light, light.copy(alpha: 0.8 * rung.shine) ?? light, light.copy(alpha: 0) ?? light] as CFArray
                guard let gradient = CGGradient(colorsSpace: space, colors: colours, locations: [0, 0.5, 1]) else { continue }
                for (rect, mask, alpha) in [(left, letters[rung.base].left, rung.opacity), (right, letters[rung.base].right, rung.opacity * rung.paired)]
                where alpha > 0 && rect.minX < x + band && rect.maxX > x - band {
                    context.saveGState()
                    context.clip(to: rect, mask: mask)
                    context.setAlpha(alpha)
                    context.drawLinearGradient(gradient, start: CGPoint(x: x - band, y: to.y + lean), end: CGPoint(x: x + band, y: to.y - lean), options: [])
                    context.restoreGState()
                }
            }
            context.setAlpha(1)
            for rung in reading.rungs where rung.glow > 0.01 {
                // The partner's dye: a light of its colour round it, as the sequencer's camera sees it, dying as it rises.
                let dye = dyes[DockReading.partner(rung.base)]
                let centre = point(g.rightBase, rung.y)
                let strength = 0.8 * rung.glow * rung.opacity
                let colours = [dye.copy(alpha: strength) ?? dye, dye.copy(alpha: strength * 0.35) ?? dye, dye.copy(alpha: 0) ?? dye] as CFArray
                if let light = CGGradient(colorsSpace: space, colors: colours, locations: [0, 0.45, 1]) {
                    context.drawRadialGradient(light, startCenter: centre, startRadius: 0, endCenter: centre,
                                               endRadius: g.radius * 1.6 * unit, options: [])
                }
            }
            context.restoreGState()
        }
        // Reduce Motion: the rows not read yet veiled in the plate's colour.
        for (index, veil) in reading.veils.enumerated() where veil > 0 && index + 1 < bandPlate.count {
            let rect = inView(leftRects[index].union(rightRects[index]))
            let alpha = veil * DockReading.veilStrength
            let colours = [bandPlate[index], bandPlate[index + 1]].map { $0.copy(alpha: alpha) ?? $0 } as CFArray
            guard let gradient = CGGradient(colorsSpace: space, colors: colours, locations: [0, 1]) else { continue }
            context.saveGState()
            context.clip(to: rect)
            context.drawLinearGradient(gradient, start: CGPoint(x: rect.midX, y: rect.maxY), end: CGPoint(x: rect.midX, y: rect.minY), options: [])
            context.restoreGState()
        }
        context.restoreGState()
    }
}
