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
$script:wrongHash = $false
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
    function Get-AgentWatchReleaseKey { return 'NOT-SET' }
    Must-Fail { Install-AgentWatch -NoLaunch } 'no release key'

    # Releases below are signed with throwaway keys, by the .NET of whichever
    # PowerShell runs this file, and checked by the installer's own code.
    $signer = New-Object Security.Cryptography.RSACryptoServiceProvider 3072
    $stranger = New-Object Security.Cryptography.RSACryptoServiceProvider 3072
    $script:releaseKey = [Convert]::ToBase64String($signer.ExportParameters($false).Modulus)
    function Get-AgentWatchReleaseKey { return $script:releaseKey }
    function Get-Signature([byte[]]$Data, $Key = $signer) {
        return [Convert]::ToBase64String($Key.SignData($Data, [Security.Cryptography.HashAlgorithmName]::SHA256, [Security.Cryptography.RSASignaturePadding]::Pkcs1))
    }
    $data = [Text.Encoding]::UTF8.GetBytes('manifest')
    Assert (Test-AgentWatchSignature $data ((Get-Signature $data) + "`n")) 'A right signature verifies'
    Assert (-not (Test-AgentWatchSignature ([Text.Encoding]::UTF8.GetBytes('Manifest')) (Get-Signature $data))) 'Changed data does not verify'
    Assert (-not (Test-AgentWatchSignature $data (Get-Signature $data $stranger))) 'Another key does not verify'
    foreach ($broken in '', 'not base64!', 'AAAA') { Assert (-not (Test-AgentWatchSignature $data $broken)) "A broken signature does not verify: '$broken'" }
    # Signed by openssl on the release Mac: the two implementations must agree.
    $script:releaseKey = 'tIMgm7Kbk02MFWqzOkOPnoPDCaigBhfFaKqh3DU6oQ6d4rGfxCl7ZmSBIMpOOqmNWAbOF5KvHYsa+lr6rE0OtvA2Mr0gwyeM8rjr4WxLLBaXjAYTr8uEYLbETJIFoDotkSqXQoHfN1lGWNkUkl0bv4G10qd5DPnZGev1SXJzvRtNNBJXeMiW6c4dlUF0HqOURzCmP+GrDyS7YzV4v4FZVmDIBwKrqnw4URZ7oreRfZoUO0BMkb5baJYcN6YYVPa4GcmwaCDRPlOA9YTvaY1JpR1LWzpqYzkPMXi8K9jOcJ7w8Z71G2T1q0DKYQf0SdCCBoERP9HelJjNqGF2mdEXptfXPz2iImpTe8xHeHX15rQ7pOPwmRO3zhZd7T+aoaeZc41KMdrE2HNrI/zjM/atSv9MMhFDs/mWMXEZhgbSMxGE1ooX9TNYkSSETT+YOLvCIPRS501OzoENhLks8vtnPMnL/3JcVKaaL3w/5fFOXKzhjQlyQb2DSsEg/TcEuUjN'
    Assert (Test-AgentWatchSignature ([Text.Encoding]::UTF8.GetBytes("openssl sample`n")) 'EbMCZiw2ejhtb3wS7hDSlS9NdQ+NuPVzgu1aXFSdKhRpZZNT2sCqHIfssZGhbhy+U6Vz6SAOYGOWnxiwqypv4QmhN9W97vCk5rb9OiV3wgJuznHlddlv86vG1rVnrZj+1O1Llb8y5aXiZQJUdlvtPCCU2aJHN2K3v2Z1/+z9EcBKSwc9kr5BJjBFb2rah0ml+xaLDACFNWkwxvQPhAd4J99yIv098x290TxTbnfNU1NPERyqOiu5U7ZAJ5dPabaDjtHBlo5u1G/NHBnPTeLpaQpBx3Yg6F/tcximNXfYbnLe6T3eKz/zphxY4k51pfxhnd/JRm9tQKy+e/R9AZW7TjXM0XJ5lNoKoRSZRAi4HApAbnrF4Tq3Z8GwAWxN149PiuEIcxK1BLkXJUJixnQkywsgC0gd5Rr54P0VRUNLAgwKjboB4K3sUg2MMeJqiqgyPIjc1Ls69Ogw3viVGbZZeXIeUdKOOoBdpGQWEHbwIW/tk5i7Z9nLCxRP5VXHgqQH') 'An openssl signature verifies'
    $script:releaseKey = [Convert]::ToBase64String($signer.ExportParameters($false).Modulus)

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
    $size = (Get-Item $archive).Length
    $script:failSmoke = $false; $script:missingAsset = $false; $script:useFeed = $false
    $script:signed = '0.1.1'; $script:signKey = $signer; $script:tamper = $false; $script:cut = $false; $script:offline = $false; $script:installed = $null; $script:requested = @()
    function Invoke-RestMethod {
        $assets = @(@{name='AgentWatch-win-x64.zip'}, @{name='release.json'}, @{name='release.json.sig'})
        if ($script:missingAsset) { $assets = @() }
        return @{tag_name='windows-v0.1.1';draft=$false;prerelease=$false;assets=$assets}
    }
    function Invoke-WebRequest($Uri, $OutFile, [switch]$UseBasicParsing, $TimeoutSec) {
        if ($Uri -like '*Directory.Build.props') {
            if ($script:useFeed) { return @{ Content = '<Project><PropertyGroup><Version>0.1.4</Version></PropertyGroup></Project>' } }
            throw 'Exercise API fallback'
        }
        $script:requested += $Uri
        $manifest = [Text.Encoding]::UTF8.GetBytes((@{ product = 'agentwatch-windows'; version = $script:signed; files = @(@{ name = 'AgentWatch-win-x64.zip'; size = $size; sha256 = $hash }) } | ConvertTo-Json -Depth 4))
        if ($Uri -like '*/release.json') {
            if ($script:tamper) { $manifest[$manifest.Length - 1] = 32 }
            [IO.File]::WriteAllBytes($OutFile, $manifest)
        } elseif ($Uri -like '*/release.json.sig') { [IO.File]::WriteAllText($OutFile, (Get-Signature $manifest $script:signKey)) }
        elseif ($Uri -like '*/AgentWatch-win-x64.zip') {
            if ($script:offline) { throw 'Unable to read data from the transport connection' }
            Copy-Item $archive $OutFile
            if ($script:cut) { [IO.File]::WriteAllBytes($OutFile, [IO.File]::ReadAllBytes($archive)[0..99]) }
            if ($script:wrongHash) { $bytes = [IO.File]::ReadAllBytes($OutFile); $bytes[50] = $bytes[50] -bxor 1; [IO.File]::WriteAllBytes($OutFile, $bytes) }
        } else { throw "Unexpected download $Uri" }
    }
    function Invoke-AgentWatchFetch($Url, $OutFile) { Invoke-WebRequest $Url -OutFile $OutFile }
    function Start-Sleep { }
    function Get-AgentWatchInstalledVersion { return $script:installed }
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
    $script:missingAsset = $false
    $script:tamper = $true
    Must-Fail { Install-AgentWatch -NoLaunch } 'signature mismatch'
    $script:tamper = $false; $script:signKey = $stranger
    Must-Fail { Install-AgentWatch -NoLaunch } 'signature mismatch'
    $script:signKey = $signer
    Assert (-not ($script:requested -like '*.zip')) 'Nothing else is downloaded before the manifest verifies'
    $script:signed = '0.1.0'
    Must-Fail { Install-AgentWatch -NoLaunch } 'signed for agentwatch-windows 0.1.0'
    $script:signed = '0.1.1'; $script:installed = [version]'0.1.2'
    Must-Fail { Install-AgentWatch -NoLaunch } 'older version'
    $script:installed = $null; $script:wrongHash = $true
    Must-Fail { Install-AgentWatch -NoLaunch } 'checksum mismatch'
    $script:wrongHash = $false; $script:cut = $true
    Must-Fail { Install-AgentWatch -NoLaunch } 'checksum mismatch'
    $script:cut = $false; $script:offline = $true
    Must-Fail { Install-AgentWatch -NoLaunch } 'failed 5 times.*not been changed'
    $script:offline = $false
    Assert (Test-Path "$app/old.txt") 'A refused or interrupted release must preserve the old app'
    Assert (@(Get-ChildItem (Join-Path $env:LOCALAPPDATA 'AgentWatch') -Filter 'install-*').Count -eq 0) 'Refused downloads are removed'
    $script:failSmoke = $true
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
    # The version the app asks for is the only one looked at.
    $script:requested = @(); $script:signed = '0.1.3'; $script:installed = [version]'0.1.2'
    Install-AgentWatch -NoLaunch -Version '0.1.3'
    Assert (-not ($script:requested -notlike '*/windows-v0.1.3/*')) 'An update stays with the version the app verified'
    Must-Fail { Install-AgentWatch -NoLaunch -Version '../x' } 'Not an Agent Watch version'
    $script:useFeed = $true; $script:signed = '0.1.4'; $script:installed = [version]'0.1.4'
    Install-AgentWatch -NoLaunch
    Assert (Test-Path "$app/AgentWatchApp.exe") 'Direct version-feed installation preserves the current GUI name'
    Write-Host 'PASS: syntax, native architecture, signatures, checksums, older versions, download retries, missing assets, rollback, preservation and concurrent install lock.'
} finally {
    foreach ($name in $original.Keys) { [Environment]::SetEnvironmentVariable($name, $original[$name]) }
    if (Test-Path $testRoot) { Remove-Item $testRoot -Recurse -Force }
}
