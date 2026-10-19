param(
    [string]$OutputDirectory = '',
    [string]$MediaToolsDirectory = '',
    [string]$CloudflaredPath = '',
    [string]$Dart = '',
    [switch]$InstallSkill,
    [switch]$Archive
)
$ErrorActionPreference = 'Stop'
$projectDirectory = Split-Path -Parent $PSScriptRoot
if (-not $Dart) {
    $dartCommand = Get-Command dart -ErrorAction SilentlyContinue
    if ($dartCommand) { $Dart = $dartCommand.Source }
    elseif (Test-Path 'E:\dev\flutter\bin\dart.bat') { $Dart = 'E:\dev\flutter\bin\dart.bat' }
    else { throw '找不到 Dart SDK，请使用 -Dart 指定。' }
}
if (-not $OutputDirectory) { $OutputDirectory = Join-Path $projectDirectory 'build\cli' }
$OutputDirectory = [IO.Path]::GetFullPath($OutputDirectory)
New-Item -ItemType Directory -Path $OutputDirectory -Force | Out-Null
Push-Location -LiteralPath $projectDirectory
try {
    & $Dart compile exe bin/hfut.dart -o (Join-Path $OutputDirectory 'hfut_cli.exe')
    if ($LASTEXITCODE -ne 0) { throw 'CLI 编译失败。' }
} finally { Pop-Location }
Copy-Item -LiteralPath (Join-Path $projectDirectory 'skills') -Destination $OutputDirectory -Recurse -Force
Copy-Item -LiteralPath (Join-Path $projectDirectory 'docs\CLI.md') -Destination $OutputDirectory -Force
@'
@echo off
"%~dp0hfut_cli.exe" %*
'@ | Set-Content -LiteralPath (Join-Path $OutputDirectory 'hfut.cmd') -Encoding ASCII
if ($MediaToolsDirectory) {
    $toolsDirectory = Join-Path $OutputDirectory 'tools'
    New-Item -ItemType Directory -Path $toolsDirectory -Force | Out-Null
    Get-ChildItem -LiteralPath $MediaToolsDirectory -File | Where-Object Extension -In '.exe', '.dll' |
        Copy-Item -Destination $toolsDirectory -Force
    $licenseDirectory = Join-Path (Split-Path -Parent $MediaToolsDirectory) 'licenses'
    if (Test-Path -LiteralPath $licenseDirectory) { Copy-Item -LiteralPath $licenseDirectory -Destination $OutputDirectory -Recurse -Force }
}
if ($CloudflaredPath) {
    New-Item -ItemType Directory -Path (Join-Path $OutputDirectory 'tools') -Force | Out-Null
    Copy-Item -LiteralPath $CloudflaredPath -Destination (Join-Path $OutputDirectory 'tools\cloudflared.exe') -Force
    New-Item -ItemType Directory -Path (Join-Path $OutputDirectory 'licenses') -Force | Out-Null
    Copy-Item -LiteralPath (Join-Path $projectDirectory 'packaging\licenses\cloudflared-Apache2.txt') -Destination (Join-Path $OutputDirectory 'licenses') -Force
}
New-Item -ItemType Directory -Path (Join-Path $OutputDirectory 'licenses') -Force | Out-Null
$packageConfig = Get-Content -LiteralPath (Join-Path $projectDirectory '.dart_tool\package_config.json') -Raw | ConvertFrom-Json
foreach ($package in $packageConfig.packages) {
    if ($package.rootUri -notlike 'file:*') { continue }
    foreach ($license in @('LICENSE', 'LICENSE.txt', 'LICENSE.md', 'COPYING')) {
        $licensePath = Join-Path ([uri]$package.rootUri).LocalPath $license
        if (Test-Path -LiteralPath $licensePath) {
            Copy-Item -LiteralPath $licensePath -Destination (Join-Path $OutputDirectory "licenses\$($package.name)-$license.txt") -Force
            break
        }
    }
}
Copy-Item -LiteralPath (Join-Path $projectDirectory 'tools\build-compact-media.sh') -Destination (Join-Path $OutputDirectory 'licenses') -Force
foreach ($sdkLicense in @((Join-Path (Split-Path -Parent $Dart) 'cache\dart-sdk\LICENSE'), (Join-Path (Split-Path -Parent $Dart) '..\LICENSE'))) {
    if (Test-Path -LiteralPath $sdkLicense) {
        Copy-Item -LiteralPath $sdkLicense -Destination (Join-Path $OutputDirectory 'licenses\Dart-SDK.txt') -Force
        break
    }
}
if ($InstallSkill) {
    $skillHome = if ($env:CODEX_HOME) { Join-Path $env:CODEX_HOME 'skills' } else { Join-Path $env:USERPROFILE '.codex\skills' }
    New-Item -ItemType Directory -Path $skillHome -Force | Out-Null
    Copy-Item -LiteralPath (Join-Path $projectDirectory 'skills\hfut-classroom') -Destination $skillHome -Recurse -Force
    @{ cliPath = Join-Path $OutputDirectory 'hfut_cli.exe' } | ConvertTo-Json |
        Set-Content -LiteralPath (Join-Path $skillHome 'hfut-classroom\runtime.json') -Encoding UTF8
}
New-Item -ItemType Directory -Path (Join-Path $projectDirectory 'build') -Force | Out-Null
Set-Content -LiteralPath (Join-Path $projectDirectory 'build\latest-cli.txt') -Value $OutputDirectory -Encoding UTF8
$manifest = [ordered]@{
    architecture = 'windows-x64'
    sourceCommit = (git -C $projectDirectory rev-parse HEAD).Trim()
    hasWorkingTreeChanges = [bool](git -C $projectDirectory status --porcelain)
    files = @(Get-ChildItem -LiteralPath $OutputDirectory -Recurse -File | Where-Object Name -NE 'manifest.json' | Sort-Object FullName | ForEach-Object {
        [ordered]@{ path = $_.FullName.Substring($OutputDirectory.Length + 1).Replace('\', '/'); bytes = $_.Length; sha256 = (Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash.ToLowerInvariant() }
    })
}
$manifest | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath (Join-Path $OutputDirectory 'manifest.json') -Encoding UTF8
if ($Archive) {
    $archiver = Get-Command 7z -ErrorAction Stop
    $archivePath = "$OutputDirectory.7z"
    if (Test-Path -LiteralPath $archivePath) { throw '压缩包已存在，请使用新的输出目录以保留旧版本。' }
    Push-Location -LiteralPath (Split-Path -Parent $OutputDirectory)
    try {
        & $archiver.Source a -t7z -mx=9 '-m0=LZMA2:d=128m:fb=273' -mmt=2 -ms=on -bsp0 $archivePath (Split-Path -Leaf $OutputDirectory)
        if ($LASTEXITCODE -ne 0) { throw 'CLI 打包失败。' }
        & $archiver.Source t -bsp0 $archivePath
        if ($LASTEXITCODE -ne 0) { throw 'CLI 压缩包校验失败。' }
        $archiveHash = (Get-FileHash -LiteralPath $archivePath -Algorithm SHA256).Hash.ToLowerInvariant()
        "$archiveHash  $(Split-Path -Leaf $archivePath)" | Set-Content -LiteralPath "$archivePath.sha256" -Encoding ASCII
    } finally { Pop-Location }
}
Write-Output "CLI 已生成：$OutputDirectory\hfut_cli.exe"
