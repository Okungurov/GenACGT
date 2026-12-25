import CryptoKit
import Foundation
import Testing
@testable import GenACGTKit

/// GenACGT's own signature of a release's zip (`UpdateSignature`), with keys made for the test.
@Suite struct UpdateSignatureTests {
    private let sha = String(repeating: "ab", count: 32)

    private func text(_ key: Curve25519.Signing.PrivateKey) -> String { key.publicKey.rawRepresentation.base64EncodedString() }

    @Test("A signature vouches for its own version and its own zip, by a key GenACGT knows, and for nothing else")
    func onlyWhatWasSigned() throws {
        let key = Curve25519.Signing.PrivateKey(), other = Curve25519.Signing.PrivateKey()
        let signature = try UpdateSignature.sign(version: "27", sha256: sha, with: key)
        let known = [text(key)]
        #expect(UpdateSignature.verifies(signature, version: "27", sha256: sha, keys: known))
        #expect(UpdateSignature.verifies(signature, version: "v27", sha256: sha.uppercased(), keys: known))   // the tag's v, GitHub's hex
        #expect(UpdateSignature.verifies(signature, version: "27", sha256: sha, keys: [text(other), text(key)]))   // an older key beside it
        #expect(!UpdateSignature.verifies(signature, version: "27.1", sha256: sha, keys: known))
        #expect(!UpdateSignature.verifies(signature, version: "27", sha256: String(repeating: "ac", count: 32), keys: known))
        #expect(!UpdateSignature.verifies(signature, version: "27", sha256: sha, keys: [text(other)]))
        #expect(!UpdateSignature.verifies(signature, version: "27", sha256: sha, keys: []))
    }

    @Test("What is no signature does not verify")
    func brokenFiles() throws {
        let key = Curve25519.Signing.PrivateKey()
        let signature = try UpdateSignature.sign(version: "27", sha256: sha, with: key)
        for bad in ["", "\n", "Not Found", "<html></html>", String(signature.dropFirst(4)), signature + signature,
                    signature + String(repeating: " ", count: UpdateSignature.longest)] {
            #expect(!UpdateSignature.verifies(bad, version: "27", sha256: sha, keys: [text(key)]), "\(bad.prefix(20))")
        }
        #expect(!UpdateSignature.verifies(signature, version: "27", sha256: sha, keys: ["", "no key", "AAAA"]))
    }

    @Test("GenACGT carries a key of its own, each one readable: with none, no copy could update itself")
    func ownKeys() {
        #expect(!UpdateSignature.keys.isEmpty)
        for key in UpdateSignature.keys {
            #expect(Data(base64Encoded: key).flatMap { try? Curve25519.Signing.PublicKey(rawRepresentation: $0) } != nil, "\(key)")
        }
    }

    @Test("The signature is the file named after the zip among the release's files")
    func assetBesideTheZip() throws {
        let zip = AppRelease.Asset(name: "GenACGT-27.zip", url: URL(string: "https://github.com/a/b/releases/download/27/GenACGT-27.zip")!, sha256: sha)
        let sig = AppRelease.Asset(name: "GenACGT-27.zip.sig", url: URL(string: "https://github.com/a/b/releases/download/27/GenACGT-27.zip.sig")!, size: 89)
        let page = URL(string: "https://github.com/a/b/releases/tag/27")!
        #expect(AppRelease(tag: "27", page: page, assets: [zip, sig]).appZipSignature == sig)
        #expect(AppRelease(tag: "27", page: page, assets: [zip]).appZipSignature == nil)
        #expect(AppRelease(tag: "27.1", page: page, assets: [zip, sig]).appZipSignature == nil)
    }
}
