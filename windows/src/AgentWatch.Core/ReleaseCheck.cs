using System.Reflection;
using System.Xml.Linq;

namespace AgentWatch;

// Is a newer Agent Watch for Windows published? The installer installs the
// version named in windows/Directory.Build.props on main, so the app reads
// the same file. Releases ship several times a day: the app asks every hour.
public static class ReleaseCheck
{
    // Only says which version is newest. What runs is never taken from main:
    // SignedUpdate fetches that release's own install.ps1 by tag and checks it
    // against the Ed25519-signed SHA256SUMS first (SEC1 T7).
    public static readonly Uri Feed = new("https://raw.githubusercontent.com/Vt-mmm/agentwatch/main/windows/Directory.Build.props");
    // Shown when the dialog cannot start PowerShell; the installer checks the
    // release signature itself before it replaces anything.
    public const string InstallCommand = "irm https://raw.githubusercontent.com/Vt-mmm/agentwatch/main/windows/install.ps1 | iex";

    // What the update dialog runs: the verified installer of that release,
    // read as UTF-8 (Windows PowerShell 5.1 reads a BOM-less -File as ANSI)
    // and pinned to its version. A failed update keeps its window open with
    // the reason, instead of closing before the member can read it.
    public static string UpdaterCommand(PreparedUpdate update)
    {
        var path = update.ScriptPath.Replace("'", "''");
        var version = $"{update.Version.Major}.{update.Version.Minor}.{update.Version.Build}";
        return "try { & ([scriptblock]::Create([IO.File]::ReadAllText('" + path + "', [Text.Encoding]::UTF8))) -ReleaseVersion '" + version + "' } "
            + "catch { Write-Host $_.Exception.Message -ForegroundColor Red; "
            + "Write-Host 'Chưa cập nhật được. Agent Watch đang dùng vẫn giữ nguyên; thử lại sau hoặc chạy lại lệnh cài.'; Read-Host 'Nhấn Enter để đóng' }";
    }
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

    public static async Task<Version?> LatestAsync(HttpClient http, CancellationToken cancel = default)
    {
        try
        {
            using var response = await http.GetAsync(Feed, cancel);
            if (!response.IsSuccessStatusCode) return null;
            var body = await response.Content.ReadAsStringAsync(cancel);
            return body.Length > 16_384 ? null : Parse(body);
        }
        catch (Exception error) when (error is HttpRequestException or TaskCanceledException) { return null; }
    }
}
