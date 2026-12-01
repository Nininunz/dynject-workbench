// encrypted backup for the workbench sparkle key in the login keychain.
import CommonCrypto
import CryptoKit
import Darwin
import Foundation
import Security

let magic = Data("DWBKEY1\n".utf8)
let iterations: UInt32 = 600_000
let account = "dynject-workbench"

enum BackupError: Error, CustomStringConvertible {
    case message(String)
    var description: String { if case .message(let value) = self { return value }; return "error" }
}

func fail(_ message: String) throws -> Never { throw BackupError.message(message) }

func pinnedPublicKey(_ path: String) throws -> Data {
    let text = try String(contentsOfFile: path, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
    guard let key = Data(base64Encoded: text), key.count == 32 else { try fail("invalid pinned public key") }
    return key
}

func keychainQuery() -> [String: Any] {
    [kSecClass as String: kSecClassGenericPassword,
     kSecAttrService as String: "https://sparkle-project.org",
     kSecAttrAccount as String: account,
     kSecAttrProtocol as String: kSecAttrProtocolSSH]
}

func keychainSeed() throws -> Data {
    var query = keychainQuery()
    query[kSecReturnData as String] = true
    query[kSecMatchLimit as String] = kSecMatchLimitOne
    var result: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &result)
    guard status == errSecSuccess, let encoded = result as? Data,
          let seed = Data(base64Encoded: encoded), seed.count == 32 else {
        try fail("cannot read workbench key from Keychain (OSStatus \(status))")
    }
    return seed
}

func publicKey(for seed: Data) throws -> Data {
    guard seed.count == 32 else { try fail("invalid private key in backup") }
    return try Curve25519.Signing.PrivateKey(rawRepresentation: seed).publicKey.rawRepresentation
}

func passphrase(_ label: String) throws -> String {
    var buffer = [CChar](repeating: 0, count: 1025)
    defer { buffer.withUnsafeMutableBytes { if let pointer = $0.baseAddress { _ = memset_s(pointer, $0.count, 0, $0.count) } } }
    guard readpassphrase(label, &buffer, buffer.count, RPP_REQUIRE_TTY) != nil else {
        try fail("run this command in a local Terminal to enter the passphrase")
    }
    let raw = buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
    guard let value = String(bytes: raw, encoding: .utf8), (16...256).contains(value.utf8.count) else {
        try fail("passphrase must be 16 to 256 UTF-8 bytes")
    }
    return value
}

func deriveKey(_ password: String, salt: Data, count: UInt32) throws -> SymmetricKey {
    guard salt.count == 16, count == iterations else { try fail("unsupported backup parameters") }
    var derived = [UInt8](repeating: 0, count: 32)
    let status = password.withCString { secret in
        salt.withUnsafeBytes { saltBytes in
            CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), secret, password.utf8.count,
                                  saltBytes.bindMemory(to: UInt8.self).baseAddress, salt.count,
                                  CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), count,
                                  &derived, derived.count)
        }
    }
    guard status == kCCSuccess else { try fail("backup key derivation failed") }
    let key = SymmetricKey(data: Data(derived))
    derived.withUnsafeMutableBytes { if let pointer = $0.baseAddress { _ = memset_s(pointer, $0.count, 0, $0.count) } }
    return key
}

func encrypt(_ seed: Data, password: String) throws -> Data {
    var salt = Data(count: 16)
    let status = salt.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 16, $0.baseAddress!) }
    guard status == errSecSuccess else { try fail("could not make backup salt") }
    let sealed = try AES.GCM.seal(seed, using: deriveKey(password, salt: salt, count: iterations))
    guard let combined = sealed.combined else { try fail("could not encode backup") }
    let n = iterations
    return magic + salt + Data([UInt8(n >> 24), UInt8((n >> 16) & 255), UInt8((n >> 8) & 255), UInt8(n & 255)]) + combined
}

func decrypt(_ data: Data, password: String) throws -> Data {
    guard data.count == magic.count + 16 + 4 + 60, data.prefix(magic.count) == magic else {
        try fail("invalid encrypted backup")
    }
    let offset = magic.count
    let salt = Data(data[offset..<(offset + 16)])
    let count = data[(offset + 16)..<(offset + 20)].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
    let key = try deriveKey(password, salt: salt, count: count)
    let box = try AES.GCM.SealedBox(combined: Data(data[(offset + 20)...]))
    let seed = try AES.GCM.open(box, using: key)
    guard seed.count == 32 else { try fail("invalid private key in backup") }
    return seed
}

func readBackup(_ path: String) throws -> Data {
    let fd = open(path, O_RDONLY | O_NOFOLLOW)
    guard fd >= 0 else { try fail("cannot open backup") }
    let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    var metadata = stat()
    guard fstat(fd, &metadata) == 0, (metadata.st_mode & S_IFMT) == S_IFREG,
          metadata.st_size == magic.count + 16 + 4 + 60 else { try fail("invalid backup file") }
    return try handle.readToEnd() ?? Data()
}

func writeBackup(_ path: String, data: Data) throws {
    let fd = open(path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
    guard fd >= 0 else { try fail("backup already exists or cannot be created") }
    var complete = false
    defer {
        close(fd)
        if !complete { unlink(path) }
    }
    let written = data.withUnsafeBytes { bytes -> Int in
        guard let base = bytes.baseAddress else { return 0 }
        var offset = 0
        while offset < bytes.count {
            let count = Darwin.write(fd, base.advanced(by: offset), bytes.count - offset)
            if count <= 0 { return offset }
            offset += count
        }
        return offset
    }
    guard written == data.count, fsync(fd) == 0 else { try fail("could not write backup") }
    complete = true
}

func fingerprint(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

func run() throws {
    let args = CommandLine.arguments
    if args.count == 2, args[1] == "selftest" {
        let seed = Data((0..<32).map(UInt8.init))
        let password = "disposable selftest passphrase"
        let encrypted = try encrypt(seed, password: password)
        guard try decrypt(encrypted, password: password) == seed else { try fail("backup round trip failed") }
        var changed = encrypted
        changed[changed.count - 1] ^= 1
        guard (try? decrypt(changed, password: password)) == nil,
              (try? decrypt(encrypted, password: "different passphrase")) == nil else {
            try fail("modified backup or wrong passphrase was accepted")
        }
        print("backup selftest passed")
        return
    }
    guard args.count == 4 else { try fail("usage: key-backup.swift backup|verify|restore BACKUP_FILE PUBLIC_KEY") }
    let expected = try pinnedPublicKey(args[3])
    switch args[1] {
    case "backup":
        let seed = try keychainSeed()
        guard try publicKey(for: seed) == expected else { try fail("Keychain key differs from pinned public key") }
        let first = try passphrase("New backup passphrase: ")
        let second = try passphrase("Repeat passphrase: ")
        guard first == second else { try fail("passphrases did not match") }
        let encrypted = try encrypt(seed, password: first)
        try writeBackup(args[2], data: encrypted)
        guard try publicKey(for: decrypt(readBackup(args[2]), password: first)) == expected else {
            try fail("written backup did not verify")
        }
        print("encrypted workbench key backup created: \(args[2])")
        print("public key SHA-256: \(fingerprint(expected))")
    case "verify", "restore":
        let password = try passphrase("Backup passphrase: ")
        let seed = try decrypt(readBackup(args[2]), password: password)
        guard try publicKey(for: seed) == expected else { try fail("backup key differs from pinned public key") }
        if args[1] == "restore" {
            var query = keychainQuery()
            query[kSecAttrIsSensitive as String] = true
            query[kSecAttrIsPermanent as String] = true
            query[kSecAttrLabel as String] = "Private key for signing Sparkle updates"
            query[kSecAttrComment as String] = "Public key (SUPublicEDKey value) for this key is:\n\n\(expected.base64EncodedString())"
            query[kSecValueData as String] = seed.base64EncodedData()
            let status = SecItemAdd(query as CFDictionary, nil)
            guard status == errSecSuccess else { try fail("could not restore key; existing key is never replaced (OSStatus \(status))") }
            print("workbench key restored to Keychain")
        } else {
            print("encrypted workbench key backup verified")
        }
        print("public key SHA-256: \(fingerprint(expected))")
    default:
        try fail("unknown action")
    }
}

do { try run() } catch {
    fputs("workbench key backup: \(error)\n", stderr)
    exit(1)
}
