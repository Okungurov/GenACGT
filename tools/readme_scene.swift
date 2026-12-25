// Puts the README's one picture together: the menu bar, the big Live Activity, GenACGT's window at a T2T build, the Dock.
// tools/readme_picture.sh compiles and starts it with the Live Activity's own views, so the card is the real one.
//
// readme_scene <the app's at-work folder> <where to write>
//   at-work: frames.json, window-<light|dark>-NNN.png, dock-NNN.png (Snapshot.swift, page "at-work")
//   writes at-work-light.png, at-work-dark.png (2x) and at-work.gif
import AppKit
import SwiftUI

private struct Frame: Decodable {
    let time: Double
    /// "window-MODE-030.png", MODE being light or dark.
    let window: String
    let dock: String
    /// Seconds left on the card's countdown.
    let left: Double?
    let card: Data

    func state() throws -> WorkAttributes.ContentState {
        var state = try JSONDecoder().decode(WorkAttributes.ContentState.self, from: card)
        state.ends = left.map { Date.now + $0 }
        return state
    }
}

private struct Scene: View {
    let state: WorkAttributes.ContentState
    let started: Date
    let window: CGImage
    let dockIcon: CGImage
    let apps: [NSImage]
    let dark: Bool

    /// 40 by 36 times 31: whole pixels at 960 wide (the film) and at 1.5 (the still).
    static let size = CGSize(width: 1240, height: 1116)
    /// The card is drawn larger than macOS draws it, or its words could not be read at the README's width.
    private static let cardScale = 1.3
    private var ink: Color { dark ? .white : .black.opacity(0.85) }

    var body: some View {
        VStack(spacing: 0) {
            menuBar
            card.padding(.top, 10)
            Spacer(minLength: 0)
            Image(decorative: window, scale: 2).resizable().interpolation(.high)
                .frame(width: Double(window.width) / 2, height: Double(window.height) / 2)
                .overlay(alignment: .topLeading) { lights }
                .clipShape(.rect(cornerRadius: 16))
                .overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(dark ? .white.opacity(0.18) : .black.opacity(0.14), lineWidth: 0.5) }
                .shadow(color: .black.opacity(0.35), radius: 22, y: 12)
            dock.padding(.top, 16).padding(.bottom, 8)
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .background {
            LinearGradient(colors: dark ? [Color(red: 0.13, green: 0.17, blue: 0.30), Color(red: 0.27, green: 0.20, blue: 0.33)]
                                        : [Color(red: 0.42, green: 0.55, blue: 0.78), Color(red: 0.74, green: 0.66, blue: 0.80)],
                           startPoint: .top, endPoint: .bottomTrailing)
        }
    }

    private var menuBar: some View {
        HStack(spacing: 20) {
            Image(systemName: "apple.logo").font(.system(size: 15))
            Text("GenACGT").bold()
            ForEach(["File", "Edit", "View", "Session", "Make", "Run", "Health", "Storage", "Performance", "Window", "Help"], id: \.self) { Text($0) }
            Spacer()
            Image(systemName: "wifi")
            Image(systemName: "switch.2")
            Text("Thu 24 Dec  09:41")
        }
        .font(.system(size: 13.5)).foregroundStyle(dark ? .white : .black.opacity(0.85))
        .padding(.horizontal, 18).frame(height: 30)
        .background(.white.opacity(dark ? 0.06 : 0.22))
    }

    /// The window's three buttons in their colours: grey in a picture taken while the screen is locked.
    private var lights: some View {
        HStack(spacing: 9) {
            ForEach([Color(red: 1, green: 0.37, blue: 0.34), Color(red: 1, green: 0.74, blue: 0.18), Color(red: 0.16, green: 0.78, blue: 0.25)], id: \.self) {
                Circle().fill($0).strokeBorder(.black.opacity(0.12), lineWidth: 0.5).frame(width: 14, height: 14)
            }
        }
        .offset(x: 19, y: 19)
    }

    private var card: some View {
        WorkView(state: state, started: started)
            .padding(.horizontal, 16).frame(width: 408)
            .background(Color(white: 0.11), in: .rect(cornerRadius: 24))
            .environment(\.colorScheme, .dark)
            .scaleEffect(Self.cardScale)
            // A strand of 11 rows is 115.5 high, the haplogroups' of 9 is 94.5: the card grows from its top, as in macOS.
            .frame(width: 408 * Self.cardScale, height: 116 * Self.cardScale)
    }

    private var dock: some View {
        HStack(spacing: 9) {
            ForEach(apps.indices, id: \.self) { Image(nsImage: apps[$0]).resizable().interpolation(.high).frame(width: 60, height: 60) }
            Image(decorative: dockIcon, scale: 4).resizable().interpolation(.high).frame(width: 60, height: 60)
                .overlay(alignment: .bottom) { Circle().fill(ink.opacity(0.8)).frame(width: 4, height: 4).offset(y: 5) }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(.white.opacity(dark ? 0.16 : 0.42), in: .rect(cornerRadius: 22))
        .overlay { RoundedRectangle(cornerRadius: 22).strokeBorder(.white.opacity(dark ? 0.2 : 0.55), lineWidth: 1) }
    }
}

@main struct ReadmeScene {
    @MainActor static func main() throws {
        guard CommandLine.arguments.count == 3 else { print("usage: readme_scene <at-work folder> <output folder>"); exit(2) }
        let from = URL(fileURLWithPath: CommandLine.arguments[1]), to = URL(fileURLWithPath: CommandLine.arguments[2])
        let frames = try JSONDecoder().decode([Frame].self, from: Data(contentsOf: from.appending(path: "frames.json")))
        let apps = ["/System/Library/CoreServices/Finder.app", "/System/Cryptexes/App/System/Applications/Safari.app", "/System/Applications/Mail.app",
                    "/System/Applications/Notes.app", "/System/Applications/System Settings.app"].map { NSWorkspace.shared.icon(forFile: $0) }
        for app in apps { app.size = NSSize(width: 256, height: 256) }
        // Without a time left the card counts up from where its work began.
        let answersFrom = frames.last { $0.left != nil }?.time ?? 0
        var cache: [String: CGImage] = [:]
        func picture(_ name: String) -> CGImage? {
            if let kept = cache[name] { return kept }
            guard let data = try? Data(contentsOf: from.appending(path: name)), let rep = NSBitmapImageRep(data: data) else { return nil }
            cache = cache.count > 4 ? [:] : cache
            cache[name] = rep.cgImage
            return rep.cgImage
        }
        func draw(_ frame: Frame, _ mode: String, scale: Double) throws -> CGImage? {
            guard let window = picture(frame.window.replacingOccurrences(of: "MODE", with: mode)), let icon = picture(frame.dock) else { return nil }
            let renderer = ImageRenderer(content: Scene(state: try frame.state(), started: .now - max(1, frame.time - answersFrom), window: window, dockIcon: icon, apps: apps, dark: mode == "dark")
                .environment(\.colorScheme, mode == "dark" ? .dark : .light))
            renderer.scale = scale
            return renderer.cgImage
        }

        // The still: well into the build.
        let still = frames.first { $0.time >= 3 } ?? frames[0]
        for mode in ["light", "dark"] {
            guard let image = try draw(still, mode, scale: 1.5).flatMap({ Pixels($0).image }),
                  let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { print("no \(mode) picture"); continue }
            try data.write(to: to.appending(path: "at-work-\(mode).png"))
            print("at-work-\(mode).png \(image.width)x\(image.height), \(data.count / 1000) kB")
        }

        // The film, in light: a colour table over all of it, then each picture as what changed since the one before.
        let scale = 960 / Scene.size.width
        let table = ColorTable(samples: try stride(from: 0, to: frames.count, by: 12).compactMap { try draw(frames[$0], "light", scale: scale) }.map(Pixels.init))
        var gif: GIFWriter?
        for (i, frame) in frames.enumerated() {
            try autoreleasepool {
                guard let image = try draw(frame, "light", scale: scale) else { print("frame \(i) has no picture"); return }
                let pixels = Pixels(image)
                if gif == nil { gif = GIFWriter(width: pixels.width, height: pixels.height, table: table) }
                // The next picture's time, in hundredths; the last one stands for a while.
                let next = i + 1 < frames.count ? frames[i + 1].time : frame.time + 2.5
                gif?.add(pixels, hundredths: Int(((next - frame.time) * 100).rounded()))
            }
        }
        guard let data = gif?.finish() else { print("no film"); exit(1) }
        try data.write(to: to.appending(path: "at-work.gif"))
        print("at-work.gif \(frames.count) pictures, \(data.count / 1000) kB")
    }
}

/// A picture's bytes, RGBA in sRGB.
private struct Pixels {
    let width: Int, height: Int
    var bytes: [UInt8]

    init(_ image: CGImage) {
        width = image.width; height = image.height
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        bytes.withUnsafeMutableBytes { raw in
            let context = CGContext(data: raw.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                                    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
            // The icons are HDR, and so is a picture with them in it: toned down to 8 bits its white came out grey.
            _ = context?.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height), by: .none, options: nil)
        }
        self.bytes = bytes
    }

    /// Plain 8-bit sRGB, as a browser shows it.
    var image: CGImage? {
        CGDataProvider(data: Data(bytes) as CFData).flatMap {
            CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                    bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: $0, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        }
    }
}

/// 255 colours for the whole film (median cut), the 256th left for "as before".
private struct ColorTable {
    private(set) var colors: [(Int, Int, Int)] = []
    /// The nearest colour's number for each colour of 6 bits a channel.
    private var nearest = [UInt8](repeating: 0, count: 1 << 18)

    init(samples: [Pixels]) {
        var counts = [Int](repeating: 0, count: 1 << 18), sums = [(Int, Int, Int)](repeating: (0, 0, 0), count: 1 << 18)
        for picture in samples {
            for i in stride(from: 0, to: picture.bytes.count, by: 4) {
                let r = Int(picture.bytes[i]), g = Int(picture.bytes[i + 1]), b = Int(picture.bytes[i + 2]), key = Self.key(r, g, b)
                counts[key] += 1
                sums[key].0 += r; sums[key].1 += g; sums[key].2 += b
            }
        }
        // The commonest greys as they are, white and black among them: the window's ground, its rows, buttons, and letters. Averaged
        // with their neighbours they took a cast.
        let greys: [(Int, Int, Int)] = counts.indices.filter { counts[$0] > 0 && $0 >> 12 == $0 >> 6 & 63 && $0 >> 12 == $0 & 63 }
            .sorted { counts[$0] > counts[$1] }.prefix(30).map { key in
                let n = counts[key], grey = (sums[key].0 + sums[key].1 + sums[key].2 + 3 * n / 2) / (3 * n)
                return (grey, grey, grey)
            }
        // A wide plain ground must not take the colours of the small bright signs: a colour counts by its square root.
        typealias Entry = (r: Int, g: Int, b: Int, n: Double)
        let all: [Entry] = counts.indices.filter { counts[$0] > 0 }.map { (Self.wide($0 >> 12), Self.wide($0 >> 6 & 63), Self.wide($0 & 63), Double(counts[$0]).squareRoot()) }
        func spread(_ box: [Entry]) -> (channel: Int, weight: Double) {
            let ranges = [box.map(\.r), box.map(\.g), box.map(\.b)].map { ($0.max() ?? 0) - ($0.min() ?? 0) }
            let channel = ranges.indices.max { ranges[$0] < ranges[$1] } ?? 0
            return (channel, Double(ranges[channel]) * box.reduce(0) { $0 + $1.n }.squareRoot())
        }
        var boxes: [(entries: [Entry], channel: Int, weight: Double)] = [(all, spread(all).channel, spread(all).weight)]
        while boxes.count < 255 - greys.count, let widest = boxes.indices.max(by: { boxes[$0].weight < boxes[$1].weight }), boxes[widest].weight > 0 {
            let box = boxes.remove(at: widest)
            let sorted = box.entries.sorted { [$0.r, $0.g, $0.b][box.channel] < [$1.r, $1.g, $1.b][box.channel] }
            let half = sorted.reduce(0) { $0 + $1.n } / 2
            var sum = 0.0, cut = 0
            for (i, entry) in sorted.enumerated() { sum += entry.n; if sum >= half { cut = i + 1; break } }
            cut = min(max(cut, 1), sorted.count - 1)
            for part in [Array(sorted[..<cut]), Array(sorted[cut...])] { boxes.append((part, spread(part).channel, spread(part).weight)) }
        }
        colors = greys + boxes.map { box in
            let n = box.entries.reduce(0) { $0 + $1.n }
            func mean(_ channel: (Entry) -> Int) -> Int { Int((box.entries.reduce(0) { $0 + Double(channel($1)) * $1.n } / n).rounded()) }
            return (mean(\.r), mean(\.g), mean(\.b))
        }
        for key in nearest.indices {
            let r = Self.wide(key >> 12), g = Self.wide(key >> 6 & 63), b = Self.wide(key & 63)
            var best = 0, least = Int.max
            for (i, color) in colors.enumerated() {
                let dr = r - color.0, dg = g - color.1, db = b - color.2
                let far = 3 * dr * dr + 6 * dg * dg + db * db
                if far < least { least = far; best = i }
            }
            nearest[key] = UInt8(best)
        }
    }

    private static func wide(_ six: Int) -> Int { six << 2 | six >> 4 }
    private static func key(_ r: Int, _ g: Int, _ b: Int) -> Int { (r >> 2) << 12 | (g >> 2) << 6 | b >> 2 }

    /// The picture in the table's colours. A slight fixed pattern (the same at every place in every picture) keeps the desktop's
    /// gradient from standing in bands; plain white and near-black keep clear of it.
    func numbers(of picture: Pixels) -> [UInt8] {
        let pattern = [0, 8, 2, 10, 12, 4, 14, 6, 3, 11, 1, 9, 15, 7, 13, 5]
        var out = [UInt8](repeating: 0, count: picture.width * picture.height)
        for y in 0..<picture.height {
            for x in 0..<picture.width {
                let i = y * picture.width + x
                var r = Int(picture.bytes[i * 4]), g = Int(picture.bytes[i * 4 + 1]), b = Int(picture.bytes[i * 4 + 2])
                if max(r, g, b) - min(r, g, b) > 12 {
                    let add = (pattern[(y & 3) << 2 | x & 3] - 8) / 2
                    r = min(max(r + add, 0), 255); g = min(max(g + add, 0), 255); b = min(max(b + add, 0), 255)
                }
                out[i] = nearest[Self.key(r, g, b)]
            }
        }
        return out
    }
}

/// GIF89a, looping for ever: each picture is only the box that changed, and in it "as before" where nothing did.
private struct GIFWriter {
    private let width: Int, height: Int
    private let table: ColorTable
    private var data = Data()
    private var before: [UInt8]?
    /// Where the last picture's delay stands, so a picture that changes nothing only makes it longer.
    private var delayAt = 0
    private var delay = 0
    private static let asBefore: UInt8 = 255

    init(width: Int, height: Int, table: ColorTable) {
        self.width = width; self.height = height; self.table = table
        data.append(contentsOf: Array("GIF89a".utf8))
        word(width); word(height)
        data.append(contentsOf: [0xF7, 0, 0])
        for i in 0..<256 {
            let color = i < table.colors.count ? table.colors[i] : (0, 0, 0)
            data.append(contentsOf: [UInt8(color.0), UInt8(color.1), UInt8(color.2)])
        }
        data.append(contentsOf: [0x21, 0xFF, 11] + Array("NETSCAPE2.0".utf8) + [3, 1, 0, 0, 0])
    }

    private mutating func word(_ n: Int) { data.append(UInt8(n & 255)); data.append(UInt8(n >> 8 & 255)) }

    mutating func add(_ picture: Pixels, hundredths: Int) {
        let now = table.numbers(of: picture)
        var left = 0, top = 0, right = width - 1, bottom = height - 1
        if let before {
            left = width; top = height; right = -1; bottom = -1
            for y in 0..<height {
                for x in 0..<width where now[y * width + x] != before[y * width + x] {
                    left = min(left, x); right = max(right, x); top = min(top, y); bottom = max(bottom, y)
                }
            }
            if right < 0 {
                delay += hundredths
                data[delayAt] = UInt8(delay & 255); data[delayAt + 1] = UInt8(delay >> 8 & 255)
                return
            }
        }
        var box: [UInt8] = []
        box.reserveCapacity((right - left + 1) * (bottom - top + 1))
        for y in top...bottom {
            for x in left...right {
                let i = y * width + x
                box.append(before.map { $0[i] == now[i] ? Self.asBefore : now[i] } ?? now[i])
            }
        }
        // Left in place, with "as before" see-through from the second picture on.
        data.append(contentsOf: [0x21, 0xF9, 4, before == nil ? 0x04 : 0x05])
        delayAt = data.count; delay = hundredths
        word(hundredths)
        data.append(contentsOf: [Self.asBefore, 0, 0x2C])
        word(left); word(top); word(right - left + 1); word(bottom - top + 1)
        data.append(0)
        pack(box)
        before = now
    }

    /// GIF's own LZW, 8 bits a colour, in blocks of 255 bytes.
    private mutating func pack(_ numbers: [UInt8]) {
        var out: [UInt8] = [], bits = 0, held = 0
        func put(_ code: Int, _ size: Int) {
            held |= code << bits; bits += size
            while bits >= 8 { out.append(UInt8(held & 255)); held >>= 8; bits -= 8 }
        }
        var codes = [Int32](repeating: -1, count: 4096 * 256)
        var next = 258, size = 9
        put(256, size)
        var current = Int(numbers[0])
        for number in numbers.dropFirst() {
            let at = current << 8 | Int(number)
            if codes[at] >= 0 { current = Int(codes[at]); continue }
            put(current, size)
            if next < 4096 {
                codes[at] = Int32(next)
                if next == 1 << size { size += 1 }
                next += 1
            } else {
                put(256, size)
                codes = [Int32](repeating: -1, count: 4096 * 256)
                next = 258; size = 9
            }
            current = Int(number)
        }
        put(current, size); put(257, size)
        if bits > 0 { out.append(UInt8(held & 255)) }
        data.append(8)
        for start in stride(from: 0, to: out.count, by: 255) {
            let part = out[start..<min(start + 255, out.count)]
            data.append(UInt8(part.count)); data.append(contentsOf: part)
        }
        data.append(0)
    }

    mutating func finish() -> Data { data.append(0x3B); return data }
}
