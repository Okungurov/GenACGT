import CryptoKit
import Foundation

/// GenACGT's own signature of a release's zip (23 December 2026, the person's yes to it): GenACGT is signed ad hoc, with
/// no Developer ID, so until now a new version was trusted because GitHub handed it out. Whoever got into the GitHub
/// account could have put another app in every copy that updates itself from the zip. Now the release carries
/// GenACGT-<version>.zip.sig beside the zip, made on the author's Mac with a key that is in its Keychain and nowhere on
/// GitHub (`tools/update_key.sh sign`), and a copy puts nothing in its place that this signature does not vouch for.
/// Ed25519 (CryptoKit). A copy Homebrew installed updates through Homebrew, by the tap's own SHA-256: not covered here.
///
/// `tools/update_key.sh` compiles this same file, so what is signed and what is checked are one piece of code.
public enum UpdateSignature {
    /// The public keys a release may be signed with (Base64 of 32 bytes); any one of them will do, so that a new key can
    /// be shipped in one version and used from the next. With none, nothing verifies.
    public static let keys = [
        "jGoB6uWeRVp0/PUzu/kQK4j2aJPpF2vuYOxKxY2n58s="  // made 23 December 2026
    ]

    /// The signature's file name for a zip's.
    public static func fileName(forZip name: String) -> String { name + ".sig" }

    /// The longest signature file read, in bytes (one line of 88 characters).
    public static let longest = 1024

    /// What is signed: the version with the zip's SHA-256, so that the signature of one version can't pass off its zip as another.
    static func message(version: String, sha256: String) -> Data {
        Data("GenACGT-update-1\n\(plain(version))\n\(sha256.lowercased())\n".utf8)
    }

    /// 26.4.2 for a tag written v26.4.2.
    private static func plain(_ version: String) -> String {
        let text = version.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.lowercased().hasPrefix("v") ? String(text.dropFirst()) : text
    }

    /// The signature file's text.
    public static func sign(version: String, sha256: String, with key: Curve25519.Signing.PrivateKey) throws -> String {
        try key.signature(for: message(version: version, sha256: sha256)).base64EncodedString() + "\n"
    }

    /// Whether the signature file's text vouches for this version's zip with this SHA-256, by one of the keys.
    public static func verifies(_ text: String, version: String, sha256: String, keys: [String] = UpdateSignature.keys) -> Bool {
        guard text.utf8.count <= longest,
              let signature = Data(base64Encoded: text.trimmingCharacters(in: .whitespacesAndNewlines)), signature.count == 64 else { return false }
        let message = message(version: version, sha256: sha256)
        return keys.contains { key in
            guard let raw = Data(base64Encoded: key), let key = try? Curve25519.Signing.PublicKey(rawRepresentation: raw) else { return false }
            return key.isValidSignature(signature, for: message)
        }
    }
}
