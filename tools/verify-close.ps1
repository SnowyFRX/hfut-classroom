param([Parameter(Mandatory=$true)][string]$Executable, [Parameter(Mandatory=$true)][string]$OutputDirectory)
$ErrorActionPreference = 'Stop'
$Executable = (Resolve-Path -LiteralPath $Executable).Path
$OutputDirectory = [IO.Path]::GetFullPath($OutputDirectory)
$profilePath = Join-Path $OutputDirectory ('profile-' + (Get-Date -Format yyyyMMdd-HHmmss-fff))
New-Item -ItemType Directory -Path $profilePath -Force | Out-Null
@{ downloadDirectory = Join-Path $profilePath 'downloads' } | ConvertTo-Json |
    Set-Content -LiteralPath (Join-Path $profilePath 'settings.json') -Encoding UTF8
$records = @(1..3 | ForEach-Object {
    @{ id = "close-fixture-$_"; title = 'Close verification'; course = 'Fixture'; source = @{id="fixture-$_";name='Teacher';url=''};
       kind='transcript';created=(Get-Date).ToString('o');status='completed';stage='Complete';progress=1;output='';error='';transcript=@{text='Test transcript';segments=@()} }
})
$legacy = Join-Path $profilePath 'jobs.json'
$records | ConvertTo-Json -Depth 8 -Compress | Set-Content -LiteralPath $legacy -Encoding UTF8
$originalHash = (Get-FileHash -LiteralPath $legacy).Hash
Add-Type @'
using System;
using System.Runtime.InteropServices;
public static class HFUTCloseProbe {
 [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr hwnd, uint message, IntPtr wparam, IntPtr lparam);
 [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr hwnd);
}
'@
$results = @()
foreach ($settleMs in @(1500, 100, 1000)) {
    $process = Start-Process -FilePath $Executable -ArgumentList @('--demo','--data-dir', ('"' + $profilePath + '"')) -WorkingDirectory (Split-Path -Parent $Executable) -WindowStyle Hidden -PassThru
    $deadline = [DateTime]::UtcNow.AddSeconds(15)
    do {
        Start-Sleep -Milliseconds 50
        $process.Refresh()
        if ($process.HasExited) { throw "Application exited during startup: $($process.ExitCode)" }
        $windowHandle = $process.MainWindowHandle
    } until ($windowHandle -ne [IntPtr]::Zero -or [DateTime]::UtcNow -gt $deadline)
    if ($windowHandle -eq [IntPtr]::Zero) { throw 'Verification window did not appear.' }
    Start-Sleep -Milliseconds $settleMs
    $watch = [Diagnostics.Stopwatch]::StartNew()
    if (-not [HFUTCloseProbe]::PostMessage($windowHandle, 0x10, [IntPtr]::Zero, [IntPtr]::Zero)) { throw 'Unable to close verification window.' }
    while ([HFUTCloseProbe]::IsWindowVisible($windowHandle) -and $watch.ElapsedMilliseconds -lt 6000) { Start-Sleep -Milliseconds 10 }
    $hiddenMs = $watch.ElapsedMilliseconds
    if (-not $process.WaitForExit(7000)) { throw 'Application did not finish closing within the limit.' }
    $elapsedMs = $watch.ElapsedMilliseconds
    if ($process.ExitCode -ne 0) { throw "Application close crashed: $($process.ExitCode)" }
    if ((Get-FileHash -LiteralPath $legacy).Hash -ne $originalHash) { throw 'Original history was overwritten during close.' }
    if ($hiddenMs -gt 1000) { throw "Window remained visible for ${hiddenMs}ms." }
    $results += @{settleMs=$settleMs;hiddenMs=$hiddenMs;exitMs=$elapsedMs;exitCode=$process.ExitCode}
}
$count = @(Get-ChildItem -LiteralPath (Join-Path $profilePath 'history\jobs') -File -Filter '*.json').Count
if ($count -ne 3) { throw "History failed to survive reopen: $count records." }
$report = @{runs=$results;historyCount=$count;profile=$profilePath}
$report | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath (Join-Path $OutputDirectory 'close-verification.json') -Encoding UTF8
$report | ConvertTo-Json -Depth 5 -Compress
