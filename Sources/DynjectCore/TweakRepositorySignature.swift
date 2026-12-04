import CryptoKit
import Foundation

/// The signature file a repository can publish beside its index, at the index URL plus ".sig"
/// (docs/tweak-repositories.md, "signed indexes"). It says which index bytes the publisher signed, a sequence
/// number that only goes up, and when the statement stops being good, so an old index can't be served again.
/// It proves who published the index, not that a tweak is safe.
public enum TweakRepositorySignature {
    public static let maxBytes = 4096
    public static let maxSequence = 1 << 53

    public struct Statement: Equatable, Sendable {
        public let sequence: Int
        public let expires: Date
        public let sha256: String
    }

    private static func refuse(_ reason: String) -> TweakRepository.Failure { .refused("Tweak repository signature: \(reason)") }

    public static func url(for index: URL) -> URL { URL(string: index.absoluteString + ".sig")! }

    /// What the key signs. The first line can't begin any other document this project signs.
    public static func message(sha256: String, sequence: Int, expires: String) -> Data {
        Data("dynject repository index v1\n\(sha256)\n\(sequence)\n\(expires)\n".utf8)
    }

    static func timestamp(_ text: String) -> Date? {
        guard text.range(of: #"^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z$"#, options: .regularExpression) != nil else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: text)
    }

    public static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// Checks `signatureFile` against the index bytes and any one of `publicKeys` (raw 32-byte Ed25519).
    public static func verify(index: Data, signatureFile: Data, publicKeys: [Data], now: Date) throws -> Statement {
        guard signatureFile.count <= maxBytes,
              let root = try? JSONSerialization.jsonObject(with: signatureFile) as? [String: Any],
              Set(root.keys) == ["formatVersion", "sequence", "expires", "sha256", "signature"],
              let format = root["formatVersion"] as? NSNumber, CFGetTypeID(format) != CFBooleanGetTypeID(),
              format.stringValue == "1",
              let number = root["sequence"] as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              let sequence = root["sequence"] as? Int, number.stringValue == String(sequence),
              sequence >= 1, sequence <= maxSequence,
              let expiresText = root["expires"] as? String, let expires = timestamp(expiresText),
              let digest = root["sha256"] as? String,
              digest.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil,
              let signatureText = root["signature"] as? String, signatureText.utf8.count <= 100,
              let signature = Data(base64Encoded: signatureText), signature.count == 64 else {
            throw refuse("the signature file is not valid")
        }
        let signed = message(sha256: digest, sequence: sequence, expires: expiresText)
        let valid = publicKeys.contains { raw in
            guard raw.count == 32, let key = try? Curve25519.Signing.PublicKey(rawRepresentation: raw) else { return false }
            return key.isValidSignature(signature, for: signed)
        }
        guard valid else { throw refuse("not signed by this repository's key") }
        guard digest == sha256(index) else { throw refuse("the signature is for a different index") }
        guard expires > now else { throw refuse("expired on \(expiresText); the publisher has to sign the index again") }
        return Statement(sequence: sequence, expires: expires, sha256: digest)
    }
}
