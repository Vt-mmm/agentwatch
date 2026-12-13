# Per-user install/update. Compatible with Windows PowerShell 5.1 and PowerShell 7.
# Nothing is installed unless the release's SHA256SUMS carries a valid Ed25519
# signature from the release key below (SEC1 T7). Agent Watch runs this file
# from the release's own tag with -ReleaseVersion, after checking it itself.
param([switch]$NoLaunch, [string]$ReleaseVersion)

# Base64 of the 32-byte Ed25519 release public key; the same value as
# ReleaseSigning.PublicKey in AgentWatch.Core (tests compare them). Empty until
# the release key is generated at deployment: an empty key installs nothing.
function Get-AgentWatchReleaseKey { return '' }

# SHA-1 thumbprint of the Authenticode certificate that signs AgentWatchApp.exe
# and agentwatch.exe. Empty until a code-signing certificate is bought; once
# set, unsigned or differently signed programs are refused.
function Get-AgentWatchAuthenticodeThumbprint { return '' }

function Initialize-AgentWatchEd25519 {
    if ('AgentWatch.Ed25519' -as [type]) { return }
    # The same file as windows/src/AgentWatch.Core/Ed25519.cs (tests compare them).
    $source = @'
// Ed25519 signature verification (RFC 8032, section 5.1.7), verify only.
// .NET 8 and .NET Framework have no Ed25519, and install.ps1 must check the
// release signature before the app exists, so install.ps1 compiles this exact
// file with Add-Type (tests compare the two copies). Keep it to C# 5 syntax:
// Windows PowerShell 5.1 compiles with the .NET Framework C# 5 compiler.
// Not constant time: it only handles public data (key, message, signature).
using System;
using System.Numerics;
using System.Security.Cryptography;

namespace AgentWatch
{
    public static class Ed25519
    {
        static readonly BigInteger P = BigInteger.Pow(2, 255) - 19;
        static readonly BigInteger L = BigInteger.Pow(2, 252) + BigInteger.Parse("27742317777372353535851937790883648493");
        static readonly BigInteger D = Mod(-121665 * Inverse(121666));
        static readonly BigInteger SqrtM1 = BigInteger.ModPow(2, (P - 1) / 4, P);
        static readonly BigInteger[] B = BasePoint();

        public static bool Verify(byte[] publicKey, byte[] message, byte[] signature)
        {
            if (publicKey == null || message == null || signature == null) return false;
            if (publicKey.Length != 32 || signature.Length != 64) return false;
            BigInteger[] a = Decompress(publicKey, 0);
            if (a.Length == 0) return false;
            BigInteger[] r = Decompress(signature, 0);
            if (r.Length == 0) return false;
            BigInteger s = FromLittleEndian(signature, 32, 32);
            if (s >= L) return false;
            byte[] input = new byte[64 + message.Length];
            Buffer.BlockCopy(signature, 0, input, 0, 32);
            Buffer.BlockCopy(publicKey, 0, input, 32, 32);
            Buffer.BlockCopy(message, 0, input, 64, message.Length);
            byte[] digest;
            using (SHA512 sha = SHA512.Create()) { digest = sha.ComputeHash(input); }
            BigInteger h = FromLittleEndian(digest, 0, 64) % L;
            return Equal(Multiply(s, B), Add(r, Multiply(h, a)));
        }

        static BigInteger Mod(BigInteger value)
        {
            BigInteger result = value % P;
            return result.Sign < 0 ? result + P : result;
        }

        static BigInteger Inverse(BigInteger value) { return BigInteger.ModPow(Mod(value), P - 2, P); }

        static BigInteger FromLittleEndian(byte[] bytes, int offset, int count)
        {
            byte[] copy = new byte[count + 1]; // trailing zero keeps it unsigned
            Buffer.BlockCopy(bytes, offset, copy, 0, count);
            return new BigInteger(copy);
        }

        static BigInteger[] BasePoint()
        {
            BigInteger y = Mod(4 * Inverse(5));
            BigInteger x = RecoverX(y, 0);
            return new BigInteger[] { x, y, BigInteger.One, Mod(x * y) };
        }

        // Points in extended coordinates (X, Y, Z, T), x = X/Z, y = Y/Z, xy = T/Z.
        static BigInteger[] Add(BigInteger[] p, BigInteger[] q)
        {
            BigInteger a = Mod((p[1] - p[0]) * (q[1] - q[0]));
            BigInteger b = Mod((p[1] + p[0]) * (q[1] + q[0]));
            BigInteger c = Mod(2 * p[3] * q[3] * D);
            BigInteger d = Mod(2 * p[2] * q[2]);
            BigInteger e = b - a, f = d - c, g = d + c, h = b + a;
            return new BigInteger[] { Mod(e * f), Mod(g * h), Mod(f * g), Mod(e * h) };
        }

        static BigInteger[] Multiply(BigInteger scalar, BigInteger[] point)
        {
            BigInteger[] result = new BigInteger[] { BigInteger.Zero, BigInteger.One, BigInteger.One, BigInteger.Zero };
            BigInteger[] addend = point;
            while (scalar.Sign > 0)
            {
                if (!scalar.IsEven) result = Add(result, addend);
                addend = Add(addend, addend);
                scalar = scalar >> 1;
            }
            return result;
        }

        static bool Equal(BigInteger[] p, BigInteger[] q)
        {
            return Mod(p[0] * q[2] - q[0] * p[2]).IsZero && Mod(p[1] * q[2] - q[1] * p[2]).IsZero;
        }

        static BigInteger RecoverX(BigInteger y, int sign)
        {
            if (y >= P) return BigInteger.MinusOne;
            BigInteger x2 = Mod((y * y - 1) * Inverse(D * y * y + 1));
            if (x2.IsZero) return sign == 0 ? BigInteger.Zero : BigInteger.MinusOne;
            BigInteger x = BigInteger.ModPow(x2, (P + 3) / 8, P);
            if (!Mod(x * x - x2).IsZero) x = Mod(x * SqrtM1);
            if (!Mod(x * x - x2).IsZero) return BigInteger.MinusOne;
            if ((x.IsEven ? 0 : 1) != sign) x = P - x;
            return x;
        }

        static BigInteger[] Decompress(byte[] bytes, int offset)
        {
            byte[] copy = new byte[32];
            Buffer.BlockCopy(bytes, offset, copy, 0, 32);
            int sign = copy[31] >> 7;
            copy[31] &= 0x7f;
            BigInteger y = FromLittleEndian(copy, 0, 32);
            BigInteger x = RecoverX(y, sign);
            if (x.Sign < 0) return new BigInteger[0]; // not a point (no nulls: nullable-clean for net8)
            return new BigInteger[] { x, y, BigInteger.One, Mod(x * y) };
        }
    }
}
'@
    if ($PSVersionTable.PSEdition -eq 'Core') { Add-Type -TypeDefinition $source }
    else { Add-Type -TypeDefinition $source -ReferencedAssemblies System.Numerics }
}

# True only for a valid signature by the release key over
# "agentwatch-windows-release`n<tag>`n" + the SHA256SUMS bytes.
function Test-AgentWatchReleaseSignature([string]$Tag, [byte[]]$Sums, [string]$SignatureText, [string]$PublicKey) {
    if (-not $PublicKey -or -not $SignatureText) { return $false }
    try {
        $key = [Convert]::FromBase64String($PublicKey)
        $signature = [Convert]::FromBase64String($SignatureText.Trim())
    } catch { return $false }
    if ($key.Length -ne 32 -or $signature.Length -ne 64) { return $false }
    Initialize-AgentWatchEd25519
    $prefix = [Text.Encoding]::UTF8.GetBytes("agentwatch-windows-release`n$Tag`n")
    $message = New-Object byte[] ($prefix.Length + $Sums.Length)
    [Array]::Copy($prefix, 0, $message, 0, $prefix.Length)
    [Array]::Copy($Sums, 0, $message, $prefix.Length, $Sums.Length)
    return [AgentWatch.Ed25519]::Verify($key, $message, $signature)
}

function Test-AgentWatchAuthenticode([string]$Folder, [string]$Thumbprint) {
    if (-not $Thumbprint) { return }
    foreach ($file in @('AgentWatchApp.exe', 'agentwatch.exe')) {
        $signature = Get-AuthenticodeSignature (Join-Path $Folder $file)
        if ($signature.Status -ne 'Valid' -or -not $signature.SignerCertificate -or
            $signature.SignerCertificate.Thumbprint -ne $Thumbprint.ToUpperInvariant()) {
            throw "$file is not signed with the Agent Watch certificate. The installed app has not been changed."
        }
    }
}
function Get-AgentWatchRid([string]$NativeArchitecture = [Environment]::GetEnvironmentVariable('PROCESSOR_ARCHITECTURE', 'Machine')) {
    # A 32-bit or emulated PowerShell must still install for the native OS.
    $architecture = if ($NativeArchitecture) { $NativeArchitecture } elseif ($env:PROCESSOR_ARCHITEW6432) { $env:PROCESSOR_ARCHITEW6432 } else { $env:PROCESSOR_ARCHITECTURE }
    switch ($architecture) {
        'ARM64' { return 'win-arm64' }
        'AMD64' { return 'win-x64' }
        default { throw 'Agent Watch requires 64-bit Windows (x64 or ARM64).' }
    }
}

function Get-AgentWatchChecksum($Lines, [string]$AssetName) {
    $entries = @($Lines | Where-Object { $_ -match ('^([a-fA-F0-9]{64})\s+\*?' + [regex]::Escape($AssetName) + '$') })
    if ($entries.Count -ne 1) { throw "Missing or ambiguous SHA256SUMS entry for $AssetName." }
    return ($entries[0] -split '\s+')[0].ToLowerInvariant()
}

function Test-AgentWatchCli([string]$File) {
    & $File --version
    if ($LASTEXITCODE -ne 0) { throw 'The installed CLI failed its startup check.' }
}

function New-AgentWatchShortcut([string]$App) {
    $shell = New-Object -ComObject WScript.Shell
    $link = $shell.CreateShortcut((Join-Path ([Environment]::GetFolderPath('Programs')) 'Agent Watch.lnk'))
    $link.TargetPath = Join-Path $App 'AgentWatchApp.exe'
    $link.WorkingDirectory = $App
    $link.Save()
}

function Invoke-AgentWatchFetch([string]$Url, [string]$OutFile) {
    # curl.exe (in Windows since 10 1803) continues a partial file; it aborts
    # a stalled transfer (< 1 KB/s for 60 s) instead of a fixed total timeout.
    $curl = Get-Command curl.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($curl) {
        & $curl.Source --fail --location --silent --show-error --connect-timeout 30 --speed-limit 1024 --speed-time 60 --continue-at - --output $OutFile $Url
        if ($LASTEXITCODE -eq 0) { return }
        # 22 (HTTP error, e.g. 416) and 33 (no range support): start over next time.
        if ($LASTEXITCODE -in 22, 33) { Remove-Item $OutFile -Force -ErrorAction SilentlyContinue }
        # 35: Schannel refused the TLS setup (revocation check on some networks).
        if ($LASTEXITCODE -ne 35) { throw "curl.exe exited with $LASTEXITCODE." }
    }
    Remove-Item $OutFile -Force -ErrorAction SilentlyContinue
    Invoke-WebRequest $Url -UseBasicParsing -TimeoutSec 300 -OutFile $OutFile
}

function Save-AgentWatchDownload([string]$Url, [string]$OutFile, [int]$Attempts = 5, [int]$DelaySeconds = 3) {
    # Member networks reset long GitHub downloads mid-way ("An existing
    # connection was forcibly closed"). Retry and keep what already arrived.
    for ($attempt = 1; ; $attempt++) {
        try { Invoke-AgentWatchFetch $Url $OutFile; return } catch {
            if ($attempt -ge $Attempts) {
                throw "Download failed $Attempts times: $($_.Exception.Message) Check the network, VPN or antivirus web filter, then run the command again. The installed app has not been changed."
            }
            Write-Host "Download interrupted ($attempt/$Attempts): $($_.Exception.Message) Retrying..."
            Start-Sleep -Seconds ($DelaySeconds * $attempt)
        }
    }
}

function Install-AgentWatch([switch]$NoLaunch, [string]$ReleaseVersion) {
    $ErrorActionPreference = 'Stop'
    $ProgressPreference = 'SilentlyContinue'
    if ($env:OS -ne 'Windows_NT') { throw 'Run this installer in Windows PowerShell.' }
    if ($ReleaseVersion -and $ReleaseVersion -notmatch '^\d+\.\d+\.\d+$') { throw "Not a release version: $ReleaseVersion" }
    $releaseKey = Get-AgentWatchReleaseKey
    if (-not $releaseKey) { throw 'This installer has no release signing key, so it cannot check a release. The installed app has not been changed.' }
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    $rid = Get-AgentWatchRid
    $root = Join-Path $env:LOCALAPPDATA 'AgentWatch'
    New-Item -ItemType Directory -Force $root | Out-Null
    # A file lock is shared across PowerShell versions and sessions for this user.
    try { $lock = [IO.File]::Open((Join-Path $root 'install.lock'), 'OpenOrCreate', 'ReadWrite', 'None') }
    catch { throw 'Another Agent Watch installation is running. Wait and try again.' }
    $work = Join-Path $root ('install-' + [guid]::NewGuid().ToString('N'))
    $app = Join-Path $root 'app'
    $backup = Join-Path $root 'app.previous'
    $swapped = $false
    try {
        # Recover an interrupted directory swap before attempting a new download.
        if ((Test-Path $backup) -and -not (Test-Path $app)) { Move-Item $backup $app }
        New-Item -ItemType Directory $work | Out-Null
        $download = 'https://github.com/Vt-mmm/agentwatch/releases/download'
        $assetName = "AgentWatch-$rid.zip"
        try {
            if ($ReleaseVersion) { $tag = "windows-v$ReleaseVersion" } else {
                $props = [xml](Invoke-WebRequest -UseBasicParsing 'https://raw.githubusercontent.com/Vt-mmm/agentwatch/main/windows/Directory.Build.props' -TimeoutSec 60).Content
                $tag = 'windows-v' + $props.SelectSingleNode('//Version').InnerText
            }
            # A tag pushed before its assets exist falls back to the release API quickly.
            Save-AgentWatchDownload "$download/$tag/SHA256SUMS" "$work/SHA256SUMS" -Attempts 2
            Save-AgentWatchDownload "$download/$tag/SHA256SUMS.sig" "$work/SHA256SUMS.sig" -Attempts 2
            $zipUrl = "$download/$tag/$assetName"
        } catch {
            # A pinned version is installed exactly or not at all.
            if ($ReleaseVersion) { throw }
            $releases = Invoke-RestMethod 'https://api.github.com/repos/Vt-mmm/agentwatch/releases?per_page=100' -TimeoutSec 60
            $release = $releases | Where-Object { $_.tag_name -match '^windows-v\d+\.\d+\.\d+$' -and -not $_.draft -and -not $_.prerelease } | Select-Object -First 1
            if (-not $release) { throw 'Chưa có bản Agent Watch cho Windows.' }
            $zip = @($release.assets | Where-Object { $_.name -ceq $assetName })
            $sums = @($release.assets | Where-Object { $_.name -ceq 'SHA256SUMS' })
            $sumsSignature = @($release.assets | Where-Object { $_.name -ceq 'SHA256SUMS.sig' })
            if ($zip.Count -ne 1 -or $sums.Count -ne 1 -or $sumsSignature.Count -ne 1) { throw "Release $($release.tag_name) is incomplete or unsigned for $rid. Try again after the release finishes." }
            $tag = $release.tag_name
            $zipUrl = $zip[0].browser_download_url
            Save-AgentWatchDownload $sums[0].browser_download_url "$work/SHA256SUMS"
            Save-AgentWatchDownload $sumsSignature[0].browser_download_url "$work/SHA256SUMS.sig"
        }
        # The list must be signed for this very tag before anything it names is trusted.
        if (-not (Test-AgentWatchReleaseSignature $tag ([IO.File]::ReadAllBytes("$work/SHA256SUMS")) ([IO.File]::ReadAllText("$work/SHA256SUMS.sig")) $releaseKey)) {
            throw "The SHA256SUMS signature of $tag is missing or invalid. The installed app has not been changed."
        }
        Write-Host "Downloading Agent Watch $tag..."
        Save-AgentWatchDownload $zipUrl "$work/app.zip"
        $expected = Get-AgentWatchChecksum (Get-Content "$work/SHA256SUMS") $assetName
        if ((Get-FileHash "$work/app.zip" -Algorithm SHA256).Hash.ToLowerInvariant() -ne $expected) { throw 'Download checksum mismatch. The installed app has not been changed.' }
        $staged = Join-Path $work 'app'
        Expand-Archive "$work/app.zip" -DestinationPath $staged
        foreach ($file in @('AgentWatchApp.exe', 'AgentWatchApp.dll', 'agentwatch.exe', 'agentwatch.dll')) {
            if (-not (Test-Path (Join-Path $staged $file) -PathType Leaf)) { throw "Release is missing $file. The installed app has not been changed." }
        }
        Test-AgentWatchAuthenticode $staged (Get-AgentWatchAuthenticodeThumbprint)
        if (Test-Path $backup) { Remove-Item $backup -Recurse -Force }
        # Only stop processes running from this installation. Wait for DLL
        # handles to close and retry the rename, retaining the recoverable copy.
        for ($attempt = 1; Test-Path $app; $attempt++) {
            $prefix = $app + [IO.Path]::DirectorySeparatorChar
            $running = @(Get-Process -ErrorAction SilentlyContinue | Where-Object {
                $_.Path -and $_.Path.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase) })
            if ($running.Count) { Write-Host 'Closing Agent Watch and its company sessions for the update. Reopen Piagent after installation.' }
            $running | Stop-Process -Force -ErrorAction SilentlyContinue
            $running | Wait-Process -Timeout 5 -ErrorAction SilentlyContinue
            try { Move-Item $app $backup; break } catch {
                if ($attempt -ge 6) { throw "Agent Watch is still in use. Close it and its Piagent sessions, then retry. $($_.Exception.Message)" }
                Start-Sleep -Seconds 1
            }
        }
        try {
            Move-Item $staged $app
            $swapped = $true
            Test-AgentWatchCli (Join-Path $app 'agentwatch.exe')
        } catch {
            if ($swapped -and (Test-Path $app)) { Remove-Item $app -Recurse -Force }
            if (Test-Path $backup) { Move-Item $backup $app }
            throw
        }
        # App deployment succeeded. Shortcut failures must not roll back a running app.
        New-AgentWatchShortcut $app
        if (-not $NoLaunch -and $env:AGENTWATCH_NO_LAUNCH -ne "1") { Start-Process (Join-Path $app 'AgentWatchApp.exe') }
        Write-Host "Installed $tag in $app. Your Studio connections are preserved."
    } finally {
        if (Test-Path $work) { Remove-Item $work -Recurse -Force -ErrorAction SilentlyContinue }
        $lock.Dispose()
    }
}

Install-AgentWatch -NoLaunch:$NoLaunch -ReleaseVersion $ReleaseVersion
