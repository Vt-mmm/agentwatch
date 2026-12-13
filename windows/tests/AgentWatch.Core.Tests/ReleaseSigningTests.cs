using System.Net;
using System.Text;
using AgentWatch;
using Xunit;

namespace AgentWatch.Tests;

// SEC1 T7: updates run only a tag-pinned install.ps1 named in an
// Ed25519-signed SHA256SUMS.
public class ReleaseSigningTests
{
    // A throwaway test key (its private half was discarded after signing),
    // never the release key. Signed with scripts/sign-windows-release.swift.
    const string TestKey = "VPNd+4v94OsvQseZiA5yEZ6XK8Tk1bDlpDJESeCsrsU=";
    const string Tag = "windows-v0.1.20";
    static readonly string Sums =
        new string('a', 64) + "  AgentWatch-win-x64.zip\n" +
        new string('b', 64) + "  AgentWatch-win-arm64.zip\n" +
        new string('c', 64) + "  install.ps1\n";
    const string Signature = "cTbbLH8mbN/imP4Oa03fSM4HLjEJgx/7FqIjh6Ze1Cah65aTfLDzNX3V5goYbTvQI0V3ca40ITtPm1Otuu+BCw==";
    // Second list, same key and tag, naming the real hash of FixtureInstaller.
    const string FixtureInstaller = "Write-Host 'fixture installer'\n";
    static readonly string InstallerSums =
        new string('a', 64) + "  AgentWatch-win-x64.zip\n" +
        new string('b', 64) + "  AgentWatch-win-arm64.zip\n" +
        "e63396a55cb486cfc0607f812efd62a477621406952646e1df7a43b631adaa6b  install.ps1\n";
    const string InstallerSignature = "Fj0UQCGrot5OdkWh7I/fSd3XbPLdet0yHFABEMI1kEc+//Llu6himGIGr437cNwEQceqzpWkXsnEvE7oTN8aAA==";

    static byte[] Hex(string hex) => Convert.FromHexString(hex);

    [Theory]
    // RFC 8032 section 7.1, tests 1 and 2.
    [InlineData("d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a", "",
        "e5564300c360ac729086e2cc806e828a84877f1eb8e5d974d873e065224901555fb8821590a33bacc61e39701cf9b46bd25bf5f0595bbe24655141438e7a100b")]
    [InlineData("3d4017c3e843895a92b70aa74d1b7ebc9c982ccf2ec4968cc0cd55f12af4660c", "72",
        "92a009a9f0d4cab8720e820b5f642540a2b27b5416503f8fb3762223ebdb69da085ac1e43e15996e458f3613d0f11d8c387b2eaeb4302aeeb00d291612bb0c00")]
    public void VerifiesRfc8032Vectors(string key, string message, string signature)
    {
        Assert.True(Ed25519.Verify(Hex(key), Hex(message), Hex(signature)));
        Assert.False(Ed25519.Verify(Hex(key), [.. Hex(message), 0x78], Hex(signature)));
        var flipped = Hex(signature); flipped[0] ^= 1;
        Assert.False(Ed25519.Verify(Hex(key), Hex(message), flipped));
    }

    [Fact]
    public void RejectsMalleableAndMalformedSignatures()
    {
        var key = Convert.FromBase64String(TestKey);
        var message = ReleaseSigning.SignedMessage(Tag, Encoding.UTF8.GetBytes(Sums));
        var signature = Convert.FromBase64String(Signature);
        Assert.True(Ed25519.Verify(key, message, signature));
        // S + L verifies the same equation but is not canonical (RFC 8032 5.1.7).
        var l = System.Numerics.BigInteger.Pow(2, 252) + System.Numerics.BigInteger.Parse("27742317777372353535851937790883648493");
        var s = new System.Numerics.BigInteger(signature[32..], isUnsigned: true, isBigEndian: false) + l;
        var malleable = signature[..32].Concat(s.ToByteArray(isUnsigned: true, isBigEndian: false).Concat(new byte[32]).Take(32)).ToArray();
        Assert.False(Ed25519.Verify(key, message, malleable));
        Assert.False(Ed25519.Verify(new byte[32], message, signature));
        Assert.False(Ed25519.Verify(key, message, signature[..63]));
        Assert.False(Ed25519.Verify(key[..31], message, signature));
    }

    [Fact]
    public void SignatureIsBoundToTheTagAndTheList()
    {
        var sums = Encoding.UTF8.GetBytes(Sums);
        Assert.True(ReleaseSigning.Verify(Tag, sums, Signature + "\n", TestKey));
        Assert.False(ReleaseSigning.Verify("windows-v0.1.21", sums, Signature, TestKey), "a signed list cannot move to another tag");
        Assert.False(ReleaseSigning.Verify(Tag, Encoding.UTF8.GetBytes(Sums.Replace('c', 'd')), Signature, TestKey));
        Assert.False(ReleaseSigning.Verify(Tag, sums, "not base64!", TestKey));
        Assert.False(ReleaseSigning.Verify(Tag, sums, Signature, ""), "no key, no trust");
    }

    [Fact]
    public void ShippedKeyMatchesTheInstaller()
    {
        // install.ps1 checks the same signature before the app exists.
        var installer = File.ReadAllText(Path.Combine(WindowsDirectory(), "install.ps1"));
        Assert.Contains($"function Get-AgentWatchReleaseKey {{ return '{ReleaseSigning.PublicKey}' }}", installer);
    }

    [Fact]
    public void InstallerCompilesTheSameEd25519Source()
    {
        var installer = File.ReadAllText(Path.Combine(WindowsDirectory(), "install.ps1")).Replace("\r\n", "\n");
        var source = File.ReadAllText(Path.Combine(WindowsDirectory(), "src", "AgentWatch.Core", "Ed25519.cs")).Replace("\r\n", "\n");
        Assert.Contains("@'\n" + source.TrimEnd('\n') + "\n'@", installer);
    }

    [Fact]
    public void ChecksumReadsOneEntryLikeTheInstaller()
    {
        Assert.Equal(new string('c', 64), ReleaseSigning.Checksum(Sums, "install.ps1"));
        Assert.Equal(new string('a', 64), ReleaseSigning.Checksum(Sums.Replace("\n", "\r\n"), "AgentWatch-win-x64.zip"));
        Assert.Null(ReleaseSigning.Checksum(Sums + new string('e', 64) + "  install.ps1\n", "install.ps1"));
        Assert.Null(ReleaseSigning.Checksum(Sums, "install.ps"));
        Assert.Null(ReleaseSigning.Checksum(new string('z', 64) + "  install.ps1\n", "install.ps1"));
        Assert.Equal(new string('c', 64), ReleaseSigning.Checksum(new string('C', 64) + " *install.ps1\n", "install.ps1"));
    }

    [Fact]
    public void TagFollowsTheReleaseWorkflow() => Assert.Equal("windows-v0.1.20", ReleaseSigning.Tag(new Version(0, 1, 20)));

    // PrepareAsync against a fake GitHub that serves one release.
    sealed class Releases(Dictionary<string, byte[]> files) : HttpMessageHandler
    {
        public readonly List<string> Asked = [];
        protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancel)
        {
            var url = request.RequestUri!.ToString();
            Asked.Add(url);
            return Task.FromResult(files.TryGetValue(url, out var body)
                ? new HttpResponseMessage(HttpStatusCode.OK) { Content = new ByteArrayContent(body) }
                : new HttpResponseMessage(HttpStatusCode.NotFound));
        }
    }

    static (Dictionary<string, byte[]> Files, string Directory) Serve(byte[] sums, string signature, byte[] installer)
    {
        var root = $"{ReleaseSigning.Download}/{Tag}/";
        var files = new Dictionary<string, byte[]>
        {
            [root + "SHA256SUMS"] = sums,
            [root + "SHA256SUMS.sig"] = Encoding.ASCII.GetBytes(signature + "\n"),
            [root + "install.ps1"] = installer,
        };
        var directory = Path.Combine(Path.GetTempPath(), "aw-update-" + Guid.NewGuid().ToString("N"));
        return (files, directory);
    }

    [Fact]
    public async Task InstallerWhoseHashIsNotInTheSignedListIsRefused()
    {
        var (files, directory) = Serve(Encoding.UTF8.GetBytes(InstallerSums), InstallerSignature, Encoding.UTF8.GetBytes("Write-Host evil"));
        var http = new HttpClient(new Releases(files));
        var error = await Assert.ThrowsAsync<UpdateRejectedException>(() => SignedUpdate.PrepareAsync(http, new Version(0, 1, 20), directory, TestKey));
        Assert.Contains("không khớp", error.Message);
        Assert.False(Directory.Exists(directory), "nothing is saved to run");
    }

    [Fact]
    public async Task ListSignedByAnotherKeyOrForAnotherTagIsRefused()
    {
        var (files, directory) = Serve(Encoding.UTF8.GetBytes(InstallerSums), InstallerSignature, Encoding.UTF8.GetBytes(FixtureInstaller));
        var http = new HttpClient(new Releases(files));
        var otherKey = Convert.ToBase64String(Hex("d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a"));
        await Assert.ThrowsAsync<UpdateRejectedException>(() => SignedUpdate.PrepareAsync(http, new Version(0, 1, 20), directory, otherKey));
        // The same signed files served under 0.1.21 do not verify for that tag.
        var moved = files.ToDictionary(pair => pair.Key.Replace(Tag, "windows-v0.1.21"), pair => pair.Value);
        await Assert.ThrowsAsync<UpdateRejectedException>(() => SignedUpdate.PrepareAsync(new HttpClient(new Releases(moved)), new Version(0, 1, 21), directory, TestKey));
        Assert.False(Directory.Exists(directory));
    }

    [Fact]
    public async Task MissingSignatureMeansNoUpdate()
    {
        var (files, directory) = Serve(Encoding.UTF8.GetBytes(InstallerSums), InstallerSignature, Encoding.UTF8.GetBytes(FixtureInstaller));
        files.Remove($"{ReleaseSigning.Download}/{Tag}/SHA256SUMS.sig");
        var handler = new Releases(files);
        await Assert.ThrowsAsync<UpdateRejectedException>(() => SignedUpdate.PrepareAsync(new HttpClient(handler), new Version(0, 1, 20), directory, TestKey));
        Assert.DoesNotContain(handler.Asked, url => url.EndsWith("install.ps1"));
    }

    [Fact]
    public async Task EmptyShippedKeyRefusesWithoutDownloading()
    {
        var handler = new Releases([]);
        var error = await Assert.ThrowsAsync<UpdateRejectedException>(() => SignedUpdate.PrepareAsync(new HttpClient(handler), new Version(0, 1, 20), Path.GetTempPath(), ""));
        Assert.Contains("chưa có khoá", error.Message);
        Assert.Empty(handler.Asked);
    }

    [Fact]
    public async Task VerifiedInstallerIsSavedForItsVersion()
    {
        var (files, directory) = Serve(Encoding.UTF8.GetBytes(InstallerSums), InstallerSignature, Encoding.UTF8.GetBytes(FixtureInstaller));
        var handler = new Releases(files);
        try
        {
            var update = await SignedUpdate.PrepareAsync(new HttpClient(handler), new Version(0, 1, 20), directory, TestKey);
            Assert.Equal(Tag, update.Tag);
            Assert.Equal(new Version(0, 1, 20), update.Version);
            Assert.Equal(Path.Combine(directory, "install-windows-v0.1.20.ps1"), update.ScriptPath);
            Assert.Equal(FixtureInstaller, File.ReadAllText(update.ScriptPath));
            Assert.All(handler.Asked, url => Assert.StartsWith($"{ReleaseSigning.Download}/{Tag}/", url));
        }
        finally { if (Directory.Exists(directory)) Directory.Delete(directory, true); }
    }

    [Fact]
    public async Task TamperedListIsRefused()
    {
        // Rewriting install.ps1's line to match other bytes breaks the signature.
        var evil = Encoding.UTF8.GetBytes("Write-Host evil\n");
        var sums = InstallerSums.Replace("e63396a55cb486cfc0607f812efd62a477621406952646e1df7a43b631adaa6b", ReleaseSigning.Sha256(evil));
        var (files, directory) = Serve(Encoding.UTF8.GetBytes(sums), InstallerSignature, evil);
        await Assert.ThrowsAsync<UpdateRejectedException>(() => SignedUpdate.PrepareAsync(new HttpClient(new Releases(files)), new Version(0, 1, 20), directory, TestKey));
        Assert.False(Directory.Exists(directory));
    }

    [Fact]
    public void UpdaterRunsTheVerifiedFileAsUtf8WithItsVersion()
    {
        var update = new PreparedUpdate(new Version(0, 1, 20), Tag, @"C:\Users\O'Neil\AppData\Local\AgentWatch\updates\install-windows-v0.1.20.ps1");
        var command = ReleaseCheck.UpdaterCommand(update);
        Assert.DoesNotContain('"', command); // passed inside -Command "..." to powershell.exe
        Assert.Contains(@"ReadAllText('C:\Users\O''Neil\AppData\Local\AgentWatch\updates\install-windows-v0.1.20.ps1', [Text.Encoding]::UTF8)", command);
        Assert.Contains("-ReleaseVersion '0.1.20'", command);
        Assert.DoesNotContain("irm ", command);
        Assert.DoesNotContain("/main/", command);
        Assert.Contains("Read-Host", command);
    }

    static string WindowsDirectory()
    {
        for (var directory = new DirectoryInfo(AppContext.BaseDirectory); directory is not null; directory = directory.Parent)
            if (File.Exists(Path.Combine(directory.FullName, "AgentWatch.Windows.sln"))) return directory.FullName;
        throw new InvalidOperationException("windows/ not found");
    }
}
