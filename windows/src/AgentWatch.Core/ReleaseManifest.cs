using System.Security.Cryptography;
using System.Text.Json;

namespace AgentWatch;

// A published file that fails its checks: wrong signature, or not the release it claims to be.
public sealed class ReleaseRejectedException(string message) : Exception(message);

// release.json lists what a Windows release contains; release.json.sig is its
// RSA PKCS#1 SHA-256 signature, made on the release Mac by
// scripts/windows-release.py. install.ps1 makes the same checks: RSA is what
// both .NET 8 and Windows PowerShell 5.1 (.NET Framework 4.6+) verify unaided.
public sealed record ReleaseManifest(Version Version)
{
    public const string FileName = "release.json";
    public const string SignatureName = "release.json.sig";
    public const string Product = "agentwatch-windows";
    public const int MaxBytes = 16_384;

    // The RSA modulus in base64 (exponent 65537), or NOT-SET in a source tree
    // whose release key was never generated: then nothing verifies.
    public static string PinnedKey { get; } = ReadPinnedKey();

    static string ReadPinnedKey()
    {
        using var stream = typeof(ReleaseManifest).Assembly.GetManifestResourceStream("release-public-key.txt")!;
        using var reader = new StreamReader(stream);
        return reader.ReadToEnd().Trim();
    }

    // The signature is checked before a single field is read.
    public static ReleaseManifest Verify(byte[] manifest, string signature, Version expected, string key)
    {
        if (!IsSigned(manifest, signature, key)) throw new ReleaseRejectedException("release signature mismatch");
        try
        {
            using var json = JsonDocument.Parse(manifest);
            if (json.RootElement.GetProperty("product").GetString() != Product) throw new ReleaseRejectedException("not an Agent Watch for Windows release");
            if (json.RootElement.GetProperty("version").GetString() != expected.ToString(3)) throw new ReleaseRejectedException("signed for another version");
            return new ReleaseManifest(expected);
        }
        catch (Exception error) when (error is JsonException or KeyNotFoundException or InvalidOperationException)
        { throw new ReleaseRejectedException("unreadable release manifest"); }
    }

    static bool IsSigned(byte[] data, string signature, string key)
    {
        try
        {
            using var rsa = RSA.Create(new RSAParameters { Modulus = Convert.FromBase64String(key), Exponent = [1, 0, 1] });
            return rsa.VerifyData(data, Convert.FromBase64String(signature.Trim()), HashAlgorithmName.SHA256, RSASignaturePadding.Pkcs1);
        }
        catch (Exception error) when (error is FormatException or CryptographicException) { return false; }
    }
}
