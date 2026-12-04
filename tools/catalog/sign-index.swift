// Signs catalog/index.json: writes catalog/index.json.sig, the file Workbench checks the default catalog against
// (docs/tweak-repositories.md, "signed indexes").
//
//   swift tools/catalog/sign-index.swift [--days N] [--key FILE]   sign; the sequence is the last one plus one
//   swift tools/catalog/sign-index.swift --verify                  check the signature that is there, sign nothing
//
// the key is the first-party release key in the login Keychain (the engine's release tools made it and back it
// up); the Keychain may ask before it is read. --key names a raw 32-byte private key file instead, for a test
// catalog: the result then fails --verify against the pinned key, on purpose.
import CryptoKit
import Foundation
import Security

let pinnedPublicKey = "DO8rcTf/0LTTh6IyIv75LfTRA6EQ3zge1vILhY603kk="   // EngineRelease.pinnedPublicKey
let keychainService = "com.nininunz.dynject.engine.release.v1", keychainAccount = "ed25519-private"

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("sign-index: \(message)\n".utf8))
    exit(1)
}

func message(sha256: String, sequence: Int, expires: String) -> Data {   // TweakRepositorySignature.message
    Data("dynject repository index v1\n\(sha256)\n\(sequence)\n\(expires)\n".utf8)
}

var arguments = Array(CommandLine.arguments.dropFirst())
func option(_ name: String) -> String? {
    guard let at = arguments.firstIndex(of: name) else { return nil }
    guard at + 1 < arguments.count else { fail("\(name) needs a value") }
    defer { arguments.removeSubrange(at...(at + 1)) }
    return arguments[at + 1]
}
let verifyOnly = arguments.contains("--verify")
arguments.removeAll { $0 == "--verify" }
let keyFile = option("--key")
let days = option("--days").map { Int($0) ?? 0 } ?? 180
guard arguments.isEmpty, (1...730).contains(days) else {
    fail("usage: sign-index.swift [--days 1-730] [--key FILE] | --verify")
}

let catalog = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().appendingPathComponent("catalog")
let indexFile = catalog.appendingPathComponent("index.json"), signatureFile = catalog.appendingPathComponent("index.json.sig")
guard let index = try? Data(contentsOf: indexFile) else { fail("cannot read \(indexFile.path)") }
let digest = SHA256.hash(data: index).map { String(format: "%02x", $0) }.joined()
let formatter = ISO8601DateFormatter()
formatter.formatOptions = [.withInternetDateTime]

struct Saved { let sequence: Int, expires: String, sha256: String, signature: Data }
func saved() -> Saved? {
    guard let data = try? Data(contentsOf: signatureFile),
          let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let sequence = root["sequence"] as? Int, let expires = root["expires"] as? String,
          let sha256 = root["sha256"] as? String, let text = root["signature"] as? String,
          let signature = Data(base64Encoded: text) else { return nil }
    return Saved(sequence: sequence, expires: expires, sha256: sha256, signature: signature)
}

func check(_ s: Saved, against publicKey: Data) -> String? {
    guard let key = try? Curve25519.Signing.PublicKey(rawRepresentation: publicKey),
          key.isValidSignature(s.signature, for: message(sha256: s.sha256, sequence: s.sequence, expires: s.expires)) else {
        return "not signed by the pinned key"
    }
    if s.sha256 != digest { return "the signature is for a different index.json; sign it again" }
    guard let date = formatter.date(from: s.expires), date > Date() else { return "expired on \(s.expires); sign it again" }
    return nil
}

if verifyOnly {
    guard let s = saved() else { fail("no readable \(signatureFile.lastPathComponent)") }
    if let problem = check(s, against: Data(base64Encoded: pinnedPublicKey)!) { fail(problem) }
    print("index.json.sig is good: sequence \(s.sequence), until \(s.expires)")
    exit(0)
}

let privateKey: Curve25519.Signing.PrivateKey
if let keyFile {
    guard let raw = try? Data(contentsOf: URL(fileURLWithPath: keyFile)), raw.count == 32,
          let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: raw) else { fail("\(keyFile) is not a raw 32-byte key") }
    privateKey = key
} else {
    var item: CFTypeRef?
    let status = SecItemCopyMatching([kSecClass: kSecClassGenericPassword, kSecAttrService: keychainService,
                                      kSecAttrAccount: keychainAccount, kSecReturnData: true,
                                      kSecMatchLimit: kSecMatchLimitOne] as CFDictionary, &item)
    guard status == errSecSuccess, let raw = item as? Data,
          let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: raw) else {
        fail("cannot read the release key from the Keychain (OSStatus \(status))")
    }
    guard key.publicKey.rawRepresentation.base64EncodedString() == pinnedPublicKey else {
        fail("the Keychain key is not the pinned release key")
    }
    privateKey = key
}

let sequence = (saved()?.sequence ?? 0) + 1
let expires = formatter.string(from: Date().addingTimeInterval(Double(days) * 86_400))
guard let signature = try? privateKey.signature(for: message(sha256: digest, sequence: sequence, expires: expires)) else {
    fail("signing failed")
}
let text = """
{
  "formatVersion": 1,
  "sequence": \(sequence),
  "expires": "\(expires)",
  "sha256": "\(digest)",
  "signature": "\(signature.base64EncodedString())"
}

"""
do { try Data(text.utf8).write(to: signatureFile, options: .atomic) } catch { fail("cannot write \(signatureFile.path)") }
print("signed index.json: sequence \(sequence), until \(expires) (\(days) days)")
