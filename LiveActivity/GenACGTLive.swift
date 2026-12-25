// GenACGT's widget extension: what Active shows, as a Live Activity in the menu bar (macOS 27.3 and later).
// Not a SwiftPM target: build.sh compiles it with swiftc for macOS 27.3, with Sources/GenACGT/LiveActivity/WorkAttributes.swift,
// into GenACGT.app/Contents/PlugIns/GenACGTLive.appex.
import ActivityKit
import AppKit
import SwiftUI
import WidgetKit

#if !LIVE_PREVIEW
@main
#endif
struct GenACGTLive: WidgetBundle {
    var body: some Widget {
        WorkWidget()
    }
}

struct WorkWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: WorkAttributes.self) { context in
            // The widest macOS gives an expanded activity (408 pt, 20 December 2026: the person asked for it larger).
            WorkView(state: context.shownState, started: context.attributes.started)
                .padding(.horizontal, 16).frame(minWidth: 360, idealWidth: 408, maxWidth: 408)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.bottom) { WorkView(state: context.shownState, started: context.attributes.started) }
            } compactLeading: {
                // Nothing here (21 December 2026, the person's screenshot: two ladders side by side): the pill's trailing side
                // holds the icon, what it makes, and the time.
                EmptyView()
            } compactTrailing: {
                // Text(timerInterval:) with fixedSize drew nothing in the menu bar's pill (19 December 2026: an empty black
                // pill since 16 December); a date's .timer style draws, in a width of its own so the pill stays small.
                // GenACGT's small icon, then the time left (20 December 2026, the person's wish: the icon with room round it,
                // not the build's number); the time in the build's colour.
                // 21 December 2026, the person: the icon (what it is about), then what it makes ("38", "T2T"; else the step
                // it is at: "align", "export"), then the time left. This brings back the build's number of before the 20th.
                // 22 December 2026, the person: the strand over the pill's whole height, as in the card, in five rows, its
                // light weaker, so the letters keep their colours.
                HStack(spacing: 6) {
                    // macOS draws the pill's content at 0.8 of its size (measured 22 December 2026): rows of 5 are whole pixels.
                    FlowingStrand(flow: context.shownState.flow ?? 0, flowing: context.shownState.flowing ?? true, rows: 5, width: 15, height: 25, shine: 0.35).padding(.leading, 3)
                    let found = news(context.shownState)
                    if let found {
                        LineageMark(name: found.name, side: 15)
                    } else if let what = context.shownState.short {
                        // Filled with its colour, the time beside it white (22 December 2026, the person's choice C: "38"
                        // and "38:58" in one colour ran together). Only here: elsewhere a build is its number alone.
                        Text(what).font(.system(size: 11, weight: .heavy, design: .rounded)).lineLimit(1).fixedSize()
                            .foregroundStyle(.black).padding(.horizontal, 4).padding(.vertical, 1)
                            .background(buildColor(context.shownState.build) ?? Color(white: 0.72), in: .rect(cornerRadius: 4))
                    }
                    if let found {
                        // An answer is the news itself: it comes out in the pill too, beside its line's mark.
                        AnswerText(answer: found, flow: context.shownState.flow ?? 0, size: 13, room: nil)
                    } else {
                        CompactTime(state: context.shownState, started: context.attributes.started).padding(.leading, 2)
                    }
                }
                .padding(.horizontal, 2)
            } minimal: {
                Badge(state: context.shownState, started: context.attributes.started)
            }
        }
    }
}

/// The haplogroup this work has just found (the Y's first): never one known before it (22 December 2026, the person: the
/// mtDNA was read again, and at the end the pill showed the Y's).
private func news(_ state: WorkAttributes.ContentState) -> WorkAttributes.Answer? {
    state.outcome == .done ? state.answers?.first { $0.asked && $0.value != nil } : nil
}

/// A Live Activity whose app stopped sending (quit, killed, crashed): stale two minutes after its last update, it shows as
/// stopped instead of a clock running on for work no one does (21 December 2026, the person: "LA still active, but no app").
extension ActivityViewContext where Attributes == WorkAttributes {
    var shownState: WorkAttributes.ContentState {
        guard isStale, state.outcome == .running || state.outcome == .paused else { return state }
        var stopped = state
        stopped.outcome = .stopped
        stopped.ends = nil
        return stopped
    }
}

/// A build's colour, as GenACGT's `Palette.build`: T2T red (T), GRCh38 orange (G), GRCh37 blue (C), hg19 pale blue.
private func buildColor(_ raw: String?) -> Color? {
    switch raw {
    case "t2t": .red
    case "grch38": .orange
    case "grch37": .blue
    case "hg19": .cyan
    case "ncbi36": .gray
    default: nil
    }
}

/// The menu bar's mark: GenACGT's ladder while it works, a symbol for how it ended.
private struct Badge: View {
    let state: WorkAttributes.ContentState
    let started: Date
    var body: some View {
        switch state.outcome {
        case .running: FlowingStrand(flow: state.flow ?? 0, flowing: state.flowing ?? true, rows: 5, width: 15, height: 25, shine: 0.35)
        case .paused: Image(systemName: "pause.circle.fill")
        case .done: Image(systemName: "checkmark.circle.fill")
        case .failed: Image(systemName: "exclamationmark.octagon.fill").foregroundStyle(.red)
        case .stopped: Image(systemName: "stop.circle.fill").foregroundStyle(.yellow)
        }
    }
}

/// The Dock's flowing strand (22 December 2026, the person: "the main thing I want is the animation as in the Dock"). A Live
/// Activity runs no clock of its own: macOS draws an archive of each update and animates only between two of them. So the app
/// sends, once a second, how many bases have flowed (`ContentState.flow`, its pace the Mac's load, as the Dock's), and macOS
/// moves every pair up from where it stood to where it is: each pair keeps its number for its life. A new base comes in
/// alone at the bottom, its partner joins it as it rises, and in the middle a light runs across the pair, as in the Dock.
private struct FlowingStrand: View {
    let flow: Double
    /// Whether it flows: at rest the light goes out.
    var flowing = true
    var rows = 4
    let width: CGFloat
    let height: CGFloat
    /// How many rows the letters fade over at the top and the bottom, so none is ever cut (the person, 22 December 2026): in
    /// the pill while it flows (at rest its letters stand whole), in the card always (it runs from edge to edge).
    var fade = 1.0
    var fadesAtRest = false
    /// How white the light in the middle is; so few letters as the pill's would lose their colours in a strong one.
    var shine = 0.85
    /// Whether it gives its light to the card's bar (`Handover`).
    var gives = false
    private var moves: Bool { flowing && flow != 0 }
    /// Twice the time between updates, gathering speed and slowing down: macOS adds the glides that overlap (measured
    /// 22 December 2026), and two of these a second apart add up to one even speed (within 5%), so an update that comes late
    /// only bends the speed, and the strand starts and comes to rest softly. A linear second is even too, but stops at each
    /// late update; and no glide lasts longer than 2 s: macOS cuts it there.
    static let glide = Animation.timingCurve(0.48, 0, 0.52, 1, duration: 2)
    /// The icon's own four bases, then rCRS's first bases (the Dock's strand) as they come in.
    private static let strand = Array("ACGT") + rCRS

    var body: some View {
        let row = height / CGFloat(rows)
        // More above and below, for the fastest pace (`LiveGroup.fastest`, 10 a second): the strand seen is up to a second and
        // a half behind the place sent, and a pair that comes in stands at its place at once, so it comes in out of sight.
        let first = Int(flow.rounded(.down)) - 18
        ZStack(alignment: .top) {
            ForEach(first..<(first + rows + 27), id: \.self) { index in
                let place = Double(index) - flow
                let base = Self.strand[((index % Self.strand.count) + Self.strand.count) % Self.strand.count]
                HStack(spacing: 0) {
                    letter(base, row)
                    letter(partner(base), row)
                }
                .frame(width: width, height: row)
                .offset(y: place * row)
                .transition(.identity)
            }
        }
        .frame(width: width, height: height, alignment: .top)
        .overlay(alignment: .top) { if gives { giving(row, from: first).opacity(moves ? 1 : 0) } }
        .clipped()
        .mask { partners }
        .mask { edges(row) }
        .overlay { light(row).opacity(moves ? 1 : 0).blendMode(.sourceAtop) }
        .compositingGroup()
        .animation(Self.glide, value: flow)
    }

    /// The pairs that give their light away: white from the bottom up to the bar's level, their own colours above it.
    private func giving(_ row: CGFloat, from first: Int) -> some View {
        ZStack(alignment: .top) {
            ForEach((first..<(first + rows + 27)).filter { $0 % Handover.every == 0 }, id: \.self) { index in
                let base = Self.strand[((index % Self.strand.count) + Self.strand.count) % Self.strand.count]
                HStack(spacing: 0) {
                    letter(base, row, .white)
                    letter(partner(base), row, .white)
                }
                .frame(width: width, height: row)
                .offset(y: (Double(index) - flow) * row)
                .transition(.identity)
            }
        }
        .frame(width: width, height: height, alignment: .top)
        .mask {
            VStack(spacing: 0) {
                Color.clear.frame(height: row * (Handover.level - 1))
                LinearGradient(colors: [.black.opacity(0), .black], startPoint: .top, endPoint: .bottom).frame(height: row * 1.5)
                Rectangle()
            }
        }
    }

    private func letter(_ base: Character, _ row: CGFloat, _ color: Color? = nil) -> some View {
        Text(String(base)).font(.system(size: row * 1.1, weight: .heavy, design: .rounded)).fixedSize()
            .foregroundStyle(color ?? baseColor(base)).frame(width: width / 2, height: row)
    }

    /// The window's edges, as the Dock's: a letter goes out before it reaches them.
    private func edges(_ row: CGFloat) -> some View {
        VStack(spacing: 0) {
            LinearGradient(colors: [.black.opacity(0), .black], startPoint: .top, endPoint: .bottom).frame(height: moves || fadesAtRest ? row * fade : 0)
            Rectangle()
            LinearGradient(colors: [.black, .black.opacity(0)], startPoint: .top, endPoint: .bottom).frame(height: moves || fadesAtRest ? row * fade : 0)
        }
    }

    /// The partners' place: they fade in over the last row by where they are. (By an opacity of their own they came in over the
    /// whole 2 s glide, most of the pill's height.)
    private var partners: some View {
        HStack(spacing: 0) {
            Rectangle()
            VStack(spacing: 0) {
                Rectangle()
                LinearGradient(colors: [.black, .black.opacity(0)], startPoint: .top, endPoint: .bottom)
                    .frame(height: moves ? height / CGFloat(rows) * 0.8 : 0)
                Color.clear.frame(height: moves ? height / CGFloat(rows) * 0.2 : 0)
            }
        }
    }

    /// The Dock's shimmer ("as a shimmer runs along a word"), without a clock: a slanted band of light stands across the
    /// middle, seen on the letters only, and a pair rising through it is lit from its left base to its partner.
    private func light(_ row: CGFloat) -> some View {
        let rise = row * CGFloat(rows) * 0.42
        let slant = (width * width + rise * rise).squareRoot()
        let across = CGSize(width: rise / slant, height: width / slant)
        let half = width * 0.42 * across.width
        return LinearGradient(colors: [.white.opacity(0), .white.opacity(shine), .white.opacity(0)],
                              startPoint: .init(x: 0.5 - across.width * half / width, y: 0.5 - across.height * half / height),
                              endPoint: .init(x: 0.5 + across.width * half / width, y: 0.5 + across.height * half / height))
    }
}

/// How the strand gives its letters to the bar beside it (23 December 2026, the person: "when the ladder lights up, the
/// progress lights up at that moment, as if the ladder hands its letters over"). One light, one way: a pair comes up white, at the
/// bar's level its light leaves it to the right and runs over what is done, up to where the work is. Both places come from
/// the one number that flows, so they never part, and the pace is the Mac's load.
private enum Handover {
    /// Every so many pairs one gives its light: the lights on the bar are then a bar's length apart.
    static let every = 16
    /// The bar's middle in rows of the card's strand, and the light's way to the right for each base that flows.
    static let level = 6.7, step = 20.0
    /// From the strand's middle to the bar's start: half the strand and the room between them.
    static let apart = 29.0
    /// The middle of the light that the pair `index` gave, from the bar's start.
    static func place(of index: Int, flow: Double) -> Double { (flow - Double(index) - 0.5 + level) * step - apart }
}

/// The pill's right end (20 December 2026: "94% 1:23" did not fit and showed "9… 1:…"): one thing only, the time left
/// while it is known, else the share done, else how long it has gone; at the end how it ended.
private struct CompactTime: View {
    let state: WorkAttributes.ContentState
    var started: Date? = nil
    var body: some View {
        Group {
            switch state.outcome {
            case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(buildColor(state.build) ?? .white)
            case .failed: Image(systemName: "exclamationmark.octagon.fill").foregroundStyle(.red)
            case .stopped: Image(systemName: "stop.circle.fill").foregroundStyle(.yellow)
            case .paused: Image(systemName: "pause.circle.fill")
            case .running:
                if let ends = shownEnds(state, started: started ?? .now) {
                    timer(ends, width: ends.timeIntervalSinceNow)
                } else if let started {
                    // No time left and no share known: how long it has gone (21 December 2026: an hourglass said nothing).
                    timer(started, width: 20 - started.timeIntervalSinceNow)
                } else {
                    Image(systemName: "hourglass")
                }
            }
        }
        .monospacedDigit()
        .foregroundStyle(.white)
    }

    /// A timer wants the room of its longest text (with less it shows "0:…"), which left a hole beside the word: it takes the
    /// width of its digits now (`width`: the longest time it will show before the next update), its empty room under the word.
    private func timer(_ date: Date, width: TimeInterval) -> some View {
        let longest = width < 600 ? "0:00" : width < 3600 ? "00:00" : width < 36000 ? "0:00:00" : "00:00:00"
        let digits = (longest as NSString).size(withAttributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: Self.size, weight: .regular)]).width
        return Text(date, style: .timer).font(.system(size: Self.size)).multilineTextAlignment(.trailing).lineLimit(1)
            .frame(width: digits + 40, alignment: .trailing).padding(.leading, -40)
    }
    private static let size: CGFloat = 14
}

/// The time left, never a share (22 December 2026, the person); not known yet: how long it has gone.
private struct TimeLeft: View {
    let state: WorkAttributes.ContentState
    let started: Date
    var body: some View {
        Group {
            if state.outcome == .paused { Text("Paused") }
            else if let ends = shownEnds(state, started: started) { Text(ends, style: .timer) }
            else { Text(started, style: .timer) }
        }
        .monospacedDigit().lineLimit(1).multilineTextAlignment(.trailing)
    }
}

/// The time it should end: the app's own estimate, else one from the share done since the activity began (22 December 2026,
/// the person: the card showed "84%" where the time left stands; the time left is what the card is for).
private func shownEnds(_ state: WorkAttributes.ContentState, started: Date) -> Date? {
    if let ends = state.ends, ends > .now { return ends }
    guard let f = state.fraction, f.isFinite, f >= 0.03, f < 1 else { return nil }
    let elapsed = Date.now.timeIntervalSince(started)
    guard elapsed > 5 else { return nil }
    let left = elapsed * (1 - f) / f
    return Date(timeIntervalSinceReferenceDate: ((Date.now + left).timeIntervalSinceReferenceDate / 5).rounded() * 5)
}

/// The open card, after the person's reference (Desktop/liveactivite.jpg, 22 December 2026, its train card): the flowing strand
/// at the left, as tall as the card; beside it what it makes and for whom with the time left at the right end, one solid bar
/// cut into the steps' sections, and under the middle of each its word. One left edge, one right edge.
struct WorkView: View {
    let state: WorkAttributes.ContentState
    let started: Date
    /// One pair of the strand is this high, and a card is a whole number of them.
    private static let row: CGFloat = 10.5
    private var works: Bool { state.outcome == .running || state.outcome == .paused }
    /// What it looks for (the haplogroups), when that is all there is to show: with the statistics' bar the answers stand under it.
    private var answers: [WorkAttributes.Answer]? {
        guard let answers = state.answers, !answers.isEmpty, state.outcome == .done || works && state.trackFraction == nil && state.fraction == nil else { return nil }
        return state.outcome == .done && !answers.contains { $0.value != nil } ? nil : answers
    }

    var body: some View {
        // A colour is a build's alone: blue is GRCh37, so work with no build is grey, never the Mac's blue.
        let color = buildColor(state.build) ?? Color(white: 0.72)
        let rows = works && answers == nil ? 11 : answers != nil ? 9 : 8
        // The strand runs over the card's whole height, with no margin, and fades at its edges (the person's choice of five
        // mock-ups, 22 December 2026): at work, and at rest when the work is over.
        HStack(alignment: .center, spacing: 16) {
            FlowingStrand(flow: state.flow ?? 0, flowing: works && state.flowing ?? true, rows: rows, width: 27, height: Self.row * CGFloat(rows), fade: 2, fadesAtRest: true,
                          shine: works && answers == nil ? 0.45 : 0.85, gives: works && answers == nil)
            if let answers { found(answers, color) } else if works { work(color) } else { ended(color) }
        }
        .frame(height: Self.row * CGFloat(rows))
    }

    private func work(_ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            head(color)
            TrackBar(stops: state.stops ?? [], shares: state.stopShares, at: state.stopIndex ?? 0,
                     fraction: state.trackFraction ?? state.fraction, color: color,
                     flow: state.flow ?? 0, flowing: works && state.flowing ?? true)
            if let answers = state.answers, !answers.isEmpty {
                // The first analysis: the bar is the statistics', and beside them what is read at the same time.
                HStack(spacing: 6) {
                    Text(state.step ?? String(localized: "statistics")).lineLimit(1)
                    Spacer(minLength: 8)
                    ForEach(answers, id: \.name) { answer in
                        // Each its own place here too, as wide as 11 letters.
                        HStack(spacing: 4) {
                            LineageMark(name: answer.name, side: 12)
                            AnswerText(answer: answer, flow: state.flow ?? 0, flowing: state.flowing ?? true, size: 14, room: 11)
                        }
                        .frame(width: 112, alignment: .leading)
                    }
                }
                .font(.liveSmall).foregroundStyle(.secondary).frame(height: 18)
            } else if (state.stops?.count ?? 0) < 2 {
                HStack(spacing: 8) {
                    Text(state.from ?? state.step ?? " ").lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 8)
                    if let to = state.to { Text(to).lineLimit(1).truncationMode(.middle) }
                }
                .font(.liveSmall).foregroundStyle(.secondary)
            }
        }
    }

    /// The haplogroups, read or found: the card's width is shared out between them from the start, and each answer comes out in
    /// its own part, close to its mark, so nothing moves aside when one is found (the person, 23 December 2026: "the space has
    /// to be divided into two groups beforehand").
    private func found(_ answers: [WorkAttributes.Answer], _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if works { head(color) } else { names(color) }
            HStack(spacing: 8) {
                ForEach(answers, id: \.name) { answer in
                    HStack(spacing: 5) {
                        LineageMark(name: answer.name, side: 17)
                        AnswerText(answer: answer, flow: state.flow ?? 0, flowing: state.flowing ?? true, size: 20, room: answers.count > 1 ? 11 : 22)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .frame(height: 26)
        }
    }

    /// How it ended, when there is no answer to show.
    private func ended(_ color: Color) -> some View {
        HStack(spacing: 8) {
            names(color)
            Spacer(minLength: 8)
            switch state.outcome {
            case .failed: Image(systemName: "exclamationmark.octagon.fill").font(.liveTime).foregroundStyle(.red)
            case .stopped: Image(systemName: "stop.circle.fill").font(.liveTime).foregroundStyle(.yellow)
            default:
                if let branch = state.message { Text(branch).font(.liveTime).foregroundStyle(color).lineLimit(1).minimumScaleFactor(0.5) }
                else { Image(systemName: "checkmark.circle.fill").font(.liveTime).foregroundStyle(color) }
            }
        }
    }

    /// The kit alone stands on the time's own line (23 December 2026, the person: it hung above it); two lines stand beside it.
    private func head(_ color: Color) -> some View {
        HStack(alignment: answers != nil && state.kit != nil ? .firstTextBaseline : .center, spacing: 8) {
            names(color)
            Spacer(minLength: 8)
            TimeLeft(state: state, started: started).font(.liveTime).foregroundStyle(color)
                .frame(width: timeWidth(state, started: started), alignment: .trailing)
        }
    }

    /// What it makes, and under it the kit (or a download's rate); at the end how it ended.
    @ViewBuilder
    private func names(_ color: Color) -> some View {
        if answers != nil, let kit = state.kit {
            // The Y's and mtDNA's own marks say what is read (23 December 2026, the person: "our new icons instead of the words").
            Text(kit).font(.liveWords.weight(.semibold)).foregroundStyle(color).lineLimit(1).truncationMode(.middle)
                .accessibilityLabel("\(state.title), \(kit)")
        } else {
            VStack(alignment: .leading, spacing: 2) {
                Text(state.title).font(.liveWords.weight(.semibold)).foregroundStyle(color).lineLimit(1)
                if let under { Text(under).font(.liveSmall).foregroundStyle(.secondary).lineLimit(2).truncationMode(.middle) }
            }
        }
    }

    private var under: String? {
        switch state.outcome {
        case .running, .paused: state.rate ?? state.kit
        case .done: state.kit ?? (state.message == nil && answers == nil ? String(localized: "Done") : nil)
        case .failed: state.message ?? String(localized: "Failed")
        case .stopped: state.message ?? String(localized: "Stopped")
        }
    }
}

/// One of GenACGT's marks on the card, which is dark in light mode too.
private struct CardMark: View {
    let mark: Mark
    let side: CGFloat

    var body: some View { SignView(sign: .mark(mark), side: side).environment(\.colorScheme, .dark) }
}

/// The Y's or the mitochondrion's mark in the place of its word.
private struct LineageMark: View {
    let name: String
    let side: CGFloat

    var body: some View { CardMark(mark: name == "Y" ? .y : .mt, side: side).accessibilityHidden(false).accessibilityLabel(name) }
}

/// A haplogroup's place (22 December 2026, the person: "why does the haplogroup look so dull, think of how it appears"; the
/// 23rd: "one character at a time", "the whole zone rolls", "as near as possible to how haplogroups are written"). One movement
/// with one meaning: while it is read, a ribbon of such names rolls up through the whole place, as the strand beside it flows,
/// written as an answer is, only dim; found, the answer's letters rise into their places one after another from the left and
/// the ribbon ends where they stand. After the last one a light runs along the name and back, as along a word in Claude Code's
/// terminal. What stands still is the answer, and nothing stands still before it. (Bases gliding
/// sideways and drums turning were two movements at odds, confetti one more: gone the same day.) macOS animates between two
/// updates only, for 2 s at most, so everything here has its place by a number, and some letters land within one update,
/// each with its own delay (`Answer.lands`).
private struct AnswerText: View {
    let answer: WorkAttributes.Answer
    let flow: Double
    /// At rest nothing may stand in the place that reads as an answer: three dots do.
    var flowing = true
    let size: CGFloat
    /// How many letters the place holds at the full size, a longer name being smaller; nil in the pill: as wide as its name.
    let room: Int?
    private var row: CGFloat { size * 1.3 }
    private var value: [Character] { Array(answer.value ?? "") }
    private var fit: CGFloat { room.map { size * min(1, CGFloat($0) / CGFloat(max($0, value.count))) } ?? size }
    private var rolls: Bool { answer.value == nil ? flowing : answer.asked && answer.out <= answer.last }

    var body: some View {
        Group {
            if room == nil { written(answer.value ?? "", fit).hidden() } else { Color.clear.frame(maxWidth: .infinity) }
        }
        .frame(height: row)
        .overlay(alignment: .leading) { if rolls { ribbon.transition(.identity) } }
        .overlay(alignment: .leading) {
            if answer.value != nil { word.transition(.identity) }
            else if !rolls { written("…", size).opacity(0.5).transition(.identity) }
        }
    }

    /// Colour is for bases only (the person, 22 December 2026): the name's own A, C, G and T wear theirs.
    private func written(_ name: String, _ size: CGFloat) -> some View {
        let text = name.reduce(into: AttributedString()) { text, letter in
            var one = AttributedString(String(letter)); one.foregroundColor = isBase(letter) ? baseColor(letter) : .white; text += one
        }
        return Text(text).font(.system(size: size, weight: .semibold, design: .rounded)).lineLimit(1).fixedSize()
    }

    private var ribbon: some View {
        // Three bases of the strand a second are half a name. Enough names above and below for the fastest pace, or one would
        // come in or go out in sight (`FlowingStrand` says why).
        let at = flow / 6, first = Int(at.rounded(.down)) - 4
        let stand = min(value.count, answer.out * answer.atOnce)
        return ZStack(alignment: .leading) {
            ForEach(first..<(first + 11), id: \.self) { i in
                written(Self.name(i, isY: answer.name == "Y"), size).offset(y: CGFloat(Double(i) - at) * row).transition(.identity)
            }
        }
        .animation(FlowingStrand.glide, value: flow)
        .frame(maxWidth: .infinity, alignment: .leading).frame(height: row)
        // A name goes out before the place's edges, never cut.
        .mask { LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.2), .init(color: .black, location: 0.8), .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom) }
        .mask {
            HStack(spacing: 0) {
                written(String(value.prefix(stand)), fit).hidden()
                Rectangle()
                LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing).frame(width: size * 0.6)
            }
            .animation(.linear(duration: 0.9), value: stand)
        }
        .opacity(answer.value != nil && answer.out >= answer.last ? 0 : 0.5)
        .animation(.easeOut(duration: 0.4).delay(0.5), value: answer.out >= answer.last)
        .accessibilityHidden(true)
    }

    private var word: some View {
        HStack(spacing: 0) {
            ForEach(value.indices, id: \.self) { i in
                let lands = answer.lands(i), stands = answer.out >= lands.update
                written(String(value[i]), fit)
                    .offset(y: stands ? 0 : row * 0.8)
                    .opacity(stands ? answer.asked ? 1 : 0.6 : 0)
                    .animation(.spring(duration: 0.4, bounce: 0.35).delay(lands.delay), value: stands)
            }
        }
        .mask { light.padding(.vertical, -row) }
    }

    /// The light: the name's white can't get brighter, so the name goes dim and the light is where it shows whole. There with
    /// one update, back with the next.
    private var light: some View {
        let runs = answer.asked && answer.out > answer.last && answer.out < answer.all, isThere = runs && answer.out == answer.last + 1
        let width = size * 4
        return ZStack {
            Rectangle().opacity(runs ? 0.4 : 1).animation(.easeInOut(duration: 0.3), value: runs)
            LinearGradient(colors: [.clear, .black, .black, .clear], startPoint: .leading, endPoint: .trailing).frame(width: width)
                .offset(x: isThere ? width : -width)
                .frame(maxWidth: .infinity, alignment: isThere ? .trailing : .leading)
                .animation(.easeInOut(duration: 0.9).delay(isThere ? 0.1 : 0), value: isThere)
        }
    }

    /// The ribbon's names, made up by their number: a letter, a dash, a lab's letters and digits for Y; letters and digits by
    /// turns for mtDNA. As long as the place, and always the same for one number, or a name would change on its way.
    private static func name(_ i: Int, isY: Bool) -> String {
        func pick(_ salt: Int, _ from: String) -> String {
            let x = sin(Double((i + 7) * 7919 + salt * 104_729)) * 43758.5453
            return String(Array(from)[Int((x - x.rounded(.down)) * Double(from.count))])
        }
        if isY {
            let lab = ["FTA", "FGC", "BY", "CTS", "FTC", "PF", "FTD", "Z"][((i % 8) + 8) % 8]
            return pick(0, "RJEIGNQTCHOLB") + "-" + lab + (0..<(8 - lab.count)).map { pick($0 + 1, $0 == 0 ? "123456789" : "0123456789") }.joined()
        }
        return pick(0, "HUTJKVWXIDCAMRLN") + (1..<10).map { $0.isMultiple(of: 2) ? pick($0, "abcdefgh") : pick($0, "123456789") }.joined()
    }
}

/// rCRS's first bases, which the strand flows through after the icon's own four.
private let rCRS = Array("GATCACAGGTCTATCACCCTATTAACCACTCACGGGAGCTCTCCATGCATTTGGTATTTTCGTCTGGGGGGTGTGCACGCGATAGCATTGCGAGACGCTG")
/// Small letters too, as the mtDNA's branches are written (H2a1ah).
private func isBase(_ letter: Character) -> Bool { "ACGTacgt".contains(letter) }
private func partner(_ base: Character) -> Character {
    switch base { case "A": "T"; case "T": "A"; case "C": "G"; case "a": "t"; case "t": "a"; case "c": "g"; case "g": "c"; default: "C" }
}
private func baseColor(_ base: Character) -> Color {
    switch base { case "A", "a": .green; case "C", "c": .blue; case "G", "g": .orange; default: .red }
}

private func share(_ x: Double) -> Double { x.isFinite ? min(1, max(0, x)) : 0 }

/// A stretch of the double strand as the app's `DNAStrands` draws it: rCRS's first bases and their partners under them, each a
/// link of its own in its colour, 5 points and a gap. Two gradients with hard stops, never a view per base (19 December 2026:
/// hundreds of views could not be read back from the Live Activity's archive), always as wide, so a shorter one shows the
/// same pairs from its left end and cuts the last one midway.
private struct Strands: View {
    private static let pairs = 64, pitch: CGFloat = 6
    var body: some View {
        Color.clear.overlay(alignment: .leading) {
            VStack(spacing: 1) {
                Rectangle().fill(Self.strand { $0 })
                Rectangle().fill(Self.strand(partner))
            }
            .frame(width: CGFloat(Self.pairs) * Self.pitch)
        }
        .clipped()
    }

    private static func strand(_ base: (Character) -> Character) -> LinearGradient {
        let stops: [Gradient.Stop] = (0..<pairs).flatMap { i in
            let color = baseColor(base(rCRS[i])), n = CGFloat(pairs), end = (CGFloat(i) + 5 / 6) / n
            return [Gradient.Stop(color: color, location: CGFloat(i) / n), .init(color: color, location: end),
                    .init(color: .clear, location: end), .init(color: .clear, location: CGFloat(i + 1) / n)]
        }
        return LinearGradient(stops: stops, startPoint: .leading, endPoint: .trailing)
    }
}

/// The card's one bar: GenACGT's one rule for progress, the DNA strand (16 December 2026; for one evening, 22 December, it was
/// solid in the build's colour, and the person asked for the strand back), lit as far as it has come. A run is a line of its
/// time, cut into its steps: one letter of the strand left out where the next begins (23 December 2026, the person: no dots, only
/// gaps). Every step has at least the room its word needs, so the word stands in the middle under its section (23
/// December 2026, the person; before, under its start); the rest of the bar is
/// shared by the time each step takes. Too many words for that: the current step's alone.
private struct TrackBar: View {
    let stops: [String]
    let shares: [Double]?
    let at: Int
    let fraction: Double?
    let color: Color
    let flow: Double
    let flowing: Bool
    var body: some View {
        if stops.count > 1 {
            ViewThatFits(in: .horizontal) {
                track(words: Array(stops.indices))
                track(words: [min(max(0, at), stops.count - 1)])
            }
        } else {
            track(words: [])
        }
    }

    private func track(words: [Int]) -> some View {
        let count = stops.count > 1 ? stops.count : 0
        let places = (0..<count).map { i in
            if let shares, shares.count == count { share(shares[i]) } else { Double(i) / Double(count) }
        }
        return TrackLayout(shares: places, words: words, fraction: share(fraction ?? 0)) {
            Strands().opacity(0.22)
            // Cut here again: a mask's own cut is not kept in the activity's archive, and the light ran past both ends.
            Strands().overlay { light.mask { Strands() } }.clipped()
            ForEach(0..<max(0, count - 1), id: \.self) { _ in Rectangle().blendMode(.destinationOut) }
            ForEach(words, id: \.self) { i in
                Text(stops[i]).font(.liveSmall).fixedSize()
                    .foregroundStyle(i == at ? AnyShapeStyle(.primary) : i < at ? AnyShapeStyle(color) : AnyShapeStyle(.secondary))
            }
        }
        .compositingGroup()
        .animation(FlowingStrand.glide, value: fraction)
    }

    /// The light the strand beside it gave (`Handover`), running over what is done, on the lit letters only; at rest it is out.
    private var light: some View {
        let width = 54.0, last = Int(((flow + Handover.level) / Double(Handover.every)).rounded(.down)) + 1
        return ZStack(alignment: .leading) {
            ForEach((last - 4)...last, id: \.self) { i in
                LinearGradient(colors: [.white.opacity(0), .white.opacity(0.9), .white.opacity(0)], startPoint: .leading, endPoint: .trailing)
                    .frame(width: width).offset(x: Handover.place(of: i * Handover.every, flow: flow) - width / 2).transition(.identity)
            }
        }
        .animation(FlowingStrand.glide, value: flow)
        .frame(maxWidth: .infinity, alignment: .leading)
        .opacity(flowing && flow != 0 ? 1 : 0)
    }
}

/// Places the strand, its lit part, the gaps between the steps, and the words. A Layout, not a GeometryReader: that one was
/// handed a NaN width and crashed the extension; here a width that is no number falls back to the words' own.
private struct TrackLayout: Layout {
    let shares: [Double]
    let words: [Int]
    let fraction: Double
    /// The strand's height, a letter's step along it (`Strands.pitch`: 5 points and 1 clear), the gap that one letter leaves,
    /// the least length of a step, and the room between two words and above them.
    private static let bar: CGFloat = 10, letter: CGFloat = 6, gap: CGFloat = 7, least: CGFloat = 18, apart: CGFloat = 10, between: CGFloat = 5

    private var gaps: Int { max(0, shares.count - 1) }

    private func wordSizes(_ subviews: Subviews) -> [CGSize] {
        subviews.dropFirst(2 + gaps).map { $0.sizeThatFits(.unspecified) }
    }

    /// The least length of each step's section, its gap included: its word and the room to the next (the last ends with the bar).
    private func needs(_ sizes: [CGSize]) -> [CGFloat] {
        guard words.count == shares.count, words.count == sizes.count else { return shares.map { _ in Self.least } }
        return sizes.enumerated().map { max(Self.least, $0.element.width + ($0.offset == sizes.count - 1 ? 0 : Self.apart)) }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let sizes = wordSizes(subviews)
        // Half a letter a section more: each start moves to the nearest whole letter.
        let ideal = max(160, needs(sizes).reduce(0, +) + Self.letter)
        let width = proposal.width.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? ideal
        let words = sizes.map(\.height).max() ?? 0
        return CGSize(width: width, height: Self.bar + (words > 0 ? Self.between + words : 0))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard bounds.minX.isFinite, bounds.minY.isFinite, bounds.width.isFinite, bounds.width > Self.least,
              subviews.count == 2 + gaps + words.count else { return }
        let sizes = wordSizes(subviews), room = bounds.width
        // Each step's section: what its word needs, and its share of what is left.
        let ends = shares.dropFirst() + [1]
        let lengths = zip(shares, ends).map { max(0, $1 - $0) }
        let needs = needs(sizes), spare = max(0, room - needs.reduce(0, +))
        var starts: [CGFloat] = [], x: CGFloat = 0
        // A section starts with a whole letter, so the cut goes between letters, never through one.
        for (need, length) in zip(needs, lengths) { starts.append((x / Self.letter).rounded() * Self.letter); x += need + spare * length }
        // How far it has come: within its step, the share of that step's own letters; a step that begins has all before it lit.
        var come = room * fraction
        if let i = shares.lastIndex(where: { $0 <= fraction }) {
            let end = i + 1 < starts.count ? starts[i + 1] - Self.gap : room
            come = min(room, starts[i] + max(0, end - starts[i]) * (lengths[i] > 0 ? min(1, (fraction - shares[i]) / lengths[i]) : 0))
        }
        func place(_ i: Int, _ x: CGFloat, _ width: CGFloat) {
            subviews[i].place(at: CGPoint(x: bounds.minX + x, y: bounds.minY), anchor: .topLeading, proposal: ProposedViewSize(width: width, height: Self.bar))
        }
        place(0, 0, room)
        place(1, 0, come)
        for i in 0..<gaps { place(2 + i, starts[i + 1] - Self.gap, Self.gap) }
        for (i, word) in words.enumerated() {
            let end = word + 1 < starts.count ? starts[word + 1] - Self.gap : room
            let x = min(max(0, (starts[word] + end - sizes[i].width) / 2), max(0, room - sizes[i].width))
            subviews[2 + gaps + i].place(at: CGPoint(x: bounds.minX + x, y: bounds.minY + Self.bar + Self.between), anchor: .topLeading, proposal: .unspecified)
        }
    }
}

/// The card's three sizes (22 December 2026, the person's reference): what it makes 15, the small words 13, the time 28.
private extension Font {
    static let liveWords = Font.system(size: 15, weight: .regular)
    static let liveSmall = Font.system(size: 13, weight: .medium)
    static let liveTime = Font.system(size: 28, weight: .medium, design: .rounded).monospacedDigit()
}

/// The time's width at `liveTime`: "32:59" or "1:23:45" (digits about 17 pt, a colon 8): a timer's Text takes all it is given.
private func timeWidth(_ state: WorkAttributes.ContentState, started: Date) -> CGFloat {
    if state.outcome == .paused { return 100 }
    let shown = shownEnds(state, started: started)?.timeIntervalSinceNow ?? Date.now.timeIntervalSince(started)
    return shown >= 36000 ? 126 : shown >= 3600 ? 109 : 82
}
