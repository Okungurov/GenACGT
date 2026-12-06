import Foundation

/// YFull's YTree kept beside its JSON in a compact form of GenACGT's own (current_tree.genacgt): every node's id, SNP
/// groups, parent, and ages, written once when the tree is first read and read on every Y search after. JSONDecoder
/// on the 15 MB current_tree.json peaked at 132 MB each time; the compact copy holds only what the nodes hold.
/// It names the JSON it was made from (size, date, file number): a new tree, or any change to the file, makes a new one.
/// Uninstall and Clear Cache take it with the yfull folder.
extension YFullTree {
    /// The tree in `url`: from its compact copy when that copy was made from this very file, else parsed from the JSON
    /// and the copy written (a folder that can't be written is no error: the JSON is read each time then).
    public static func load(_ url: URL) throws -> YFullTree {
        let stamp = CompactTree.stamp(of: url)
        let compact = CompactTree.url(beside: url)
        if let stamp, let data = try? Data(contentsOf: compact, options: .alwaysMapped), let tree = CompactTree.read(data, stamp: stamp) {
            return tree
        }
        let tree = try parse(try Data(contentsOf: url))
        if let stamp { try? CompactTree.write(tree, stamp: stamp).write(to: compact, options: .atomic) }
        return tree
    }
}

enum CompactTree {
    static let magic = Array("GENACGT-YTREE-1\n".utf8)

    static func url(beside json: URL) -> URL {
        json.deletingPathExtension().appendingPathExtension("genacgt")
    }

    /// Which file the copy is of: its size, modification time (ms), and file number. Nil when it can't be read.
    static func stamp(of url: URL) -> [Int]? {
        guard let a = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = (a[.size] as? NSNumber)?.intValue, let date = a[.modificationDate] as? Date,
              let inode = (a[.systemFileNumber] as? NSNumber)?.intValue else { return nil }
        return [size, Int(date.timeIntervalSince1970 * 1000), inode]
    }

    /// magic, the stamp, the node count, then per node: id, groups (count, then each group's names), parent + 1
    /// (0 for the root), formed and tmrca (0 when YFull gives none, else the age zigzagged + 1). Strings as their UTF-8
    /// length and bytes.
    static func write(_ tree: YFullTree, stamp: [Int]) -> Data {
        var out = magic
        out.reserveCapacity(8 << 20)
        func string(_ s: String) {
            let bytes = Array(s.utf8)
            Varint.write(bytes.count, to: &out)
            out.append(contentsOf: bytes)
        }
        for value in stamp { Varint.write(value, to: &out) }
        Varint.write(tree.nodes.count, to: &out)
        for node in tree.nodes {
            string(node.id)
            Varint.write(node.groups.count, to: &out)
            for group in node.groups {
                Varint.write(group.count, to: &out)
                group.forEach(string)
            }
            Varint.write((node.parent ?? -1) + 1, to: &out)
            Varint.write(age(node.formed), to: &out)
            Varint.write(age(node.tmrca), to: &out)
        }
        return Data(out)
    }

    /// An age as written: none is 0, a value its zigzag + 1 (ages are years before present, but nothing is assumed).
    static func age(_ value: Int?) -> Int {
        guard let value else { return 0 }
        return (value >= 0 ? value << 1 : ((-value) << 1) - 1) + 1
    }

    static func age(_ written: Int) -> Int? {
        guard written > 0 else { return nil }
        let v = written - 1
        return v & 1 == 0 ? v >> 1 : -((v + 1) >> 1)
    }

    /// The tree, when `data` is a whole copy made from the file `stamp` names; nil otherwise (it is made again).
    static func read(_ data: Data, stamp: [Int]) -> YFullTree? {
        let bytes = [UInt8](data)
        guard bytes.starts(with: magic) else { return nil }
        var reader = Varint.Reader(bytes)
        reader.index = magic.count
        for value in stamp { guard reader.next() == value else { return nil } }
        guard let count = reader.next(), count > 0, count < 10_000_000 else { return nil }
        func string() -> String? {
            guard let length = reader.next(), length >= 0, reader.index + length <= bytes.count else { return nil }
            defer { reader.index += length }
            return String(decoding: bytes[reader.index..<reader.index + length], as: UTF8.self)
        }
        var nodes: [YFullTree.Node] = []
        nodes.reserveCapacity(count)
        for index in 0..<count {
            guard let id = string(), let groupCount = reader.next() else { return nil }
            var groups: [[String]] = []
            groups.reserveCapacity(groupCount)
            for _ in 0..<groupCount {
                guard let names = reader.next() else { return nil }
                var group: [String] = []
                group.reserveCapacity(names)
                for _ in 0..<names { guard let name = string() else { return nil }; group.append(name) }
                groups.append(group)
            }
            guard let parent = reader.next(), let formed = reader.next(), let tmrca = reader.next() else { return nil }
            // Depth-first, root first: a parent always comes before its children.
            let up = parent == 0 ? nil : parent - 1
            if let up, up >= index { return nil }
            nodes.append(YFullTree.Node(id: id, groups: groups, children: [], parent: up,
                                        formed: age(formed), tmrca: age(tmrca)))
            if let up { nodes[up].children.append(index) }
        }
        guard reader.isAtEnd else { return nil }
        return YFullTree(nodes: nodes)
    }
}
