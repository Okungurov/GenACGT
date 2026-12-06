import Foundation

/// YFull's tree files, the YTree's current_tree.json and the MTree's current_mtree.json, are the same JSON: each node
/// has an id, its SNPs or mutations as one string, its children, and its ages (numbers, or "-" / "n/a" when unknown).
/// Both trees are read here; each makes its own nodes from the raw ones.
enum YFullTreeFile {
    /// One node as the file has it, without its children (they become nodes of their own as they are read).
    struct Raw {
        var id: String?
        var snps: String?
        var formed: Age?
        var tmrca: Age?
    }

    /// Years before present: a number, or text YFull writes when it doesn't know ("-", "n/a").
    struct Age: Decodable {
        var value: Int?
        init(from decoder: Decoder) throws {
            let c = try decoder.singleValueContainer()
            value = (try? c.decode(Int.self)) ?? (try? c.decode(String.self)).flatMap { Int($0) }
        }
    }

    /// Every node depth-first, root first, as `make` builds it from the raw node and its parent's index; each node's
    /// children (their indexes) are set through `children`.
    /// Each node is made as the decoder reaches it, so the file's whole tree of raw nodes is never held beside the
    /// nodes (the YTree's 69,676: 144 MB at the peak that way).
    static func nodes<Node>(_ data: Data, children: WritableKeyPath<Node, [Int]>, make: @escaping (Raw, Int?) -> Node) throws -> [Node] {
        let builder = Builder(children: children, make: make)
        let decoder = JSONDecoder()
        decoder.userInfo[Builder<Node>.key] = builder
        _ = try decoder.decode(Streamed.self, from: data)
        return builder.nodes
    }

    /// What the decoder hands each node to: it appends the node, its parent the node being read around it.
    private protocol NodeSink: AnyObject {
        func begin(_ raw: Raw) -> Int
        func end(_ index: Int, children: [Int])
    }

    private final class Builder<Node>: NodeSink, @unchecked Sendable {
        static var key: CodingUserInfoKey { CodingUserInfoKey(rawValue: "genacgt.yfull.nodes")! }
        var nodes: [Node] = []
        private var open: [Int] = []
        private let children: WritableKeyPath<Node, [Int]>
        private let make: (Raw, Int?) -> Node
        init(children: WritableKeyPath<Node, [Int]>, make: @escaping (Raw, Int?) -> Node) {
            self.children = children
            self.make = make
        }
        func begin(_ raw: Raw) -> Int {
            nodes.append(make(raw, open.last))
            open.append(nodes.count - 1)
            return nodes.count - 1
        }
        func end(_ index: Int, children kids: [Int]) {
            nodes[index][keyPath: children] = kids
            open.removeLast()
        }
    }

    /// A node of the file, decoded into the builder: only its index stays.
    private struct Streamed: Decodable {
        let index: Int
        enum Keys: String, CodingKey { case id, snps, children, formed, tmrca }
        init(from decoder: Decoder) throws {
            guard let sink = decoder.userInfo[CodingUserInfoKey(rawValue: "genacgt.yfull.nodes")!] as? NodeSink else {
                throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "no node builder"))
            }
            let c = try decoder.container(keyedBy: Keys.self)
            let raw = Raw(id: try c.decodeIfPresent(String.self, forKey: .id), snps: try c.decodeIfPresent(String.self, forKey: .snps),
                          formed: try c.decodeIfPresent(Age.self, forKey: .formed), tmrca: try c.decodeIfPresent(Age.self, forKey: .tmrca))
            index = sink.begin(raw)
            let kids = try c.decodeIfPresent([Streamed].self, forKey: .children) ?? []
            sink.end(index, children: kids.map(\.index))
        }
    }

    /// The branch ids from the root to a node, root excluded.
    static func path(to index: Int, id: (Int) -> String, parent: (Int) -> Int?) -> [String] {
        var ids: [String] = []
        var at: Int? = index
        while let i = at, let up = parent(i) { ids.append(id(i)); at = up }
        return ids.reversed()
    }
}
