# Dependency-free behavioral tests; network, processes and shortcuts are mocked.
$ErrorActionPreference = 'Stop'
$windows = Split-Path $PSScriptRoot -Parent
foreach ($file in @('install.ps1', 'setup.ps1')) {
    $tokens = $null; $errors = $null
    # The scripts are UTF-8 without a BOM (they run as `irm ... | iex`, which
    # decodes UTF-8); Windows PowerShell 5.1's ParseFile would read them as ANSI.
    $source = [IO.File]::ReadAllText((Join-Path $windows $file), [Text.Encoding]::UTF8)
    $ast = [Management.Automation.Language.Parser]::ParseInput($source, [ref]$tokens, [ref]$errors)
    if ($errors.Count) { throw ($errors | Out-String) }
    if ($file -eq 'install.ps1') {
        foreach ($function in $ast.FindAll({param($node) $node -is [Management.Automation.Language.FunctionDefinitionAst]}, $false)) {
            . ([scriptblock]::Create($function.Extent.Text))
        }
    }
}
function Assert($Condition, [string]$Message) { if (-not $Condition) { throw $Message } }
function Must-Fail([scriptblock]$Action, [string]$Pattern) {
    $failure = $null
    try { & $Action } catch { $failure = $_.Exception.Message }
    Assert ($failure -and $failure -match $Pattern) "Expected failure '$Pattern', got '$failure'"
}
$original = @{}
foreach ($name in @('OS','PROCESSOR_ARCHITECTURE','PROCESSOR_ARCHITEW6432','LOCALAPPDATA')) { $original[$name] = [Environment]::GetEnvironmentVariable($name) }
$testRoot = Join-Path ([IO.Path]::GetTempPath()) ('agentwatch-installer-test-' + [guid]::NewGuid().ToString('N'))
try {
    $env:OS = 'Windows_NT'; $env:PROCESSOR_ARCHITECTURE = 'AMD64'; $env:PROCESSOR_ARCHITEW6432 = ''
    Assert ((Get-AgentWatchRid -NativeArchitecture '') -eq 'win-x64') 'x64 selection'
    Assert ((Get-AgentWatchRid -NativeArchitecture 'ARM64') -eq 'win-arm64') 'x64 emulation must use native OS architecture'
    $env:PROCESSOR_ARCHITECTURE = 'x86'; $env:PROCESSOR_ARCHITEW6432 = 'ARM64'
    Assert ((Get-AgentWatchRid -NativeArchitecture '') -eq 'win-arm64') 'Emulated shell must select native ARM64'
    $env:PROCESSOR_ARCHITEW6432 = ''
    Must-Fail { Get-AgentWatchRid -NativeArchitecture '' } '64-bit'
    $env:PROCESSOR_ARCHITECTURE = 'AMD64'

    # SEC1 T7: the real Ed25519 check (compiled by Add-Type in this very
    # PowerShell) against a list signed by a throwaway test key, the same
    # fixture as ReleaseSigningTests.cs.
    $testKey = 'VPNd+4v94OsvQseZiA5yEZ6XK8Tk1bDlpDJESeCsrsU='
    $signedSums = [Text.Encoding]::UTF8.GetBytes(('a' * 64) + "  AgentWatch-win-x64.zip`n" + ('b' * 64) + "  AgentWatch-win-arm64.zip`n" +
        "e63396a55cb486cfc0607f812efd62a477621406952646e1df7a43b631adaa6b  install.ps1`n")
    $signedSig = "Fj0UQCGrot5OdkWh7I/fSd3XbPLdet0yHFABEMI1kEc+//Llu6himGIGr437cNwEQceqzpWkXsnEvE7oTN8aAA==`n"
    Assert (Test-AgentWatchReleaseSignature 'windows-v0.1.20' $signedSums $signedSig $testKey) 'A signed list must verify'
    Assert (-not (Test-AgentWatchReleaseSignature 'windows-v0.1.21' $signedSums $signedSig $testKey)) 'A signed list must not verify under another tag'
    $tampered = [byte[]]$signedSums.Clone(); $tampered[0] = [byte][char]'f'
    Assert (-not (Test-AgentWatchReleaseSignature 'windows-v0.1.20' $tampered $signedSig $testKey)) 'A changed list must not verify'
    Assert (-not (Test-AgentWatchReleaseSignature 'windows-v0.1.20' $signedSums $signedSig '')) 'No key, no trust'
    Assert (-not (Test-AgentWatchReleaseSignature 'windows-v0.1.20' $signedSums 'not base64!' $testKey)) 'A malformed signature must not verify'
    Assert (-not (Test-AgentWatchReleaseSignature 'windows-v0.1.20' $signedSums '' $testKey)) 'A missing signature must not verify'
    Assert ((Get-AgentWatchReleaseKey) -is [string]) 'The shipped key is a string (empty until deployment)'

    $digest = 'a' * 64
    Assert ((Get-AgentWatchChecksum @("$digest  AgentWatch-win-x64.zip") 'AgentWatch-win-x64.zip') -eq $digest) 'checksum parse'
    Must-Fail { Get-AgentWatchChecksum @("$digest  AgentWatch-win-x64.zip", "$digest  AgentWatch-win-x64.zip") 'AgentWatch-win-x64.zip' } 'ambiguous'
    Must-Fail { Get-AgentWatchChecksum @('bad  AgentWatch-win-x64.zip') 'AgentWatch-win-x64.zip' } 'Missing'

    # A connection reset mid-download is retried; the partial file is kept for curl to continue.
    function Write-Host { }
    $script:resets = 2; $script:fetches = 0
    function Invoke-AgentWatchFetch($Url, $OutFile) {
        $script:fetches++
        if ($script:resets-- -gt 0) { throw 'An existing connection was forcibly closed by the remote host.' }
        Set-Content $OutFile 'done'
    }
    New-Item -ItemType Directory -Force $testRoot | Out-Null
    $retried = Join-Path $testRoot 'retried.zip'
    Save-AgentWatchDownload 'zip' $retried -DelaySeconds 0
    Assert ($script:fetches -eq 3 -and (Get-Content $retried) -eq 'done') 'Two resets must be retried'
    $script:resets = 99; $script:fetches = 0
    Must-Fail { Save-AgentWatchDownload 'zip' $retried -Attempts 3 -DelaySeconds 0 } 'failed 3 times.*forcibly closed.*not been changed'
    Assert ($script:fetches -eq 3) 'Gives up after the attempt limit'
    Remove-Item function:Write-Host

    $source = Join-Path $testRoot 'source'
    New-Item -ItemType Directory -Force $source | Out-Null
    foreach ($file in @('AgentWatchApp.exe','AgentWatchApp.dll','agentwatch.exe','agentwatch.dll')) { Set-Content (Join-Path $source $file) 'new' }
    $archive = Join-Path $testRoot 'release.zip'
    Compress-Archive "$source/*" $archive
    $hash = (Get-FileHash $archive -Algorithm SHA256).Hash.ToLowerInvariant()
    $script:failSmoke = $false; $script:wrongHash = $false; $script:missingAsset = $false; $script:useFeed = $false
    $script:noSigAsset = $false; $script:badSignature = $false; $script:signedTags = @(); $script:fetched = @()
    function Invoke-RestMethod {
        $assets = @(@{name='AgentWatch-win-x64.zip';browser_download_url='zip'}, @{name='SHA256SUMS';browser_download_url='sums'}, @{name='SHA256SUMS.sig';browser_download_url='sig'})
        if ($script:noSigAsset) { $assets = $assets[0..1] }
        if ($script:missingAsset) { $assets = @() }
        return @{tag_name='windows-v0.1.1';draft=$false;prerelease=$false;assets=$assets}
    }
    function Invoke-WebRequest($Uri, $OutFile, [switch]$UseBasicParsing, $TimeoutSec) {
        $script:fetched += $Uri
        if ($Uri -like '*Directory.Build.props') {
            if ($script:useFeed) { return @{ Content = '<Project><PropertyGroup><Version>0.1.4</Version></PropertyGroup></Project>' } }
            throw 'Exercise API fallback'
        }
        if ($Uri -like '*/windows-v0.1.404/*') { throw 'Not found (404)' }
        if ($Uri -eq 'zip' -or $Uri -like '*/AgentWatch-win-x64.zip') { Copy-Item $archive $OutFile }
        elseif ($Uri -eq 'sig' -or $Uri -like '*/SHA256SUMS.sig') { Set-Content $OutFile 'c2lnbmF0dXJl' }
        else { $value = if ($script:wrongHash) { '0' * 64 } else { $hash }; Set-Content $OutFile "$value  AgentWatch-win-x64.zip" }
    }
    # The zip is built here, so its list cannot be pre-signed: the flow tests
    # stand in for the verified check above and record which tag it vouched for.
    function Get-AgentWatchReleaseKey { return 'VPNd+4v94OsvQseZiA5yEZ6XK8Tk1bDlpDJESeCsrsU=' }
    function Test-AgentWatchReleaseSignature($Tag, $Sums, $SignatureText, $PublicKey) {
        $script:signedTags += $Tag
        return (-not $script:badSignature) -and $PublicKey -and $SignatureText.Trim() -eq 'c2lnbmF0dXJl'
    }
    function Invoke-AgentWatchFetch($Url, $OutFile) { Invoke-WebRequest $Url -OutFile $OutFile }
    function Get-Process { return @() }
    function New-AgentWatchShortcut { }
    function Test-AgentWatchCli { if ($script:failSmoke) { throw 'smoke failure' } }
    function Start-Process { throw 'NoLaunch must not start the app in installer tests' }
    $env:LOCALAPPDATA = Join-Path $testRoot 'local'
    $app = Join-Path $env:LOCALAPPDATA 'AgentWatch/app'
    New-Item -ItemType Directory -Force $app | Out-Null
    Set-Content (Join-Path $app 'old.txt') 'old'
    Set-Content (Join-Path $env:LOCALAPPDATA 'AgentWatch/profiles.json') 'preserved'
    $script:missingAsset = $true
    Must-Fail { Install-AgentWatch -NoLaunch } 'incomplete'
    Assert (Test-Path "$app/old.txt") 'Missing release must preserve old app'
    $script:missingAsset = $false; $script:wrongHash = $true
    Must-Fail { Install-AgentWatch -NoLaunch } 'checksum mismatch'
    Assert (Test-Path "$app/old.txt") 'Bad checksum must preserve old app'
    $script:wrongHash = $false; $script:failSmoke = $true
    Must-Fail { Install-AgentWatch -NoLaunch } 'smoke failure'
    Assert (Test-Path "$app/old.txt") 'Failed startup must roll back old app'
    $script:failSmoke = $false
    Install-AgentWatch -NoLaunch
    Assert (Test-Path "$app/agentwatch.exe") 'CLI must coexist with AgentWatchApp.exe'
    Assert (Test-Path (Join-Path $env:LOCALAPPDATA 'AgentWatch/app.previous/old.txt')) 'Previous app retained'
    Assert ((Get-Content (Join-Path $env:LOCALAPPDATA 'AgentWatch/profiles.json')) -eq 'preserved') 'Connections preserved'
    Remove-Item $app -Recurse -Force
    $script:missingAsset = $true
    Must-Fail { Install-AgentWatch -NoLaunch } 'incomplete'
    Assert (Test-Path "$app/old.txt") 'Interrupted swap must recover previous app before downloading'
    $script:missingAsset = $false
    $lock = [IO.File]::Open((Join-Path $env:LOCALAPPDATA 'AgentWatch/install.lock'), 'Open', 'ReadWrite', 'None')
    try { Must-Fail { Install-AgentWatch -NoLaunch } 'Another Agent Watch' } finally { $lock.Dispose() }
    $script:useFeed = $true
    Install-AgentWatch -NoLaunch
    Assert (Test-Path "$app/AgentWatchApp.exe") 'Direct version-feed installation preserves the current GUI name'
    Assert ($script:signedTags[-1] -eq 'windows-v0.1.4') 'The signature is checked for the tag being installed'

    # SEC1 T7: nothing is replaced unless the list is signed.
    Set-Content (Join-Path $app 'marker.txt') 'installed'
    $script:badSignature = $true; $script:fetched = @()
    Must-Fail { Install-AgentWatch -NoLaunch } 'signature of windows-v0.1.4 is missing or invalid'
    Assert (Test-Path "$app/marker.txt") 'A bad signature must preserve the installed app'
    Assert (-not ($script:fetched -like '*/AgentWatch-win-x64.zip')) 'The zip is not even downloaded before the list verifies'
    $script:badSignature = $false; $script:useFeed = $false; $script:noSigAsset = $true
    Must-Fail { Install-AgentWatch -NoLaunch } 'incomplete or unsigned'
    Assert (Test-Path "$app/marker.txt") 'An unsigned release must preserve the installed app'
    $script:noSigAsset = $false; $script:useFeed = $true
    function Get-AgentWatchReleaseKey { return '' }
    Must-Fail { Install-AgentWatch -NoLaunch } 'no release signing key'
    Assert (Test-Path "$app/marker.txt") 'An installer without a key must preserve the installed app'
    function Get-AgentWatchReleaseKey { return 'VPNd+4v94OsvQseZiA5yEZ6XK8Tk1bDlpDJESeCsrsU=' }

    # The app's update runs this file with -ReleaseVersion: that tag, never main's feed or the API.
    $script:fetched = @(); $script:useFeed = $false
    Install-AgentWatch -NoLaunch -ReleaseVersion '0.1.9'
    Assert ($script:signedTags[-1] -eq 'windows-v0.1.9') 'A pinned update verifies its own tag'
    Assert (-not ($script:fetched -like '*Directory.Build.props')) 'A pinned update does not read main'
    Assert (@($script:fetched -like '*/releases/download/windows-v0.1.9/*').Count -eq 3) 'Sums, signature and zip come from the pinned tag'
    Set-Content (Join-Path $app 'marker.txt') 'installed'
    Must-Fail { Install-AgentWatch -NoLaunch -ReleaseVersion '0.1.404' } '404'
    Assert (Test-Path "$app/marker.txt") 'A missing pinned release falls back to nothing'
    Must-Fail { Install-AgentWatch -NoLaunch -ReleaseVersion '0.1.9; Remove-Item C:\' } 'Not a release version'

    # Authenticode: off while no certificate is configured, enforced once it is.
    $script:authenticode = @{ Status = 'NotSigned'; SignerCertificate = $null }
    function Get-AuthenticodeSignature($FilePath) { return $script:authenticode }
    function Get-AgentWatchAuthenticodeThumbprint { return 'ab' * 20 }
    Must-Fail { Install-AgentWatch -NoLaunch -ReleaseVersion '0.1.9' } 'not signed with the Agent Watch certificate'
    Assert (Test-Path "$app/marker.txt") 'An unsigned exe must preserve the installed app'
    $script:authenticode = @{ Status = 'Valid'; SignerCertificate = @{ Thumbprint = 'CD' * 20 } }
    Must-Fail { Install-AgentWatch -NoLaunch -ReleaseVersion '0.1.9' } 'not signed with the Agent Watch certificate'
    $script:authenticode = @{ Status = 'Valid'; SignerCertificate = @{ Thumbprint = 'AB' * 20 } }
    Install-AgentWatch -NoLaunch -ReleaseVersion '0.1.9'
    Assert (-not (Test-Path "$app/marker.txt")) 'A correctly signed exe is installed'
    Write-Host 'PASS: syntax, native architecture, Ed25519 release signature, signed and pinned installs, Authenticode gate, checksums, download retries, missing assets, rollback, preservation and concurrent install lock.'
} finally {
    foreach ($name in $original.Keys) { [Environment]::SetEnvironmentVariable($name, $original[$name]) }
    if (Test-Path $testRoot) { Remove-Item $testRoot -Recurse -Force }
}
