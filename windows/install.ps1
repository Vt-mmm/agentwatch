# Per-user install/update. Compatible with Windows PowerShell 5.1 and PowerShell 7.
# Nothing is installed before the release's signed manifest and the download's
# digest check out. The app runs its own packaged copy of this file to update;
# only a first install trusts the copy downloaded from GitHub.
param([switch]$NoLaunch, [string]$ReleaseVersion)

# Written by scripts/windows-release.py keygen; the same text as release-public-key.txt.
function Get-AgentWatchReleaseKey { return 'NOT-SET' }

function Get-AgentWatchRid([string]$NativeArchitecture = [Environment]::GetEnvironmentVariable('PROCESSOR_ARCHITECTURE', 'Machine')) {
    # A 32-bit or emulated PowerShell must still install for the native OS.
    $architecture = if ($NativeArchitecture) { $NativeArchitecture } elseif ($env:PROCESSOR_ARCHITEW6432) { $env:PROCESSOR_ARCHITEW6432 } else { $env:PROCESSOR_ARCHITECTURE }
    switch ($architecture) {
        'ARM64' { return 'win-arm64' }
        'AMD64' { return 'win-x64' }
        default { throw 'Agent Watch requires 64-bit Windows (x64 or ARM64).' }
    }
}

# The signature covers the exact bytes and is checked before any field is read.
# RSA PKCS#1 with SHA-256: verified by .NET Framework 4.6+ (every Windows 10
# and 11) and by .NET, with nothing to install.
function Test-AgentWatchSignature([byte[]]$Data, [string]$Signature) {
    $rsa = New-Object Security.Cryptography.RSACryptoServiceProvider
    try {
        $rsa.PersistKeyInCsp = $false
        $key = New-Object Security.Cryptography.RSAParameters
        $key.Modulus = [Convert]::FromBase64String((Get-AgentWatchReleaseKey))
        $key.Exponent = [byte[]](1, 0, 1)
        $rsa.ImportParameters($key)
        return $rsa.VerifyData($Data, [Convert]::FromBase64String($Signature.Trim()), [Security.Cryptography.HashAlgorithmName]::SHA256, [Security.Cryptography.RSASignaturePadding]::Pkcs1)
    } catch { return $false } finally { $rsa.Dispose() }
}

function Read-AgentWatchManifest([string]$File, [string]$SignatureFile, [string]$ExpectedVersion) {
    $bytes = [IO.File]::ReadAllBytes($File)
    if (-not (Test-AgentWatchSignature $bytes ([IO.File]::ReadAllText($SignatureFile)))) {
        throw 'Bản tải về không đúng chữ ký của Agent Watch (signature mismatch) nên không được cài. Bản đang dùng giữ nguyên.'
    }
    $manifest = [Text.Encoding]::UTF8.GetString($bytes) | ConvertFrom-Json
    if ($manifest.product -cne 'agentwatch-windows' -or $manifest.version -cne $ExpectedVersion) {
        throw "Bản tải về không phải Agent Watch $ExpectedVersion (signed for $($manifest.product) $($manifest.version)). Bản đang dùng giữ nguyên."
    }
    return $manifest
}

function Assert-AgentWatchFile([string]$File, $Manifest, [string]$AssetName) {
    $entries = @($Manifest.files | Where-Object { $_.name -ceq $AssetName })
    if ($entries.Count -ne 1) { throw "Missing or ambiguous manifest entry for $AssetName." }
    if ((Get-Item $File).Length -ne $entries[0].size -or (Get-FileHash $File -Algorithm SHA256).Hash.ToLowerInvariant() -cne $entries[0].sha256) {
        throw 'Tệp tải về không khớp bản phát hành (checksum mismatch). Bản đang dùng giữ nguyên.'
    }
}

function Get-AgentWatchInstalledVersion([string]$App) {
    $file = Join-Path $App 'AgentWatchApp.dll'
    if (-not (Test-Path $file -PathType Leaf)) { return $null }
    $info = [Diagnostics.FileVersionInfo]::GetVersionInfo($file)
    return New-Object Version $info.FileMajorPart, $info.FileMinorPart, $info.FileBuildPart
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

function Install-AgentWatch([switch]$NoLaunch, [string]$Version) {
    $ErrorActionPreference = 'Stop'
    $ProgressPreference = 'SilentlyContinue'
    if ($env:OS -ne 'Windows_NT') { throw 'Run this installer in Windows PowerShell.' }
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    if ($Version -and $Version -notmatch '^\d+\.\d+\.\d+$') { throw "Not an Agent Watch version: $Version" }
    if ((Get-AgentWatchReleaseKey) -ceq 'NOT-SET') { throw 'This copy of the installer has no release key.' }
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
        # A mirror (or CI) may serve the files; the signature decides, not the address.
        $download = if ($env:AGENTWATCH_RELEASE_BASE) { $env:AGENTWATCH_RELEASE_BASE } else { 'https://github.com/Vt-mmm/agentwatch/releases/download' }
        $assetName = "AgentWatch-$rid.zip"
        $needed = @('release.json', 'release.json.sig', $assetName)
        if ($Version) {
            $target = $Version
            foreach ($file in $needed[0..1]) { Save-AgentWatchDownload "$download/windows-v$target/$file" "$work/$file" }
        } else {
            try {
                $props = [xml](Invoke-WebRequest -UseBasicParsing 'https://raw.githubusercontent.com/Vt-mmm/agentwatch/main/windows/Directory.Build.props' -TimeoutSec 60).Content
                $target = $props.SelectSingleNode('//Version').InnerText
                # A version named before its release is out falls back to the release API quickly.
                foreach ($file in $needed[0..1]) { Save-AgentWatchDownload "$download/windows-v$target/$file" "$work/$file" -Attempts 2 }
            } catch {
                $releases = Invoke-RestMethod 'https://api.github.com/repos/Vt-mmm/agentwatch/releases?per_page=100' -TimeoutSec 60
                $release = $releases | Where-Object { $_.tag_name -match '^windows-v\d+\.\d+\.\d+$' -and -not $_.draft -and -not $_.prerelease } | Select-Object -First 1
                if (-not $release) { throw 'Chưa có bản Agent Watch cho Windows.' }
                foreach ($file in $needed) {
                    if (@($release.assets | Where-Object { $_.name -ceq $file }).Count -ne 1) { throw "Release $($release.tag_name) is incomplete for $rid. Try again after the release finishes." }
                }
                $target = $release.tag_name -replace '^windows-v', ''
                foreach ($file in $needed[0..1]) {
                    Remove-Item "$work/$file" -Force -ErrorAction SilentlyContinue
                    Save-AgentWatchDownload "$download/windows-v$target/$file" "$work/$file"
                }
            }
        }
        $manifest = Read-AgentWatchManifest "$work/release.json" "$work/release.json.sig" $target
        # An old release keeps its valid signature, so a signature alone would
        # let an old version back in. The same version again is a repair.
        $installed = Get-AgentWatchInstalledVersion $app
        if ($installed -and [version]$target -lt $installed) { throw "Bản tải về ($target) cũ hơn bản đang dùng ($installed) nên không được cài (older version)." }
        Write-Host "Downloading Agent Watch $target..."
        Save-AgentWatchDownload "$download/windows-v$target/$assetName" "$work/app.zip"
        Assert-AgentWatchFile "$work/app.zip" $manifest $assetName
        $staged = Join-Path $work 'app'
        Expand-Archive "$work/app.zip" -DestinationPath $staged
        foreach ($file in @('AgentWatchApp.exe', 'AgentWatchApp.dll', 'agentwatch.exe', 'agentwatch.dll')) {
            if (-not (Test-Path (Join-Path $staged $file) -PathType Leaf)) { throw "Release is missing $file. The installed app has not been changed." }
        }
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
        Write-Host "Installed Agent Watch $target in $app. Your Studio connections are preserved."
    } finally {
        if (Test-Path $work) { Remove-Item $work -Recurse -Force -ErrorAction SilentlyContinue }
        $lock.Dispose()
    }
}

Install-AgentWatch -NoLaunch:$NoLaunch -Version $ReleaseVersion
