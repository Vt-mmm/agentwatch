using System.Security.Cryptography;
using System.Text;

namespace AgentWatch;

// SEC1 T7: a Windows release is trusted only when its SHA256SUMS carries an
// Ed25519 signature from the release key. The signature covers
//   "agentwatch-windows-release\n" + tag + "\n" + SHA256SUMS bytes
// so a signed list cannot be replayed under another tag. SHA256SUMS names
// both zips and install.ps1. The private key never enters the repo or CI:
// the owner signs with scripts/sign-windows-release.swift and uploads
// SHA256SUMS.sig (base64, one line) to the draft release.
public static class ReleaseSigning
{
    // Base64 of the 32-byte Ed25519 public key; install.ps1 carries the same
    // value (tests compare them). Empty until the release key is generated at
    // deployment: an empty key refuses every update instead of trusting one.
    public const string PublicKey = "";
    public const string Download = "https://github.com/Vt-mmm/agentwatch/releases/download";
    public const string SumsName = "SHA256SUMS";
    public const string SignatureName = "SHA256SUMS.sig";
    public const string InstallerName = "install.ps1";

    public static string Tag(Version version) => $"windows-v{version.Major}.{version.Minor}.{version.Build}";

    public static byte[] SignedMessage(string tag, byte[] sums)
    {
        var prefix = Encoding.UTF8.GetBytes("agentwatch-windows-release\n" + tag + "\n");
        var message = new byte[prefix.Length + sums.Length];
        prefix.CopyTo(message, 0);
        sums.CopyTo(message, prefix.Length);
        return message;
    }

    /// True only for a well-formed signature by `publicKey` over this tag and list.
    public static bool Verify(string tag, byte[] sums, string signatureText, string publicKey = PublicKey)
    {
        if (string.IsNullOrEmpty(publicKey)) return false;
        try
        {
            var key = Convert.FromBase64String(publicKey);
            var signature = Convert.FromBase64String(signatureText.Trim());
            return key.Length == 32 && signature.Length == 64 && Ed25519.Verify(key, SignedMessage(tag, sums), signature);
        }
        catch (FormatException) { return false; }
    }

    /// The one lowercase SHA-256 listed for `name`, or null when missing,
    /// repeated or malformed (same rule as install.ps1's Get-AgentWatchChecksum).
    public static string? Checksum(string sums, string name)
    {
        string? found = null;
        foreach (var raw in sums.Split('\n'))
        {
            var line = raw.TrimEnd('\r');
            var space = line.IndexOf(' ');
            if (space != 64) continue;
            var file = line[64..].TrimStart(' ');
            if (file.StartsWith('*')) file = file[1..];
            if (file != name) continue;
            var digest = line[..64];
            if (!digest.All(Uri.IsHexDigit) || found is not null) return null;
            found = digest.ToLowerInvariant();
        }
        return found;
    }

    public static string Sha256(byte[] data) => Convert.ToHexString(SHA256.HashData(data)).ToLowerInvariant();
}

// What the update dialog runs: the installer of exactly this release, saved
// after its hash matched the signed SHA256SUMS.
public sealed record PreparedUpdate(Version Version, string Tag, string ScriptPath);

public sealed class UpdateRejectedException(string message) : Exception(message);

public static class SignedUpdate
{
    const int MaxSmallFile = 256 * 1024;

    /// Downloads SHA256SUMS, its signature and install.ps1 for `version`
    /// from that release's own tag, verifies them and saves the installer in
    /// `directory`. Throws UpdateRejectedException when anything fails to verify.
    public static async Task<PreparedUpdate> PrepareAsync(HttpClient http, Version version, string directory,
        string publicKey = ReleaseSigning.PublicKey, CancellationToken cancel = default)
    {
        if (string.IsNullOrEmpty(publicKey))
            throw new UpdateRejectedException("Bản Agent Watch này chưa có khoá ký phát hành nên không tự cập nhật. Cài lại bằng lệnh cài.");
        var tag = ReleaseSigning.Tag(version);
        var baseUrl = $"{ReleaseSigning.Download}/{tag}/";
        var sums = await FetchAsync(http, baseUrl + ReleaseSigning.SumsName, cancel);
        var signature = Encoding.ASCII.GetString(await FetchAsync(http, baseUrl + ReleaseSigning.SignatureName, cancel));
        if (!ReleaseSigning.Verify(tag, sums, signature, publicKey))
            throw new UpdateRejectedException($"Chữ ký của bản {tag} không hợp lệ. Không cập nhật.");
        var expected = ReleaseSigning.Checksum(Encoding.UTF8.GetString(sums), ReleaseSigning.InstallerName)
            ?? throw new UpdateRejectedException($"Bản {tag} không ghi mã kiểm của install.ps1. Không cập nhật.");
        var installer = await FetchAsync(http, baseUrl + ReleaseSigning.InstallerName, cancel);
        if (ReleaseSigning.Sha256(installer) != expected)
            throw new UpdateRejectedException($"install.ps1 của bản {tag} không khớp danh sách đã ký. Không cập nhật.");
        Directory.CreateDirectory(directory);
        var path = Path.Combine(directory, $"install-{tag}.ps1");
        await File.WriteAllBytesAsync(path, installer, cancel);
        return new PreparedUpdate(version, tag, path);
    }

    static async Task<byte[]> FetchAsync(HttpClient http, string url, CancellationToken cancel)
    {
        try
        {
            using var response = await http.GetAsync(url, HttpCompletionOption.ResponseHeadersRead, cancel);
            if (!response.IsSuccessStatusCode) throw new UpdateRejectedException($"Chưa tải được {url} ({(int)response.StatusCode}).");
            if (response.Content.Headers.ContentLength > MaxSmallFile) throw new UpdateRejectedException($"{url} lớn bất thường.");
            var data = await response.Content.ReadAsByteArrayAsync(cancel);
            return data.Length > MaxSmallFile ? throw new UpdateRejectedException($"{url} lớn bất thường.") : data;
        }
        catch (Exception error) when (error is HttpRequestException or TaskCanceledException)
        {
            throw new UpdateRejectedException($"Chưa tải được {url}: {error.Message}");
        }
    }
}
