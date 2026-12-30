param(
    [Parameter(Mandatory = $true)][string]$FlutterSdk,
    [Parameter(Mandatory = $true)][string]$EvidenceDirectory,
    [Parameter(Mandatory = $true)][string]$SourceRevision,
    [string]$SourceDirectory = ''
)

# Run on Windows, with the official pinned SDK and the existing lockfile.
# The Win32 menu probe also requires an unlocked interactive desktop.
$ErrorActionPreference = 'Stop'
$source = if ($SourceDirectory) { (Resolve-Path $SourceDirectory).Path } else { Split-Path -Parent $PSScriptRoot }
Set-Location $source
[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)
$OutputEncoding = [Text.UTF8Encoding]::new($false)
$FlutterSdk = (Resolve-Path $FlutterSdk).Path
if ($env:GITHUB_ACTIONS -ne 'true') {
    python tools/qualification_output.py --validate $EvidenceDirectory
    if ($LASTEXITCODE -ne 0) { throw 'Choose a qualification directory outside the checkout' }
}
New-Item -ItemType Directory -Force $EvidenceDirectory | Out-Null
$EvidenceDirectory = (Resolve-Path $EvidenceDirectory).Path
$flutter = Join-Path $FlutterSdk 'bin\flutter.bat'
$dart = Join-Path $FlutterSdk 'bin\cache\dart-sdk\bin\dart.exe'
$report = [ordered]@{
    sourceRevision = $SourceRevision
    startedUtc = [DateTime]::UtcNow.ToString('o')
    platform = [Environment]::OSVersion.VersionString
    sessionId = (Get-Process -Id $PID).SessionId
    flutterSdk = $FlutterSdk
    checks = @()
}

function Invoke-Check([string]$Name, [string]$Executable, [string[]]$Arguments) {
    Write-Host "Running $Name"
    $log = Join-Path $EvidenceDirectory ($Name + '.log')
    # A successful native check may write no stdout/stderr. Preserve that empty
    # stream as evidence; Tee-Object only creates a file when it receives data.
    [IO.File]::WriteAllText($log, '')
    $start = [DateTime]::UtcNow
    $oldPreference = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    $command = Get-Command $Executable -ErrorAction SilentlyContinue
    if ($command) {
        & $command @Arguments 2>&1 | ForEach-Object { $_.ToString() } | Tee-Object -FilePath $log | ForEach-Object { Write-Host $_ }
        $code = $LASTEXITCODE
    } else {
        "Required executable unavailable: $Executable" | Out-File -Encoding utf8 $log
        $code = 127
    }
    $ErrorActionPreference = $oldPreference
    $report.checks += [ordered]@{
        name = $Name
        command = @($Executable) + $Arguments
        exitCode = $code
        startedUtc = $start.ToString('o')
        finishedUtc = [DateTime]::UtcNow.ToString('o')
        log = $log
        sha256 = (Get-FileHash $log -Algorithm SHA256).Hash.ToLowerInvariant()
    }
    $report | ConvertTo-Json -Depth 8 | Set-Content -Encoding UTF8 (Join-Path $EvidenceDirectory 'automated-results.json')
    Write-Output "$Name exit=$code"
    return ($code -eq 0)
}

$metadata = python tools/release_metadata.py --toolchain --flutter-bin $flutter --evidence $EvidenceDirectory |
    ConvertFrom-Json
if ($LASTEXITCODE -ne 0) { throw 'Official Flutter toolchain validation failed' }
$report.toolchain = $metadata.toolchain
$report.toolchain | ConvertTo-Json | Set-Content -Encoding UTF8 (Join-Path $EvidenceDirectory 'flutter-version.json')
$lockBefore = (Get-FileHash pubspec.lock -Algorithm SHA256).Hash
$report.lockfileSha256 = $lockBefore
if (!(Invoke-Check 'upstream-source' 'python.exe' @('tools/verify_vendor.py') | Select-Object -Last 1)) {
    throw 'Upstream dependency verification failed'
}
$null = Invoke-Check 'upstream-verifier-tests' 'python.exe' @('-m', 'unittest', 'discover', '-v', '-s', 'test/tools', '-p', '*_test.py')
$null = Invoke-Check 'doctor' $flutter @('doctor', '-v')
$null = Invoke-Check 'devices' $flutter @('devices')
if (!(Invoke-Check 'dependencies' $flutter @('pub', 'get', '--enforce-lockfile') | Select-Object -Last 1)) {
    throw 'Locked dependency resolution failed'
}
$null = Invoke-Check 'localization' $flutter @('gen-l10n')
$null = Invoke-Check 'format' $dart @('format', '--output=none', '--set-exit-if-changed', 'lib', 'test', 'tools')
$null = Invoke-Check 'analysis' 'python.exe' @('tools/check_analysis.py', $dart)
$null = Invoke-Check 'tests' $flutter @('test', '--machine')
foreach ($probe in 'storage', 'cache', 'annotation_order') {
    $null = Invoke-Check $probe $dart @('run', "tools/${probe}_probe.dart")
}
$build = Invoke-Check 'windows-release' $flutter @('build', 'windows', '--release') | Select-Object -Last 1
if ($build) {
    $release = Join-Path $source 'build\windows\x64\runner\Release'
    $null = Invoke-Check 'upstream-release' 'python.exe' @('tools/verify_vendor.py', '--platform', 'windows', '--bundle', $release, '--build-tree', 'build/windows/x64')
    $env:BUSYBOOKS_COMIC_DECODER = Join-Path $release 'busybooks_comic_archive.exe'
    $null = Invoke-Check 'rar' 'python.exe' @('tools/qualify_rar.py', $env:BUSYBOOKS_COMIC_DECODER)
    $null = Invoke-Check 'formats' $dart @('run', 'tools/format_probe.dart')
    $null = Invoke-Check 'format-resources' $dart @('run', 'tools/format_resources_probe.dart')
    foreach ($probe in 'font', 'menu') {
        $directory = "build/native-$probe-probe"
        $configured = Invoke-Check "$probe-configure" 'cmake.exe' @('-S', "tools/native_${probe}_probe", '-B', $directory) | Select-Object -Last 1
        if ($configured) {
            $compiled = Invoke-Check "$probe-build" 'cmake.exe' @('--build', $directory, '--config', 'Release') | Select-Object -Last 1
            if ($compiled) {
                $null = Invoke-Check "$probe-native" (Join-Path $source "$directory/Release/busybooks_native_${probe}_probe.exe") @()
                if ($probe -eq 'menu') {
                    $null = Invoke-Check 'menu-selection' (Join-Path $source "$directory/Release/busybooks_menu_selection_test.exe") @()
                }
            }
        }
    }
    $report.releaseFiles = @(Get-ChildItem $release -File -Recurse | ForEach-Object {
        [ordered]@{path = $_.FullName.Substring($release.Length + 1); bytes = $_.Length; sha256 = (Get-FileHash $_.FullName -Algorithm SHA256).Hash.ToLowerInvariant()}
    })
}
$null = Invoke-Check 'reader-javascript' 'node.exe' @('tools/reader_logic_probe.mjs')
if ((Get-FileHash pubspec.lock -Algorithm SHA256).Hash -ne $lockBefore) {
    throw 'Dependency lockfile changed during qualification'
}
$report.lockfileUnchanged = $true
$report.finishedUtc = [DateTime]::UtcNow.ToString('o')
$report.passed = (@($report.checks | Where-Object { $_.exitCode -ne 0 }).Count -eq 0)
$report | ConvertTo-Json -Depth 8 | Set-Content -Encoding UTF8 (Join-Path $EvidenceDirectory 'automated-results.json')
if (!$report.passed) { throw 'Windows qualification contains failures; inspect automated-results.json and logs' }
