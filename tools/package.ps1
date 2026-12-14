param(
    [string]$ReleaseDirectory = '',
    [string]$OutputDirectory = '',
    [string]$Name = '',
    [ValidateSet('zip', '7z', 'both')][string]$Format = '7z',
    [string]$MediaToolsDirectory = '',
    [string]$CliExecutable = '',
    [string]$CrtDirectory = 'C:\BuildTools\VC\Redist\MSVC\14.44.35112\x64\Microsoft.VC143.CRT'
)
$ErrorActionPreference = 'Stop'
$projectDirectory = Split-Path -Parent $PSScriptRoot
if (-not $Name) {
    $versionLine = Get-Content -LiteralPath (Join-Path $projectDirectory 'pubspec.yaml') | Where-Object { $_ -match '^version:\s*(\S+)' } | Select-Object -First 1
    if (-not $versionLine -or $versionLine -notmatch '^version:\s*([^+\s]+)') { throw '无法读取应用版本。' }
    $Name = "HFUTClassroom-$($Matches[1])-Windows-x64"
}
if ($Name -notmatch '^[A-Za-z0-9][A-Za-z0-9._-]+$') { throw '包名只能包含字母、数字、点、下划线和连字符。' }
if (-not $ReleaseDirectory) {
    $candidates = @(
        (Join-Path $projectDirectory 'build\windows\x64\runner\Release\hfut_live.exe'),
        (Join-Path $projectDirectory 'build\windows\x64\runner\LowLatencyRelease\hfut_live.exe')
    )
    $application = Get-Item -LiteralPath $candidates -ErrorAction SilentlyContinue |
        Sort-Object LastWriteTimeUtc -Descending | Select-Object -First 1
    if (-not $application) { throw '没有找到 Release 程序，请先运行 tools\build.ps1 -BundleTools。' }
    $ReleaseDirectory = Split-Path -Parent $application.FullName
}
$ReleaseDirectory = (Resolve-Path -LiteralPath $ReleaseDirectory).Path
foreach ($relative in @('hfut_live.exe', 'flutter_windows.dll', 'libmpv-2.dll', 'data\app.so', 'data\icudtl.dat',
    'data\flutter_assets\NOTICES.Z', 'tools\cloudflared.exe')) {
    if (-not (Test-Path -LiteralPath (Join-Path $ReleaseDirectory $relative))) { throw "发布目录缺少 $relative" }
}
if ($MediaToolsDirectory) { $MediaToolsDirectory = (Resolve-Path -LiteralPath $MediaToolsDirectory).Path }
else { $MediaToolsDirectory = Join-Path $ReleaseDirectory 'tools' }
foreach ($tool in @('ffmpeg.exe', 'ffprobe.exe')) {
    if (-not (Test-Path -LiteralPath (Join-Path $MediaToolsDirectory $tool))) { throw "媒体工具目录缺少 $tool" }
}
$mediaLicenseDirectory = Join-Path (Split-Path -Parent $MediaToolsDirectory) 'licenses'
$customMedia = Test-Path -LiteralPath (Join-Path $mediaLicenseDirectory 'MEDIA-SOURCES.txt')
if (-not (Test-Path -LiteralPath $CrtDirectory)) { throw '没有找到 VC++ x64 运行库，请使用 -CrtDirectory 指定 Microsoft.VC143.CRT。' }
$archiver = Get-Command 7z -ErrorAction SilentlyContinue
if (-not $archiver) { throw '没有找到 7-Zip（7z），请安装后重试。' }
if (-not $OutputDirectory) { $OutputDirectory = Join-Path $projectDirectory 'build\packages' }
$OutputDirectory = [System.IO.Path]::GetFullPath($OutputDirectory)
New-Item -ItemType Directory -Path $OutputDirectory -Force | Out-Null
$packageDirectory = Join-Path $OutputDirectory $Name
$formats = if ($Format -eq 'both') { @('7z', 'zip') } else { @($Format) }
if ((Test-Path -LiteralPath $packageDirectory) -or
    ($formats | Where-Object { Test-Path -LiteralPath (Join-Path $OutputDirectory "$Name.$_") })) {
    throw '同名包已存在，请使用 -Name 指定新的包名。'
}
New-Item -ItemType Directory -Path $packageDirectory | Out-Null
Get-ChildItem -LiteralPath $ReleaseDirectory | Where-Object Name -NE 'tools' | Copy-Item -Destination $packageDirectory -Recurse
if (-not $CliExecutable) {
    $cliPointer = Join-Path $projectDirectory 'build\latest-cli.txt'
    if (Test-Path -LiteralPath $cliPointer) { $CliExecutable = Join-Path (Get-Content -LiteralPath $cliPointer -Raw).Trim() 'hfut_cli.exe' }
}
if ($CliExecutable) {
    Copy-Item -LiteralPath $CliExecutable -Destination (Join-Path $packageDirectory 'hfut_cli.exe')
    Copy-Item -LiteralPath (Join-Path $projectDirectory 'skills') -Destination $packageDirectory -Recurse -Force
    Copy-Item -LiteralPath (Join-Path $projectDirectory 'docs\CLI.md') -Destination $packageDirectory
    '@echo off', '"%~dp0hfut_cli.exe" %*' | Set-Content -LiteralPath (Join-Path $packageDirectory 'hfut.cmd') -Encoding ASCII
}
$toolsDestination = Join-Path $packageDirectory 'tools'
New-Item -ItemType Directory -Path $toolsDestination | Out-Null
Copy-Item -LiteralPath (Join-Path $ReleaseDirectory 'tools\cloudflared.exe') -Destination $toolsDestination
Get-ChildItem -LiteralPath $MediaToolsDirectory -File | Where-Object Extension -In '.exe', '.dll' |
    Where-Object Name -NE 'cloudflared.exe' | Copy-Item -Destination $toolsDestination
Get-ChildItem -LiteralPath $CrtDirectory -File -Filter '*.dll' | Copy-Item -Destination $packageDirectory
Get-ChildItem -LiteralPath (Join-Path $projectDirectory 'packaging') -File | Copy-Item -Destination $packageDirectory
$notices = Join-Path $packageDirectory 'licenses'
New-Item -ItemType Directory -Path $notices -Force | Out-Null
Get-ChildItem -LiteralPath (Join-Path $projectDirectory 'packaging\licenses') -File |
    Where-Object { -not $customMedia -or $_.Name -notin @('FFmpeg-GPLv3.txt', 'FFmpeg-build-and-source.txt') } |
    Copy-Item -Destination $notices
if ($customMedia) {
    Get-ChildItem -LiteralPath $mediaLicenseDirectory -File | Copy-Item -Destination $notices
    Copy-Item -LiteralPath (Join-Path $projectDirectory 'tools\build-compact-media.sh') -Destination $notices
    $creditsPath = Join-Path $packageDirectory 'THIRD_PARTY.txt'
    $credits = Get-Content -LiteralPath $creditsPath -Raw
    $credits = $credits -replace '(?s)FFmpeg and FFprobe 8\.1\.1-full_build-www\.gyan\.dev:.*?(?=cloudflared)', @'
FFmpeg and FFprobe 8.1.1 (compact shared build), LAME 3.100:
  LGPL license texts, source links, configuration and build script in licenses/.
  https://ffmpeg.org/releases/ffmpeg-8.1.1.tar.xz
  https://downloads.sourceforge.net/project/lame/lame/3.100/lame-3.100.tar.gz
  Native demuxers/decoders retained; MP3, PNG/JPEG encoding and required audio/frame filters enabled.

'@
    Set-Content -LiteralPath $creditsPath -Value $credits -Encoding UTF8
}
Copy-Item -LiteralPath (Join-Path $projectDirectory 'windows\media_kit_patch\LICENSE') -Destination (Join-Path $notices 'media_kit_patch-MIT.txt')
Copy-Item -LiteralPath (Join-Path $projectDirectory 'windows\webview_patch\LICENSE') -Destination (Join-Path $notices 'webview_patch-MIT.txt')
$packageConfig = Get-Content -LiteralPath (Join-Path $projectDirectory '.dart_tool\package_config.json') -Raw | ConvertFrom-Json
foreach ($package in $packageConfig.packages) {
    if ($package.rootUri -notlike 'file:*') { continue }
    $dependencyDirectory = ([uri]$package.rootUri).LocalPath
    foreach ($license in @('LICENSE', 'LICENSE.txt', 'LICENSE.md', 'COPYING')) {
        $licensePath = Join-Path $dependencyDirectory $license
        if (Test-Path -LiteralPath $licensePath) {
            Copy-Item -LiteralPath $licensePath -Destination (Join-Path $notices "$($package.name)-$license.txt")
            break
        }
    }
}
$buildInfo = [ordered]@{
    name = $Name
    version = (Get-Item -LiteralPath (Join-Path $ReleaseDirectory 'hfut_live.exe')).VersionInfo.ProductVersion
    architecture = 'windows-x64'
    sourceCommit = (git -C $projectDirectory rev-parse HEAD).Trim()
    hasWorkingTreeChanges = [bool](git -C $projectDirectory status --porcelain)
    files = @(Get-ChildItem -LiteralPath $packageDirectory -Recurse -File | Sort-Object FullName | ForEach-Object {
        [ordered]@{
            path = $_.FullName.Substring($packageDirectory.Length + 1).Replace('\', '/')
            bytes = $_.Length
            sha256 = (Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash.ToLowerInvariant()
        }
    })
}
$buildInfo | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath (Join-Path $packageDirectory 'manifest.json') -Encoding UTF8
Push-Location -LiteralPath $OutputDirectory
try {
    foreach ($archiveFormat in $formats) {
        $archivePath = Join-Path $OutputDirectory "$Name.$archiveFormat"
        if ($archiveFormat -eq '7z') {
            & $archiver.Source a -t7z -mx=9 '-m0=LZMA2:d=128m:fb=273' -mmt=2 -ms=on -mqs=on -bsp0 $archivePath "$Name\*"
        } else {
            & $archiver.Source a -tzip -mx=9 -mmt=2 -bsp0 $archivePath "$Name\*"
        }
        if ($LASTEXITCODE -ne 0) { throw '7-Zip 打包失败。' }
        & $archiver.Source t -bsp0 $archivePath
        if ($LASTEXITCODE -ne 0) { throw '压缩包完整性校验失败。' }
        $archiveHash = (Get-FileHash -LiteralPath $archivePath -Algorithm SHA256).Hash.ToLowerInvariant()
        "$archiveHash  $Name.$archiveFormat" | Set-Content -LiteralPath "$archivePath.sha256" -Encoding ASCII
        Write-Output "打包完成：$archivePath"
        Write-Output "SHA256：$archiveHash"
    }
} finally { Pop-Location }
$pointerDirectory = Join-Path $projectDirectory 'build'
New-Item -ItemType Directory -Path $pointerDirectory -Force | Out-Null
Set-Content -LiteralPath (Join-Path $pointerDirectory 'latest-release.txt') -Value $packageDirectory -Encoding UTF8
