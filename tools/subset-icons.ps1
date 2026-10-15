param(
    [string]$ProjectDirectory = (Split-Path -Parent $PSScriptRoot),
    [string]$FlutterPath = 'E:\dev\flutter\bin\flutter.bat'
)
$ErrorActionPreference = 'Stop'
$sdk = Split-Path -Parent (Split-Path -Parent $FlutterPath)
$dart = Join-Path $sdk 'bin\dart.bat'
$finder = Join-Path $sdk 'bin\cache\artifacts\engine\windows-x64\const_finder.dart.snapshot'
$subsetter = Join-Path $sdk 'bin\cache\artifacts\engine\windows-x64\font-subset.exe'
$kernel = Get-ChildItem -LiteralPath (Join-Path $ProjectDirectory '.dart_tool\flutter_build') -Recurse -File -Filter 'app.dill' |
    Sort-Object LastWriteTimeUtc -Descending | Select-Object -First 1
if (-not $kernel) { throw '没有找到编译内核，请先完成 Release 构建。' }
$constants = & $dart $finder --kernel-file $kernel.FullName --class-library-uri package:flutter/src/widgets/icon_data.dart `
    --class-name IconData --annotation-class-name _StaticIconProvider --annotation-class-library-uri package:flutter/src/widgets/icon_data.dart
if ($LASTEXITCODE -ne 0) { throw '图标常量分析失败。' }
$icons = ($constants -join "`n") | ConvertFrom-Json
if ($icons.nonConstantLocations.Count -gt 0) { throw '存在动态图标构造，不能安全裁剪字体。' }
$points = @($icons.constantInstances | Where-Object fontFamily -EQ 'MaterialIcons' | Select-Object -ExpandProperty codePoint -Unique)
if ($points.Count -eq 0) { throw '没有找到使用的 MaterialIcons，停止裁剪。' }
$font = Join-Path $ProjectDirectory 'build\windows\x64\runner\Release\data\flutter_assets\fonts\MaterialIcons-Regular.otf'
$subset = "$font.subset.otf"
$before = (Get-Item -LiteralPath $font).Length
($points -join ' ') + ' optional:32' | & $subsetter $subset $font
if ($LASTEXITCODE -ne 0) { throw '字体裁剪失败。' }
$after = (Get-Item -LiteralPath $subset).Length
if ($after -gt $before) { throw '字体裁剪异常增加了体积。' }
Move-Item -LiteralPath $subset -Destination $font -Force
Write-Output "图标字体：$before -> $after bytes；保留 $($points.Count) 个使用到的图标。"
