using System.Net;
using System.Security.Cryptography;
using System.Text;
using AgentWatch;
using Xunit;

namespace AgentWatch.Tests;

public sealed class ReleaseManifestTests : IDisposable
{
    static readonly Version V7 = new(0, 1, 7);
    readonly RSA key = RSA.Create(3072);
    readonly RSA stranger = RSA.Create(3072);

    public void Dispose() { key.Dispose(); stranger.Dispose(); }

    string Pinned => Convert.ToBase64String(key.ExportParameters(false).Modulus!);
    static byte[] Manifest(string version = "0.1.7", string product = "agentwatch-windows") =>
        Encoding.UTF8.GetBytes($$"""{"product":"{{product}}","version":"{{version}}","files":[]}""");
    static string Sign(byte[] data, RSA signer) => Convert.ToBase64String(signer.SignData(data, HashAlgorithmName.SHA256, RSASignaturePadding.Pkcs1)) + "\n";

    [Fact]
    public void AcceptsOurSignature() => Assert.Equal(V7, ReleaseManifest.Verify(Manifest(), Sign(Manifest(), key), V7, Pinned).Version);

    [Fact]
    public void RefusesAChangedManifest() =>
        Assert.Throws<ReleaseRejectedException>(() => ReleaseManifest.Verify(Manifest("0.1.8"), Sign(Manifest(), key), new Version(0, 1, 8), Pinned));

    [Fact]
    public void RefusesAnotherKey() => Assert.Throws<ReleaseRejectedException>(() => ReleaseManifest.Verify(Manifest(), Sign(Manifest(), stranger), V7, Pinned));

    // A real, signed older release offered under a newer number.
    [Fact]
    public void RefusesAReleaseSignedForAnotherVersionOrProduct()
    {
        Assert.Throws<ReleaseRejectedException>(() => ReleaseManifest.Verify(Manifest("0.1.6"), Sign(Manifest("0.1.6"), key), V7, Pinned));
        Assert.Throws<ReleaseRejectedException>(() => ReleaseManifest.Verify(Manifest(product: "other"), Sign(Manifest(product: "other"), key), V7, Pinned));
    }

    [Theory]
    [InlineData("")]
    [InlineData("AAAA")]
    [InlineData("not base64!")]
    public void RefusesABrokenSignature(string signature) => Assert.Throws<ReleaseRejectedException>(() => ReleaseManifest.Verify(Manifest(), signature, V7, Pinned));

    [Theory]
    [InlineData("[]")]
    [InlineData("{}")]
    [InlineData("{\"product\":1}")]
    [InlineData("not json")]
    public void RefusesAnUnreadableManifest(string text)
    {
        var data = Encoding.UTF8.GetBytes(text);
        Assert.Throws<ReleaseRejectedException>(() => ReleaseManifest.Verify(data, Sign(data, key), V7, Pinned));
    }

    [Fact]
    public void NothingVerifiesWithoutAReleaseKey() => Assert.Throws<ReleaseRejectedException>(() => ReleaseManifest.Verify(Manifest(), Sign(Manifest(), key), V7, "NOT-SET"));

    [Fact]
    public void TheAppAndTheInstallerCarryTheSameKey()
    {
        var folder = new DirectoryInfo(AppContext.BaseDirectory);
        while (!File.Exists(Path.Combine(folder.FullName, "install.ps1"))) folder = folder.Parent!;
        Assert.Contains($"function Get-AgentWatchReleaseKey {{ return '{ReleaseManifest.PinnedKey}' }}", File.ReadAllText(Path.Combine(folder.FullName, "install.ps1")));
    }

    sealed class Web(Func<string, byte[]?> files) : HttpMessageHandler
    {
        protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancel) =>
            Task.FromResult(files(request.RequestUri!.ToString()) is { } body
                ? new HttpResponseMessage(HttpStatusCode.OK) { Content = new ByteArrayContent(body) }
                : new HttpResponseMessage(HttpStatusCode.NotFound));
    }

    Task<ReleaseOffer?> Check(string installed, byte[]? manifest, string signature, string latest = "0.1.7")
    {
        var http = new HttpClient(new Web(url => url switch
        {
            _ when url == ReleaseCheck.Feed.ToString() => Encoding.UTF8.GetBytes($"<Project><PropertyGroup><Version>{latest}</Version></PropertyGroup></Project>"),
            _ when url == $"{ReleaseCheck.Downloads}/windows-v{latest}/release.json" => manifest,
            _ when url == $"{ReleaseCheck.Downloads}/windows-v{latest}/release.json.sig" => Encoding.UTF8.GetBytes(signature),
            _ => null,
        }));
        return ReleaseCheck.CheckAsync(http, Version.Parse(installed), Pinned);
    }

    [Fact]
    public async Task OffersASignedNewerRelease() => Assert.Equal(new ReleaseOffer(V7, true), await Check("0.1.6", Manifest(), Sign(Manifest(), key)));

    [Fact]
    public async Task SaysWhenANewerReleaseIsNotOurs() => Assert.Equal(new ReleaseOffer(V7, false), await Check("0.1.6", Manifest(), Sign(Manifest(), stranger)));

    [Fact]
    public async Task NeverOffersAnOlderOrTheSameRelease()
    {
        Assert.Null(await Check("0.1.7", Manifest(), Sign(Manifest(), key)));
        Assert.Null(await Check("0.1.8", Manifest(), Sign(Manifest(), key)));
    }

    [Fact]
    public async Task StaysQuietWhileTheReleaseIsNotThereOrTheNetworkFails()
    {
        Assert.Null(await Check("0.1.6", null, ""));
        var offline = new HttpClient(new Web(_ => throw new HttpRequestException("reset")));
        Assert.Null(await ReleaseCheck.CheckAsync(offline, new Version(0, 1, 6), Pinned));
    }
}
