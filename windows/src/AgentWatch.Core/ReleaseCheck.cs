using System.Reflection;
using System.Text;
using System.Xml.Linq;

namespace AgentWatch;

// A newer release: Trusted when its manifest carries our signature.
public sealed record ReleaseOffer(Version Version, bool Trusted);

// Is a newer Agent Watch for Windows published? windows/Directory.Build.props
// on main names the latest version, and only that: the release itself counts
// once its signed manifest says the same version. Releases ship several times
// a day: the app asks every hour.
public static class ReleaseCheck
{
    public static readonly Uri Feed = new("https://raw.githubusercontent.com/Vt-mmm/agentwatch/main/windows/Directory.Build.props");
    public const string Downloads = "https://github.com/Vt-mmm/agentwatch/releases/download";

    // The scripts packaged with this app (never downloaded to be run). The
    // text is read as UTF-8 here: Windows PowerShell 5.1 reads a script file
    // without a BOM as ANSI, and a machine policy may refuse script files.
    static string SetupFolder(string app) => Path.Combine(app, "setup").Replace("'", "''");

    public static string InstallCommand(string app, Version version) =>
        $"& ([scriptblock]::Create([IO.File]::ReadAllText('{SetupFolder(app)}{Path.DirectorySeparatorChar}install.ps1'))) -ReleaseVersion {version.ToString(3)}";

    // What the update dialog runs: a failed update keeps its window open with
    // the reason, instead of closing before the member can read it.
    public static string UpdaterCommand(string app, Version version) => "try { " + InstallCommand(app, version) + " } catch { Write-Host $_.Exception.Message -ForegroundColor Red; "
        + "Write-Host 'Chưa cập nhật được. Agent Watch đang dùng vẫn giữ nguyên; thử lại sau hoặc chạy lại lệnh cài.'; Read-Host 'Nhấn Enter để đóng' }";

    // The full guided setup (WSL, Ubuntu, Piagent), for the member to paste.
    public static string SetupCommand(string app) =>
        $"$env:AGENTWATCH_SETUP_BASE='{SetupFolder(app)}'; iex ([IO.File]::ReadAllText($env:AGENTWATCH_SETUP_BASE+'{Path.DirectorySeparatorChar}setup.ps1'))";

    public static readonly TimeSpan Every = TimeSpan.FromHours(1);

    public static Version? Installed(Assembly? assembly = null)
    {
        var version = (assembly ?? Assembly.GetEntryAssembly())?.GetName().Version;
        return version is null ? null : new Version(version.Major, version.Minor, Math.Max(0, version.Build));
    }

    // Only a plain x.y.z from the <Version> element counts; anything else is no answer.
    public static Version? Parse(string props)
    {
        try
        {
            var text = XDocument.Parse(props).Descendants("Version").FirstOrDefault()?.Value.Trim();
            if (text is null || text.Length > 32 || text.Count(c => c == '.') != 2 || !text.All(c => char.IsAsciiDigit(c) || c == '.')) return null;
            return Version.TryParse(text, out var version) ? version : null;
        }
        catch (System.Xml.XmlException) { return null; }
    }

    public static Version? Newer(Version? latest, Version? installed) => latest is not null && installed is not null && latest > installed ? latest : null;

    // null: nothing newer, or no answer (offline, files not there yet); asked again in an hour.
    public static async Task<ReleaseOffer?> CheckAsync(HttpClient http, Version? installed, string key, CancellationToken cancel = default)
    {
        try
        {
            if (await GetAsync(http, Feed, cancel) is not { } props || Newer(Parse(Encoding.UTF8.GetString(props)), installed) is not { } version) return null;
            var release = $"{Downloads}/windows-v{version.ToString(3)}/";
            if (await GetAsync(http, new Uri(release + ReleaseManifest.FileName), cancel) is not { } manifest) return null;
            if (await GetAsync(http, new Uri(release + ReleaseManifest.SignatureName), cancel) is not { } signature) return null;
            try { ReleaseManifest.Verify(manifest, Encoding.UTF8.GetString(signature), version, key); return new ReleaseOffer(version, true); }
            catch (ReleaseRejectedException) { return new ReleaseOffer(version, false); }
        }
        catch (Exception error) when (error is HttpRequestException or TaskCanceledException or IOException) { return null; }
    }

    static async Task<byte[]?> GetAsync(HttpClient http, Uri url, CancellationToken cancel)
    {
        using var response = await http.GetAsync(url, cancel);
        if (!response.IsSuccessStatusCode) return null;
        var body = await response.Content.ReadAsByteArrayAsync(cancel);
        return body.Length > ReleaseManifest.MaxBytes ? null : body;
    }
}
