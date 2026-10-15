param([switch]$Demo)
$ErrorActionPreference = 'Stop'
$projectDirectory = Split-Path -Parent $PSScriptRoot
$releaseDirectory = Join-Path $projectDirectory 'build\windows\x64\runner\Release'
$applicationCandidates = @(
    (Join-Path $releaseDirectory 'hfut_live.exe'),
    (Join-Path $projectDirectory 'build\windows\x64\runner\LowLatencyRelease\hfut_live.exe')
)
$latestReleasePointer = Join-Path $projectDirectory 'build\latest-release.txt'
if (Test-Path -LiteralPath $latestReleasePointer) {
    $latestDirectory = (Get-Content -LiteralPath $latestReleasePointer -Raw).Trim()
    if ($latestDirectory) { $applicationCandidates += Join-Path $latestDirectory 'hfut_live.exe' }
}
$application = Get-Item -LiteralPath $applicationCandidates -ErrorAction SilentlyContinue |
    Sort-Object LastWriteTimeUtc -Descending | Select-Object -First 1
if (-not $application) {
    & (Join-Path $PSScriptRoot 'build.ps1')
    $application = Get-Item -LiteralPath $applicationCandidates[0]
}
$applicationPath = $application.FullName
$releaseDirectory = Split-Path -Parent $applicationPath
$parameters = @{ FilePath = $applicationPath; WorkingDirectory = $releaseDirectory; WindowStyle = 'Normal' }
if ($Demo) { $parameters.ArgumentList = '--demo' }
Start-Process @parameters
