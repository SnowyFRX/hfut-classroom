param(
    [string]$ReleaseDirectory = '',
    [string]$OutputDirectory = '',
    [string]$Name = 'HFUTClassroom-1.0.0-Windows-x64',
    [string]$CrtDirectory = 'C:\BuildTools\VC\Redist\MSVC\14.44.35112\x64\Microsoft.VC143.CRT'
)
$ErrorActionPreference = 'Stop'
$projectDirectory = Split-Path -Parent $PSScriptRoot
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
    'data\flutter_assets\NOTICES.Z', 'tools\ffmpeg.exe', 'tools\ffprobe.exe', 'tools\cloudflared.exe')) {
    if (-not (Test-Path -LiteralPath (Join-Path $ReleaseDirectory $relative))) { throw "发布目录缺少 $relative" }
}
if (-not (Test-Path -LiteralPath $CrtDirectory)) { throw '没有找到 VC++ x64 运行库，请使用 -CrtDirectory 指定 Microsoft.VC143.CRT。' }
$archiver = Get-Command 7z -ErrorAction SilentlyContinue
if (-not $archiver) { throw '没有找到 7-Zip（7z），请安装后重试。' }
if (-not $OutputDirectory) { $OutputDirectory = Join-Path $projectDirectory 'build\packages' }
$OutputDirectory = [System.IO.Path]::GetFullPath($OutputDirectory)
New-Item -ItemType Directory -Path $OutputDirectory -Force | Out-Null
$packageDirectory = Join-Path $OutputDirectory $Name
$archivePath = Join-Path $OutputDirectory "$Name.zip"
if ((Test-Path -LiteralPath $packageDirectory) -or (Test-Path -LiteralPath $archivePath)) {
    throw '同名包已存在，请使用 -Name 指定新的包名。'
}
New-Item -ItemType Directory -Path $packageDirectory | Out-Null
Get-ChildItem -LiteralPath $ReleaseDirectory | Copy-Item -Destination $packageDirectory -Recurse
Get-ChildItem -LiteralPath $CrtDirectory -File -Filter '*.dll' | Copy-Item -Destination $packageDirectory
Get-ChildItem -LiteralPath (Join-Path $projectDirectory 'packaging') | Copy-Item -Destination $packageDirectory -Recurse
$notices = Join-Path $packageDirectory 'licenses'
New-Item -ItemType Directory -Path $notices -Force | Out-Null
Copy-Item -LiteralPath (Join-Path $projectDirectory 'windows\media_kit_patch\LICENSE') -Destination (Join-Path $notices 'media_kit_patch-MIT.txt')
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
    & $archiver.Source a -tzip -mx=7 -mmt=2 -bsp0 $archivePath "$Name\*"
    if ($LASTEXITCODE -ne 0) { throw '7-Zip 打包失败。' }
    & $archiver.Source t -bsp0 $archivePath
    if ($LASTEXITCODE -ne 0) { throw '压缩包完整性校验失败。' }
} finally { Pop-Location }
$archiveHash = (Get-FileHash -LiteralPath $archivePath -Algorithm SHA256).Hash.ToLowerInvariant()
"$archiveHash  $Name.zip" | Set-Content -LiteralPath "$archivePath.sha256" -Encoding ASCII
Write-Output "打包完成：$archivePath"
Write-Output "SHA256：$archiveHash"
