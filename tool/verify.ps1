# Windows verification: package checks, app integration tests, and an
# optional physical-device probe and signed MSIX package.
# Reports and transcripts live outside the source tree under TEMP.
#
# Usage:
#   powershell -NoProfile -ExecutionPolicy Bypass -File tool\verify.ps1
#   powershell -NoProfile -ExecutionPolicy Bypass -File tool\verify.ps1 -SkipDevice
# Set NEOLINK_SIGNING_DIRECTORY for optional packaging. That directory must
# contain neolink.pfx and cert-password.txt; signing files stay outside Git.
# Keep this script ASCII for Windows PowerShell 5.1.

param(
  [switch]$SkipDevice,
  [int]$Cycles = 3,
  [string]$KillAt = 'none'
)

$repo = Split-Path -Parent $PSScriptRoot
$app = Join-Path $repo 'apps\desktop_app'
$started = Get-Date
$runTag = Get-Date -Format 'yyyyMMdd-HHmmss-fff'
$reportDir = Join-Path ([IO.Path]::GetTempPath()) "neolinker-verification\$runTag"
New-Item -ItemType Directory -Force -Path $reportDir | Out-Null
$results = New-Object System.Collections.Generic.List[object]
$script:failed = $false
$script:detectOut = ''

# Detached runs (WMI/scheduled task launch) may lose their stdout pipe;
# the transcript is the record that survives any launch weirdness.
$transcript = Join-Path $reportDir 'transcript.log'
Start-Transcript -Path $transcript -Append | Out-Null

function Invoke-Step {
  param([string]$Name, [scriptblock]$Body)
  Write-Host ""
  Write-Host "=== $Name ===" -ForegroundColor Cyan
  $sw = [Diagnostics.Stopwatch]::StartNew()
  $detail = ''
  try {
    $global:LASTEXITCODE = 0
    $out = & $Body 2>&1 | Out-String
    $tail = ($out -split "`r?`n" | Where-Object { $_ -ne '' } |
      Select-Object -Last 2) -join ' | '
    if ($LASTEXITCODE -eq 0) { $state = 'PASS' }
    else { $state = 'FAIL'; $script:failed = $true }
    $detail = $tail
    if ($tail -ne '') { Write-Host $tail }
  } catch {
    $state = 'FAIL'
    $detail = $_.Exception.Message
    $script:failed = $true
  }
  $sw.Stop()
  [void]$results.Add([pscustomobject]@{
    Step = $Name; State = $state
    Seconds = [math]::Round($sw.Elapsed.TotalSeconds); Detail = $detail
  })
  Write-Host "[$state] $Name ($([math]::Round($sw.Elapsed.TotalSeconds))s)"
}

Invoke-Step 'repository hygiene' {
  Set-Location $repo
  python3 tool/repository.py check
}

$projects = @((Get-ChildItem "$repo\packages" -Directory).FullName)
$projects += Join-Path $repo 'packages\ble_universal\example'
$projects += $app
foreach ($project in $projects) {
  $projectPath = $project
  Invoke-Step "pub get $projectPath" {
    Set-Location $projectPath
    flutter pub get
  }
  if (Test-Path "$projectPath\l10n.yaml") {
    Invoke-Step 'gen-l10n' { Set-Location $projectPath; flutter gen-l10n }
  }
  Invoke-Step "analyze $projectPath" {
    Set-Location $projectPath
    flutter analyze
  }
  Invoke-Step "test $projectPath" {
    Set-Location $projectPath
    flutter test
  }
}

Invoke-Step 'E2E real exe' {
  Set-Location $app
  flutter test integration_test\app_e2e_test.dart -d windows
}

if ($SkipDevice) {
  [void]$results.Add([pscustomobject]@{
    Step = 'real device probe'; State = 'SKIP'; Seconds = 0; Detail = '-SkipDevice'
  })
} else {
  Invoke-Step 'probe detect' {
    Set-Location $app
    $env:NL_PROBE_MODE = 'detect'
    # Absence of a device is a SKIP decided below, never a FAIL here.
    $script:detectOut = & flutter test integration_test\real_device_probe_test.dart -d windows 2>&1 | Out-String
    $global:LASTEXITCODE = 0
  }
  if ($script:detectOut -match 'RESULT=device-found') {
    Invoke-Step "probe full x$Cycles (killAt=$KillAt)" {
      Set-Location $app
      $env:NL_PROBE_MODE = 'full'
      $env:NL_PROBE_CYCLES = "$Cycles"
      $env:NL_PROBE_KILL_AT = $KillAt
      flutter test integration_test\real_device_probe_test.dart -d windows
    }
  } else {
    [void]$results.Add([pscustomobject]@{
      Step = 'real device probe'; State = 'SKIP'; Seconds = 0
      Detail = 'no CT-Prov advertisement (wake the device, rerun)'
    })
  }
  Remove-Item Env:NL_PROBE_MODE, Env:NL_PROBE_CYCLES, Env:NL_PROBE_KILL_AT -ErrorAction SilentlyContinue
}

# ---- msix installer (SKIP when the signing material is absent) ----
$signDir = $env:NEOLINK_SIGNING_DIRECTORY
if ($signDir -and (Test-Path "$signDir\neolink.pfx")) {
  Invoke-Step 'release build' {
    Set-Location $app
    flutter build windows --release --no-tree-shake-icons
  }
  Invoke-Step 'msix package' {
    Set-Location $app
    $certPw = (Get-Content "$signDir\cert-password.txt" -Raw).Trim()
    dart run msix:create --certificate-path "$signDir\neolink.pfx" --certificate-password $certPw
    $msix = Get-ChildItem "$app\build\msix\*.msix" | Select-Object -First 1
    $sig = Get-AuthenticodeSignature $msix.FullName
    Write-Output ("signed: " + $sig.Status + " " + $sig.SignerCertificate.Subject)
    if ($sig.Status -ne 'Valid') { $global:LASTEXITCODE = 1 }
  }
} else {
  [void]$results.Add([pscustomobject]@{
    Step = 'msix package'; State = 'SKIP'; Seconds = 0
    Detail = 'NEOLINK_SIGNING_DIRECTORY unset or missing neolink.pfx'
  })
}

# ---- gate record ----
$head = git -C $repo log --oneline -1
$file = Join-Path $reportDir 'report.md'
$lines = @()
$lines += "# Gate record - $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')"
$lines += ""
$lines += "- HEAD: $head"
$lines += "- Total: $([math]::Round(((Get-Date) - $started).TotalSeconds))s"
$lines += ""
$lines += "| Step | State | s | Detail |"
$lines += "|---|---|---|---|"
foreach ($r in $results) {
  $d = if ($r.Detail.Length -gt 90) { $r.Detail.Substring(0, 90) + '...' } else { $r.Detail }
  $lines += "| $($r.Step) | $($r.State) | $($r.Seconds) | $d |"
}
Set-Content -Path $file -Value ($lines -join "`r`n") -Encoding ASCII
Write-Host ""
Write-Host "Gate record: $file"
Write-Host ""
Stop-Transcript | Out-Null
if ($script:failed) {
  Write-Host "VERIFY: FAIL" -ForegroundColor Red
  exit 1
}
Write-Host "VERIFY: ALL GREEN" -ForegroundColor Green
exit 0
