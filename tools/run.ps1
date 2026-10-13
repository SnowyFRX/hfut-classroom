param([switch]$Demo)
$ErrorActionPreference = 'Stop'
$projectDirectory = Split-Path -Parent $PSScriptRoot
$releaseDirectory = Join-Path $projectDirectory 'build\windows\x64\runner\Release'
$applicationPath = Join-Path $releaseDirectory 'hfut_live.exe'
if (-not (Test-Path -LiteralPath $applicationPath)) { & (Join-Path $PSScriptRoot 'build.ps1') }
$parameters = @{ FilePath = $applicationPath; WorkingDirectory = $releaseDirectory; WindowStyle = 'Normal' }
if ($Demo) { $parameters.ArgumentList = '--demo' }
Start-Process @parameters
