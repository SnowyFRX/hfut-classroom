$ErrorActionPreference = 'Stop'
$candidates = @()
if ($env:HFUT_CLI) { $candidates += $env:HFUT_CLI }
$candidates += Join-Path $PSScriptRoot '..\..\..\hfut_cli.exe'
$runtimePath = Join-Path $PSScriptRoot '..\runtime.json'
if (Test-Path -LiteralPath $runtimePath) {
    $runtime = Get-Content -LiteralPath $runtimePath -Raw | ConvertFrom-Json
    if ($runtime.cliPath) { $candidates += $runtime.cliPath }
}
$pointer = Join-Path $PSScriptRoot '..\..\..\build\latest-cli.txt'
if (Test-Path -LiteralPath $pointer) { $candidates += Join-Path (Get-Content -LiteralPath $pointer -Raw).Trim() 'hfut_cli.exe' }
$command = Get-Command hfut_cli.exe -ErrorAction SilentlyContinue
if ($command) { $candidates += $command.Source }
foreach ($candidate in $candidates) {
    if (Test-Path -LiteralPath $candidate -PathType Leaf) {
        @{ cli = (Resolve-Path -LiteralPath $candidate).Path } | ConvertTo-Json -Compress
        exit 0
    }
}
@{ error = '找不到 hfut_cli.exe，请通过 HFUT_CLI 指定，或在项目中运行 tools/build-cli.ps1 -InstallSkill。' } | ConvertTo-Json -Compress
exit 4
