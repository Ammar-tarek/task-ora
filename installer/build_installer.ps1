# installer\build_installer.ps1
# Builds releases\TaskOra-Setup.exe from the Flutter Windows Release build.
#
#   powershell -ExecutionPolicy Bypass -File installer\build_installer.ps1
#   powershell -ExecutionPolicy Bypass -File installer\build_installer.ps1 -SkipFlutterBuild
#
# Steps: read version from pubspec.yaml -> (optionally) flutter build windows
# --release -> verify the Release folder is complete -> compile TaskOra.iss with
# Inno Setup -> copy a versioned file next to TaskOra-Setup.exe.

param(
  [switch]$SkipFlutterBuild
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
Set-Location $root

# ── Version from pubspec.yaml ("version: 1.6.3+9") ──────────────────────────
$line = Select-String -Path (Join-Path $root 'pubspec.yaml') -Pattern '^version:\s*(\S+)' | Select-Object -First 1
if (-not $line) { throw 'No "version:" line in pubspec.yaml' }
$full = $line.Matches[0].Groups[1].Value
$parts = $full.Split('+')
$appVersion = $parts[0]
$appBuild = if ($parts.Count -gt 1) { $parts[1] } else { '0' }
Write-Host "TaskOra version $appVersion (build $appBuild)"

# ── Flutter Release build ───────────────────────────────────────────────────
$release = Join-Path $root 'build\windows\x64\runner\Release'
if (-not $SkipFlutterBuild) {
  # Only a copy running FROM the build folder locks the files being rebuilt;
  # an installed copy (e.g. C:\Program Files\TaskOra) does not matter here.
  $buildDir = Join-Path $root 'build'
  $fromBuild = Get-Process task_ora -ErrorAction SilentlyContinue |
    Where-Object { $_.Path -and $_.Path.StartsWith($buildDir, [StringComparison]::OrdinalIgnoreCase) }
  if ($fromBuild) {
    throw 'TaskOra is running from a build folder. Exit it (tray icon -> Exit) and re-run.'
  }
  # VS 2026 / CMake 4.3 breaks on rc.exe paths with spaces -> use the 8.3 path.
  $rc = 'C:\PROGRA~2\WI3CF2~1\10\bin\100261~1.0\x64\rc.exe'
  if (Test-Path $rc) { $env:RC = $rc }
  flutter build windows --release
  if ($LASTEXITCODE -ne 0) { throw 'flutter build windows failed' }
}

# ── Verify the Release folder is complete ───────────────────────────────────
$required = @(
  'task_ora.exe',
  'flutter_windows.dll',
  'data\app.so',
  'data\icudtl.dat',
  'data\flutter_assets\AssetManifest.bin'
)
foreach ($f in $required) {
  if (-not (Test-Path (Join-Path $release $f))) {
    throw "Release build incomplete: missing $f (run without -SkipFlutterBuild)"
  }
}
$exeVer = (Get-Item (Join-Path $release 'task_ora.exe')).VersionInfo.ProductVersion
if ($exeVer -and -not $exeVer.StartsWith($appVersion)) {
  throw "task_ora.exe is version $exeVer but pubspec says $full - rebuild without -SkipFlutterBuild"
}
$files = Get-ChildItem $release -Recurse -File
Write-Host ("Release folder OK: {0} files, {1:N1} MB" -f $files.Count, (($files | Measure-Object Length -Sum).Sum / 1MB))

# ── Compile installer ───────────────────────────────────────────────────────
$iscc = @(
  "$env:LOCALAPPDATA\Programs\Inno Setup 6\ISCC.exe",
  "${env:ProgramFiles(x86)}\Inno Setup 6\ISCC.exe",
  "$env:ProgramFiles\Inno Setup 6\ISCC.exe"
) | Where-Object { Test-Path $_ } | Select-Object -First 1
if (-not $iscc) { throw 'Inno Setup 6 not found. Install: winget install --id JRSoftware.InnoSetup -e' }

& $iscc "/DAppVersion=$appVersion" "/DAppBuild=$appBuild" (Join-Path $PSScriptRoot 'TaskOra.iss')
if ($LASTEXITCODE -ne 0) { throw 'ISCC failed' }

$out = Join-Path $root 'releases\TaskOra-Setup.exe'
$versioned = Join-Path $root "releases\TaskOra-Setup-$appVersion.exe"
Copy-Item $out $versioned -Force
Write-Host "Built: $out"
Write-Host "Copy:  $versioned"
