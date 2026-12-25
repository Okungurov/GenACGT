// GenACGT's own key for its updates (Kit `UpdateSignature`): made, kept in this Mac's login Keychain, and used to sign a
// release's zip. Run through tools/update_key.sh, which compiles this with the Kit's own UpdateSignature.swift.
// The private key is never printed and never written to a file.
import AppKit
import CryptoKit
import Foundation
import Security

struct Failure: Error, CustomStringConvertible { let description: String; init(_ text: String) { description = text } }

enum KeychainKey {
    static let service = "GenACGT update key"
    static let account = "ed25519"
    static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }
    static func check(_ status: OSStatus) throws {
        guard status == errSecSuccess else { throw Failure("Keychain: \(SecCopyErrorMessageString(status, nil) as String? ?? String(status))") }
    }
    static var exists: Bool { SecItemCopyMatching(query as CFDictionary, nil) == errSecSuccess }

    static func read() throws -> Curve25519.Signing.PrivateKey {
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query.merging([kSecReturnData as String: true]) { $1 } as CFDictionary, &item)
        guard status != errSecItemNotFound else { throw Failure("no key in this Mac's Keychain: tools/update_key.sh make, or restore") }
        try check(status)
        guard let data = item as? Data else { throw Failure("the Keychain's item holds no key") }
        return try Curve25519.Signing.PrivateKey(rawRepresentation: data)
    }

    static func add(_ key: Curve25519.Signing.PrivateKey) throws {
        guard !exists else { throw Failure("this Mac's Keychain has a key already: it is never replaced (installed copies of GenACGT know it)") }
        try check(SecItemAdd(query.merging([
            kSecAttrLabel as String: service,
            kSecAttrComment as String: "Signs GenACGT's releases, so that installed copies take them as updates. Lost: they take no update by themselves again.",
            kSecValueData as String: key.rawRepresentation
        ]) { $1 } as CFDictionary, nil))
    }
}

@main struct UpdateKey {
    static func main() {
        do { try run(Array(CommandLine.arguments.dropFirst())) } catch {
            FileHandle.standardError.write(Data("update_key: \(error)\n".utf8))
            exit(1)
        }
    }

    static func run(_ arguments: [String]) throws {
        switch arguments.first {
        case "make":
            let key = Curve25519.Signing.PrivateKey()
            try KeychainKey.add(key)
            tell(key)
        case "public": tell(try KeychainKey.read())
        case "sign":
            let zip = try file(arguments)
            let key = try KeychainKey.read()
            guard UpdateSignature.keys.contains(key.publicKey.rawRepresentation.base64EncodedString()) else {
                throw Failure("the key in this Mac's Keychain is not one of UpdateSignature.keys: no copy would take this signature")
            }
            let (version, sha256) = try facts(zip)
            let text = try UpdateSignature.sign(version: version, sha256: sha256, with: key)
            guard UpdateSignature.verifies(text, version: version, sha256: sha256) else { throw Failure("the signature made does not verify") }
            let out = zip.deletingLastPathComponent().appending(path: UpdateSignature.fileName(forZip: zip.lastPathComponent))
            try Data(text.utf8).write(to: out, options: .atomic)
            print("signed: version \(version), SHA-256 \(sha256)\n\(out.path)\nPut both files on the release's page.")
        case "check":
            let zip = try file(arguments)
            let (version, sha256) = try facts(zip)
            let signature = zip.deletingLastPathComponent().appending(path: UpdateSignature.fileName(forZip: zip.lastPathComponent))
            let text = String(decoding: try Data(contentsOf: signature), as: UTF8.self)
            guard UpdateSignature.verifies(text, version: version, sha256: sha256) else { throw Failure("NOT valid: installed copies would refuse \(zip.lastPathComponent)") }
            print("valid: installed copies take \(zip.lastPathComponent) as version \(version)")
        case "backup":
            let board = NSPasteboard.general
            let text = try KeychainKey.read().rawRepresentation.base64EncodedString()
            // Kept to this Mac (no Universal Clipboard), and marked as a password for clipboard managers.
            board.prepareForNewContents(with: .currentHostOnly)
            board.setString(text, forType: .string)
            board.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
            let mine = board.changeCount
            print("The key is on the clipboard for 2 minutes: paste it as a password into a new item in Passwords (GenACGT update key).")
            fflush(stdout)
            for _ in 0..<120 where board.changeCount == mine { sleep(1) }
            if board.changeCount == mine { board.clearContents(); print("The clipboard is emptied.") }
        case "restore":
            let text = NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard let data = Data(base64Encoded: text), let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: data) else {
                throw Failure("the clipboard holds no key: copy it from Passwords first")
            }
            try KeychainKey.add(key)
            NSPasteboard.general.clearContents()
            tell(key)
        default:
            throw Failure("make | public | sign <zip> | check <zip> | backup | restore")
        }
    }

    static func tell(_ key: Curve25519.Signing.PrivateKey) {
        let text = key.publicKey.rawRepresentation.base64EncodedString()
        print("public key: \(text)\n" + (UpdateSignature.keys.contains(text) ? "GenACGT knows it (UpdateSignature.keys)."
                                         : "GenACGT does not know it yet: put it in UpdateSignature.keys."))
    }

    static func file(_ arguments: [String]) throws -> URL {
        guard arguments.count == 2 else { throw Failure("name one zip") }
        return URL(fileURLWithPath: arguments[1])
    }

    /// The version the zip's own app says it is (what the installed copy holds it to), and the zip's SHA-256.
    static func facts(_ zip: URL) throws -> (version: String, sha256: String) {
        let unzip = Process(), pipe = Pipe()
        unzip.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        unzip.arguments = ["-p", zip.path, "GenACGT.app/Contents/Info.plist"]
        unzip.standardOutput = pipe
        try unzip.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        unzip.waitUntilExit()
        guard let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let version = info["CFBundleShortVersionString"] as? String else { throw Failure("\(zip.lastPathComponent) holds no GenACGT.app at its top") }
        guard zip.lastPathComponent == "GenACGT-\(version).zip" else {
            throw Failure("the app inside is version \(version): the file must be named GenACGT-\(version).zip, as the release's tag")
        }
        let digest = SHA256.hash(data: try Data(contentsOf: zip, options: .mappedIfSafe))
        return (version, digest.map { String(format: "%02x", $0) }.joined())
    }
}
