import Foundation
import CryptoKit

/// Authenticity of the update archives.
///
/// Each release carries, next to Parker-Mac.zip, a file Parker-Mac.zip.sig: an ECDSA P-256
/// signature (SHA-256, DER) made in GitHub Actions with a private key that only exists in the
/// repository secret PARKER_UPDATE_KEY and in Sholy's password manager. The app only installs an
/// archive whose signature matches the public key below: a release published by someone else
/// (stolen GitHub account or token) is refused.
enum UpdateSignature {
    /// Public half of PARKER_UPDATE_KEY.
    static let publicKeyPEM = """
    -----BEGIN PUBLIC KEY-----
    MFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAEZh9qV4d8/grk6u7bI26nne+Ch9pn
    2kTDZMFA1Z5WndGNBretWXCtfSGRYz8+v/EYCW8EArx3/Wu7Jd1qypY+Vw==
    -----END PUBLIC KEY-----
    """

    static func isValid(file: URL, signature: Data, publicKeyPEM pem: String = publicKeyPEM) -> Bool {
        guard let key = try? P256.Signing.PublicKey(pemRepresentation: pem),
              let sig = try? P256.Signing.ECDSASignature(derRepresentation: signature),
              let data = try? Data(contentsOf: file, options: .mappedIfSafe) else { return false }
        return key.isValidSignature(sig, for: data)
    }

    /// `Parker --verify-update-signature <public.pem> <file> <file.sig>`: exit 0 if valid (CI check
    /// that a signature made with openssl is accepted by the app).
    static func commandLine(_ args: [String]) -> Int32 {
        guard args.count == 3,
              let pem = try? String(contentsOfFile: args[0], encoding: .utf8),
              let sig = try? Data(contentsOf: URL(fileURLWithPath: args[2])) else { return 2 }
        let ok = isValid(file: URL(fileURLWithPath: args[1]), signature: sig, publicKeyPEM: pem)
        print("signature \(ok ? "valide" : "INVALIDE")")
        return ok ? 0 : 1
    }
}
