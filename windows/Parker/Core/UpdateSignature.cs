using System;
using System.IO;
using System.Security.Cryptography;

namespace Parker
{
    /// <summary>
    /// Authenticity of the update archives. Each release carries, next to Parker-Windows.zip, a file
    /// Parker-Windows.zip.sig: an ECDSA P-256 signature (SHA-256, DER) made in GitHub Actions with a
    /// private key that only exists in the repository secret PARKER_UPDATE_KEY. Only an archive whose
    /// signature matches the public key below is installed.
    /// </summary>
    internal static class UpdateSignature
    {
        /// <summary>Public half of PARKER_UPDATE_KEY.</summary>
        public const string PublicKeyPem = @"-----BEGIN PUBLIC KEY-----
MFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAEZh9qV4d8/grk6u7bI26nne+Ch9pn
2kTDZMFA1Z5WndGNBretWXCtfSGRYz8+v/EYCW8EArx3/Wu7Jd1qypY+Vw==
-----END PUBLIC KEY-----";

        public static bool IsValid(byte[] data, byte[] signature, string publicKeyPem = PublicKeyPem)
        {
            try
            {
                using (var key = ECDsa.Create())
                {
                    key.ImportFromPem(publicKeyPem);
                    return key.VerifyData(data, signature, HashAlgorithmName.SHA256, DSASignatureFormat.Rfc3279DerSequence);
                }
            }
            catch { return false; }
        }

        /// <summary>Parker.exe --verify-update-signature &lt;public.pem&gt; &lt;file&gt; &lt;file.sig&gt;: exit code 0 if valid.</summary>
        public static int CommandLine(string[] args)
        {
            try
            {
                if (args.Length != 3) return 2;
                return IsValid(File.ReadAllBytes(args[1]), File.ReadAllBytes(args[2]), File.ReadAllText(args[0])) ? 0 : 1;
            }
            catch { return 2; }
        }
    }
}
