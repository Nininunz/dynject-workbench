// Signs catalog/index.json: writes catalog/index.json.sig, the file Workbench checks the default catalog against
// (docs/tweak-repositories.md, "signed indexes").
//
//   swift tools/catalog/sign-index.swift [--days N] [--key FILE]   sign; the sequence is the last one plus one
//   swift tools/catalog/sign-index.swift --verify                  check the signature that is there, sign nothing
//
// for the author of another repository (docs/tweak-repositories.md, "a repository with your own key"):
//
//   swift sign-index.swift --generate-key FILE                     make a key: FILE (private, 0600), prints the public key
//   swift sign-index.swift --public --key FILE                     print that key's public half again
//   swift sign-index.swift --index INDEX.json --key FILE [--days N]   sign INDEX.json, writing INDEX.json.sig beside it
//   swift sign-index.swift --index INDEX.json --verify --public-key BASE64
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
let printPublic = arguments.contains("--public")
arguments.removeAll { $0 == "--public" }
let keyFile = option("--key")
let newKeyFile = option("--generate-key")
let indexPath = option("--index")
let verifyKey = option("--public-key")
let days = option("--days").map { Int($0) ?? 0 } ?? 180
guard arguments.isEmpty, (1...730).contains(days) else {
    fail("usage: sign-index.swift [--index FILE] [--days 1-730] [--key FILE] | [--index FILE] --verify [--public-key BASE64]"
         + " | --generate-key FILE | --public --key FILE")
}

if let newKeyFile {
    // O_EXCL: never write over a key that is there. the file is the only copy; back it up.
    let key = Curve25519.Signing.PrivateKey()
    let fd = open(newKeyFile, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
    guard fd >= 0 else { fail("cannot create \(newKeyFile) (it must not exist yet)") }
    let raw = key.rawRepresentation
    let wrote = raw.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
    close(fd)
    guard wrote == raw.count else { fail("cannot write \(newKeyFile)") }
    print("private key: \(newKeyFile) (keep it secret and backed up; it is not encrypted)")
    print("public key, to give to your users: \(key.publicKey.rawRepresentation.base64EncodedString())")
    exit(0)
}
if printPublic {
    guard let keyFile, let raw = try? Data(contentsOf: URL(fileURLWithPath: keyFile)), raw.count == 32,
          let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: raw) else { fail("--public needs --key FILE, a raw 32-byte key") }
    print(key.publicKey.rawRepresentation.base64EncodedString())
    exit(0)
}
// another repository's index is never signed with the first-party key, and never checked against it by default.
if indexPath != nil, !verifyOnly, keyFile == nil { fail("--index needs --key FILE: your own key") }
if indexPath != nil, verifyOnly, verifyKey == nil { fail("--index --verify needs --public-key BASE64") }
if let verifyKey, Data(base64Encoded: verifyKey)?.count != 32 { fail("--public-key is 32 bytes in base64") }

let catalog = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().appendingPathComponent("catalog")
let indexFile = indexPath.map { URL(fileURLWithPath: $0) } ?? catalog.appendingPathComponent("index.json")
let signatureFile = URL(fileURLWithPath: indexFile.path + ".sig")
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
        return "not signed by that key"
    }
    if s.sha256 != digest { return "the signature is for a different index.json; sign it again" }
    guard let date = formatter.date(from: s.expires), date > Date() else { return "expired on \(s.expires); sign it again" }
    return nil
}

if verifyOnly {
    guard let s = saved() else { fail("no readable \(signatureFile.lastPathComponent)") }
    if let problem = check(s, against: Data(base64Encoded: verifyKey ?? pinnedPublicKey)!) { fail(problem) }
    print("\(signatureFile.lastPathComponent) is good: sequence \(s.sequence), until \(s.expires)")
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
print("signed \(indexFile.lastPathComponent): sequence \(sequence), until \(expires) (\(days) days)")
