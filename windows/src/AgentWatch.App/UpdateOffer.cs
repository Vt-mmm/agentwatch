using System.Diagnostics;
using System.Net.Http;
using System.Windows;
using System.Windows.Threading;

namespace AgentWatch.App;

// A newer Agent Watch is said in a dialog, not left for the member to find:
// asked 30 seconds after start and then every hour. "Later" asks again at the
// next hourly check. Updating runs the installer packaged with this app in a
// visible PowerShell window; it verifies the release, closes this app and
// opens the new one. A release without our signature is refused, said once.
sealed class UpdateOffer
{
    static readonly HttpClient Http = new() { Timeout = TimeSpan.FromSeconds(20) };
    readonly Window owner;
    readonly DispatcherTimer timer = new() { Interval = TimeSpan.FromSeconds(30) };
    bool asking;
    Version? refused;

    public UpdateOffer(Window owner)
    {
        this.owner = owner;
        Http.DefaultRequestHeaders.UserAgent.ParseAdd("AgentWatch-Windows-update-check");
        timer.Tick += async (_, _) => { timer.Interval = ReleaseCheck.Every; await CheckAsync(); };
        timer.Start();
    }

    async Task CheckAsync()
    {
        if (asking) return;
        var installed = ReleaseCheck.Installed();
        if (await ReleaseCheck.CheckAsync(Http, installed, ReleaseManifest.PinnedKey) is not { } offer) return;
        if (asking || !offer.Trusted && offer.Version == refused) return;
        var latest = offer.Version;
        asking = true;
        try
        {
            if (!offer.Trusted)
            {
                refused = latest;
                Show($"Bản {latest} trên mạng không đúng chữ ký của Agent Watch nên không được cài.\n\nMáy vẫn dùng bản {installed} như cũ. Hãy báo quản trị viên.",
                    "Agent Watch — Không cài bản mới", MessageBoxButton.OK, MessageBoxImage.Warning);
                return;
            }
            var text = $"Có bản Agent Watch mới: {latest} (máy đang dùng {installed}).\n\n"
                + "Cập nhật ngay sẽ đóng Agent Watch và các phiên Piagent công ty đang mở, cài bản mới rồi mở lại. "
                + "Nên cập nhật khi không có cuộc trò chuyện công ty đang chạy.\n\nChọn No để được nhắc lại sau 1 giờ.";
            var answer = Show(text, "Agent Watch — Có bản mới", MessageBoxButton.YesNo, MessageBoxImage.Information);
            if (answer == MessageBoxResult.Yes) Install(latest);
        }
        finally { asking = false; }
    }

    MessageBoxResult Show(string text, string title, MessageBoxButton buttons, MessageBoxImage image)
    {
        var preset = buttons == MessageBoxButton.YesNo ? MessageBoxResult.Yes : MessageBoxResult.OK;
        return owner.IsVisible
            ? MessageBox.Show(owner, text, title, buttons, image, preset)
            : MessageBox.Show(text, title, buttons, image, preset, MessageBoxOptions.DefaultDesktopOnly);
    }

    static void Install(Version version)
    {
        var app = AppContext.BaseDirectory;
        try
        {
            Process.Start(new ProcessStartInfo("powershell.exe", $"-NoProfile -ExecutionPolicy Bypass -Command \"{ReleaseCheck.UpdaterCommand(app, version)}\"")
                // Not the app's own folder, which the installer renames.
                { UseShellExecute = true, WorkingDirectory = Environment.SystemDirectory });
        }
        catch (Exception error)
        {
            MessageBox.Show($"Chưa mở được trình cập nhật: {error.Message}\n\nChạy lệnh sau trong PowerShell:\n{ReleaseCheck.InstallCommand(app, version)}",
                "Agent Watch", MessageBoxButton.OK, MessageBoxImage.Warning);
        }
    }
}
