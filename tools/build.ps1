param([string]$FlutterPath = '', [switch]$BundleTools, [switch]$SkipTests)
$ErrorActionPreference = 'Stop'
$projectDirectory = Split-Path -Parent $PSScriptRoot
Set-Location -LiteralPath $projectDirectory
if (-not $FlutterPath) {
    $flutterCommand = Get-Command flutter -ErrorAction SilentlyContinue
    if ($flutterCommand) { $FlutterPath = $flutterCommand.Source }
    else {
        foreach ($candidate in @('E:\dev\flutter\bin\flutter.bat', 'C:\src\flutter\bin\flutter.bat', 'C:\flutter\bin\flutter.bat')) {
            if (Test-Path -LiteralPath $candidate) { $FlutterPath = $candidate; break }
        }
    }
}
if (-not $FlutterPath) { throw '找不到 Flutter SDK。请使用 -FlutterPath 指定 flutter.bat。' }
function Invoke-FlutterChecked {
    param([string[]]$FlutterArguments)
    & $FlutterPath @FlutterArguments
    if ($LASTEXITCODE -ne 0) { throw "Flutter 命令失败：$($FlutterArguments -join ' ')" }
}
Invoke-FlutterChecked @('pub', 'get')
Invoke-FlutterChecked @('analyze')
if (-not $SkipTests) { Invoke-FlutterChecked @('test') }
Invoke-FlutterChecked @('build', 'windows', '--release', '--split-debug-info', (Join-Path $projectDirectory 'build\symbols'))
& (Join-Path $PSScriptRoot 'subset-icons.ps1') -ProjectDirectory $projectDirectory -FlutterPath $FlutterPath
$releaseDirectory = Join-Path $projectDirectory 'build\windows\x64\runner\Release'
if ($BundleTools) {
    $toolDirectory = Join-Path $releaseDirectory 'tools'
    New-Item -ItemType Directory -Path $toolDirectory -Force | Out-Null
    foreach ($name in @('ffmpeg', 'ffprobe', 'cloudflared')) {
        $command = Get-Command $name -ErrorAction SilentlyContinue
        $source = if ($command) { $command.Source } else { $null }
        if (-not $source -and $name -eq 'cloudflared') {
            foreach ($candidate in @('C:\Program Files\cloudflared\cloudflared.exe', 'C:\Program Files (x86)\cloudflared\cloudflared.exe')) {
                if (Test-Path -LiteralPath $candidate) { $source = $candidate; break }
            }
        }
        if ($source) { Copy-Item -LiteralPath $source -Destination (Join-Path $toolDirectory "$name.exe") -Force }
        else { Write-Warning "未找到 $name；可在应用设置中指定路径。" }
    }
    # EasyTier（P2P 配对码连接）：放在 exe 同级 bin\，应用启动时自动查找。
    # easytier-core.exe 加载时依赖 Packet.dll；--no-tun 不需要 wintun.dll 和驱动。
    $easyTierSources = @(
        $env:HFUT_EASYTIER_DIR,
        (Join-Path $projectDirectory 'build\easytier\windows-x64'),
        (Join-Path $env:APPDATA 'com.hfut.live\hfut_live\HFUTClassroom\bin')
    ) | Where-Object { $_ -and (Test-Path -LiteralPath (Join-Path $_ 'easytier-core.exe')) } | Select-Object -First 1
    if ($easyTierSources) {
        $binDirectory = Join-Path $releaseDirectory 'bin'
        New-Item -ItemType Directory -Path $binDirectory -Force | Out-Null
        foreach ($file in @('easytier-core.exe', 'easytier-cli.exe', 'Packet.dll')) {
            $path = Join-Path $easyTierSources $file
            if (-not (Test-Path -LiteralPath $path)) { throw "EasyTier 目录缺少 $file：$easyTierSources" }
            Copy-Item -LiteralPath $path -Destination (Join-Path $binDirectory $file) -Force
        }
    } else { Write-Warning '未找到 EasyTier（easytier-core.exe）；配对码连接只能走公网 HTTPS。可设置 HFUT_EASYTIER_DIR。' }
}
Write-Output "构建完成：$releaseDirectory"
