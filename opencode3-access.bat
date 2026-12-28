@echo off
rem opencode3-access.bat — request access to OpenCode V3 (opencode3) and install it.
rem
rem This single file is what you send to people on Windows. It:
rem   1. Reads their GitHub username through the GitHub CLI ("gh", must be signed in).
rem   2. Sends an access request to the owner as an issue in the public
rem      opencode3-access repository.
rem   3. Waits while the owner approves or denies it in their dashboard.
rem   4. Once approved, downloads the compiled opencode3 binary for the machine,
rem      verifies its checksum, and sets up the opencode3 command on PATH.
rem   5. Later, "opencode3 update" checks the private opencode3-releases repository
rem      and installs the newest build.
rem
rem Nothing here contains a server address or personal IP: all traffic goes to
rem github.com through the authenticated GitHub CLI.
rem
rem Usage: opencode3-access.bat [--timeout SECONDS] [--poll SECONDS] [--home DIR]
rem                              [--bin-dir DIR] [--no-modify-path] [--help]
setlocal
set "OC3_ARGS=%*"
powershell -NoProfile -ExecutionPolicy Bypass -Command "$s=[IO.File]::ReadAllText('%~f0'); $m='#__OC3_PS__'; $i=$s.IndexOf($m); if($i -lt 0){ Write-Host 'broken script' -ForegroundColor Red; exit 1 }; & ([scriptblock]::Create($s.Substring($i + $m.Length)))"
exit /b %ERRORLEVEL%
#__OC3_PS__
$ErrorActionPreference = 'Continue'

function Write-Info([string]$Message) { Write-Host "==> $Message" -ForegroundColor Cyan }
function Write-Ok([string]$Message) { Write-Host $Message -ForegroundColor Green }
function Write-Warn([string]$Message) { Write-Host "warning: $Message" -ForegroundColor Yellow }
function Stop-WithError([string]$Message, [int]$Code = 1) { Write-Host "error: $Message" -ForegroundColor Red; exit $Code }

function Show-Usage {
  Write-Host 'opencode3-access.bat - request access to OpenCode V3 and install opencode3.'
  Write-Host ''
  Write-Host 'Usage:'
  Write-Host '  opencode3-access.bat [options]'
  Write-Host ''
  Write-Host 'Options:'
  Write-Host '  --timeout SECONDS   How long to wait for approval (default: 1800)'
  Write-Host '  --poll SECONDS      How often to check for approval (default: 10)'
  Write-Host '  --home DIR          Install directory (default: %LOCALAPPDATA%\opencode3)'
  Write-Host '  --bin-dir DIR       Where to put the opencode3.cmd launcher (default: <home>\bin)'
  Write-Host '  --no-modify-path    Do not add the launcher directory to your user PATH'
  Write-Host '  -h, --help          Show this help'
  Write-Host ''
  Write-Host 'Requirements: GitHub CLI (https://cli.github.com) signed in with "gh auth login".'
}

$argv = @()
if ($env:OC3_ARGS) {
  foreach ($m in [regex]::Matches($env:OC3_ARGS, '"([^"]*)"|(\S+)')) {
    if ($m.Groups[1].Success) { $argv += $m.Groups[1].Value } else { $argv += $m.Groups[2].Value }
  }
}

$TimeoutSec = 1800
$PollSec = 10
$Oc3HomeOpt = ''
$BinDirOpt = ''
$ModifyPath = $true

for ($i = 0; $i -lt $argv.Count; $i++) {
  $arg = [string]$argv[$i]
  if ($arg -eq '-h' -or $arg -eq '--help' -or $arg -eq '-Help') { Show-Usage; exit 0 }
  elseif ($arg -eq '--timeout' -or $arg -eq '-Timeout') {
    $i++
    if ($i -ge $argv.Count) { Write-Host 'error: --timeout needs a value' -ForegroundColor Red; exit 2 }
    $TimeoutSec = [int]$argv[$i]
  }
  elseif ($arg -like '--timeout=*') { $TimeoutSec = [int]$arg.Substring(10) }
  elseif ($arg -eq '--poll' -or $arg -eq '-Poll') {
    $i++
    if ($i -ge $argv.Count) { Write-Host 'error: --poll needs a value' -ForegroundColor Red; exit 2 }
    $PollSec = [int]$argv[$i]
  }
  elseif ($arg -like '--poll=*') { $PollSec = [int]$arg.Substring(7) }
  elseif ($arg -eq '--home' -or $arg -eq '-Home') {
    $i++
    if ($i -ge $argv.Count) { Write-Host 'error: --home needs a directory' -ForegroundColor Red; exit 2 }
    $Oc3HomeOpt = [string]$argv[$i]
  }
  elseif ($arg -like '--home=*') { $Oc3HomeOpt = $arg.Substring(7) }
  elseif ($arg -eq '--bin-dir' -or $arg -eq '-BinDir') {
    $i++
    if ($i -ge $argv.Count) { Write-Host 'error: --bin-dir needs a directory' -ForegroundColor Red; exit 2 }
    $BinDirOpt = [string]$argv[$i]
  }
  elseif ($arg -like '--bin-dir=*') { $BinDirOpt = $arg.Substring(10) }
  elseif ($arg -eq '--no-modify-path' -or $arg -eq '-NoModifyPath') { $ModifyPath = $false }
  else { Write-Host "error: unknown option: $arg (try --help)" -ForegroundColor Red; exit 2 }
}
if ($PollSec -lt 1) { Write-Host 'error: --poll must be greater than zero' -ForegroundColor Red; exit 2 }

$Owner = 'mobogreatthegreat'
$AccessRepo = $Owner + '/opencode3-access'
$DistRepo = $Owner + '/opencode3-releases'

$localAppData = $env:LOCALAPPDATA
if (-not $localAppData -and $env:USERPROFILE) { $localAppData = Join-Path $env:USERPROFILE 'AppData\Local' }
if (-not $localAppData) { $localAppData = $HOME }
if ($Oc3HomeOpt) { $Oc3Home = $Oc3HomeOpt }
elseif ($env:OPENCODE3_HOME) { $Oc3Home = $env:OPENCODE3_HOME }
else { $Oc3Home = Join-Path $localAppData 'opencode3' }
if ($BinDirOpt) { $BinDir = $BinDirOpt }
elseif ($env:OPENCODE3_BIN_DIR) { $BinDir = $env:OPENCODE3_BIN_DIR }
else { $BinDir = Join-Path $Oc3Home 'bin' }

if (-not (Get-Command gh -ErrorAction SilentlyContinue)) {
  Stop-WithError 'GitHub CLI (gh) is required. Install it from https://cli.github.com, then run: gh auth login'
}
& gh auth status *> $null
if ($LASTEXITCODE -ne 0) {
  Stop-WithError 'The GitHub CLI is not signed in. Run: gh auth login'
}
$rawUser = & gh api user --jq '.login' 2>$null
$username = ''
if ($LASTEXITCODE -eq 0 -and $rawUser) { $username = ([string]$rawUser).Trim() }
if (-not $username) { Stop-WithError 'Could not read your GitHub username from gh. Run: gh auth login' }
Write-Info "Signed in to GitHub as $username"

function Test-Access {
  & gh api ('repos/' + $DistRepo) *> $null
  return ($LASTEXITCODE -eq 0)
}

function Accept-Invitation {
  $raw = & gh api --paginate /user/repository_invitations 2>$null
  if ($LASTEXITCODE -ne 0 -or -not $raw) { return $false }
  try { $items = @($raw | ConvertFrom-Json) } catch { return $false }
  foreach ($item in $items) {
    if ($item.repository.full_name -eq $DistRepo) {
      & gh api -X PATCH ('/user/repository_invitations/' + [string]$item.id) *> $null
      if ($LASTEXITCODE -eq 0) { return $true }
    }
  }
  return $false
}

function Find-OpenIssue {
  $raw = & gh issue list -R $AccessRepo --state open --author $username --limit 50 --json number,title 2>$null
  if ($LASTEXITCODE -ne 0 -or -not $raw) { return $null }
  try { $items = @($raw | ConvertFrom-Json) } catch { return $null }
  foreach ($item in $items) {
    if ([string]$item.title -eq ('Access request: ' + $username)) { return [string]$item.number }
  }
  return $null
}

[void](Accept-Invitation)
$approved = $false
if (Test-Access) {
  Write-Ok 'Access to opencode3 is already granted.'
  $approved = $true
}
else {
  $issueNumber = Find-OpenIssue
  if ($issueNumber) {
    Write-Info "An open access request already exists (#$issueNumber)."
  }
  else {
    Write-Info "Sending an access request to $Owner..."
    $when = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
    $body = 'GitHub username: ' + $username + "`nPlatform: Windows " + $env:PROCESSOR_ARCHITECTURE + "`nRequested: " + $when + "`n`nAutomated access request from the opencode3 installer."
    $urlRaw = & gh issue create -R $AccessRepo --title ('Access request: ' + $username) --body $body 2>&1
    if ($LASTEXITCODE -ne 0) { Stop-WithError ('Could not send the access request: ' + [string]$urlRaw) 1 }
    $lines = @([string]$urlRaw -split "`n" | Where-Object { $_ -match '\S' })
    $issueUrl = $lines[-1].Trim()
    $issueNumber = ($issueUrl -split '/')[-1]
    Write-Ok ('Request sent: ' + $issueUrl)
  }
  $minutes = [math]::Ceiling($TimeoutSec / 60)
  Write-Info "Waiting for approval (up to $minutes min). Leave this window open."
  $deadline = (Get-Date).AddSeconds($TimeoutSec)
  while (-not $approved) {
    [void](Accept-Invitation)
    if (Test-Access) { $approved = $true; break }
    $stateRaw = & gh issue view $issueNumber -R $AccessRepo --json state --jq '.state' 2>$null
    if ($LASTEXITCODE -eq 0 -and $stateRaw -and ([string]$stateRaw).Trim() -eq 'CLOSED') {
      [void](Accept-Invitation)
      if (Test-Access) { $approved = $true; break }
      Stop-WithError 'Your access request was denied or closed by the owner.' 3
    }
    if ((Get-Date) -ge $deadline) {
      Stop-WithError ('Timed out waiting for approval. Run this script again to keep waiting (request #' + $issueNumber + ' is still open).') 4
    }
    Start-Sleep -Seconds $PollSec
  }
  Write-Ok 'Access approved.'
}

Write-Info "Setting up opencode3 in $Oc3Home"
New-Item -ItemType Directory -Path (Join-Path $Oc3Home 'bin') -Force | Out-Null
New-Item -ItemType Directory -Path $BinDir -Force | Out-Null

$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
[IO.File]::WriteAllText((Join-Path $Oc3Home 'config'), ('OWNER=' + $Owner + "`n" + 'DIST_REPO=' + $DistRepo + "`n"), $utf8NoBom)

$updateScript = @'
# opencode3 update — downloads and installs the newest opencode3 build for this machine.
# Usage: opencode3 update [--check] [--force] [--tag TAG]
$Oc3Home = if ($env:OPENCODE3_HOME) { $env:OPENCODE3_HOME } else { Split-Path -Parent $MyInvocation.MyCommand.Path }
$Owner = 'mobogreatthegreat'
$DistRepo = $Owner + '/opencode3-releases'

$configPath = Join-Path $Oc3Home 'config'
if (Test-Path -LiteralPath $configPath) {
  foreach ($line in Get-Content -LiteralPath $configPath) {
    if ($line -match '^\s*([A-Za-z_][A-Za-z0-9_]*)\s*=\s*"?([^"]*)"?\s*$') {
      $key = $Matches[1]
      $value = $Matches[2]
      if ($key -eq 'OWNER') { $Owner = $value }
      elseif ($key -eq 'DIST_REPO') { $DistRepo = $value }
    }
  }
}

function Write-Info([string]$Message) { Write-Host "==> $Message" -ForegroundColor Cyan }
function Write-Ok([string]$Message) { Write-Host $Message -ForegroundColor Green }
function Write-Warn([string]$Message) { Write-Host "warning: $Message" -ForegroundColor Yellow }
function Stop-WithError([string]$Message, [int]$Code = 1) { Write-Host "error: $Message" -ForegroundColor Red; exit $Code }

$Check = $false
$Force = $false
$Tag = ''
for ($i = 0; $i -lt $args.Count; $i++) {
  $arg = [string]$args[$i]
  $opt = $arg.TrimStart('-')
  if ($arg -like '--tag=*' -or $arg -like '-Tag=*') {
    $Tag = $arg.Substring($arg.IndexOf('=') + 1)
  }
  elseif ($opt -eq 'check' -or $opt -eq 'c') { $Check = $true }
  elseif ($opt -eq 'force' -or $opt -eq 'f') { $Force = $true }
  elseif ($opt -eq 'tag') {
    $i++
    if ($i -ge $args.Count) { Write-Host 'error: --tag needs a release tag' -ForegroundColor Red; exit 2 }
    $Tag = [string]$args[$i]
  }
  elseif ($opt -eq 'h' -or $opt -eq 'help') {
    Write-Host 'opencode3 update - download and install the newest opencode3 build.'
    Write-Host ''
    Write-Host 'Usage: opencode3 update [--check] [--force] [--tag TAG]'
    Write-Host '  --check      Only report whether an update is available'
    Write-Host '  --force      Reinstall even when the installed version matches'
    Write-Host '  --tag TAG    Install a specific release tag instead of the latest'
    exit 0
  }
  else { Write-Host "error: unknown option: $arg (try --help)" -ForegroundColor Red; exit 2 }
}

if (-not (Get-Command gh -ErrorAction SilentlyContinue)) {
  Stop-WithError 'GitHub CLI (gh) is required to update opencode3. Install it from https://cli.github.com, then run: gh auth login'
}
& gh auth status *> $null
if ($LASTEXITCODE -ne 0) {
  Stop-WithError 'The GitHub CLI is not signed in. Run: gh auth login, then run opencode3 update again.'
}

function Accept-Invitation {
  $raw = & gh api --paginate /user/repository_invitations 2>$null
  if ($LASTEXITCODE -ne 0 -or -not $raw) { return $false }
  try { $items = @($raw | ConvertFrom-Json) } catch { return $false }
  foreach ($item in $items) {
    if ($item.repository.full_name -eq $DistRepo) {
      & gh api -X PATCH ('/user/repository_invitations/' + [string]$item.id) *> $null
      if ($LASTEXITCODE -eq 0) { return $true }
    }
  }
  return $false
}

function Get-Release([string]$TagName) {
  $endpoint = 'repos/' + $DistRepo + '/releases/latest'
  if ($TagName) { $endpoint = 'repos/' + $DistRepo + '/releases/tags/' + $TagName }
  $json = & gh api $endpoint 2>$null
  if ($LASTEXITCODE -ne 0 -or -not $json) { return $null }
  try { return ($json | ConvertFrom-Json) } catch { return $null }
}

$release = Get-Release $Tag
if (-not $release) {
  [void](Accept-Invitation)
  $release = Get-Release $Tag
}
if (-not $release) {
  Stop-WithError ("Could not read the opencode3 release from " + $DistRepo + ". Your access may be pending, denied, or revoked, or gh may not be signed in.") 3
}

$tag = [string]$release.tag_name
$versionFile = Join-Path $Oc3Home 'VERSION'
$installed = ''
if (Test-Path -LiteralPath $versionFile) {
  $installed = ([string](Get-Content -LiteralPath $versionFile -TotalCount 1)).Trim()
}

if ($installed -eq $tag -and -not $Force) {
  Write-Ok "opencode3 is up to date ($tag)."
  exit 0
}

if ($Check) {
  if ($installed -eq $tag) { Write-Ok "opencode3 is up to date ($tag)." }
  else {
    $from = 'not installed'
    if ($installed) { $from = $installed }
    Write-Info "Update available: $from -> $tag"
  }
  exit 0
}

$arch = 'x64'
if ($env:PROCESSOR_ARCHITECTURE -eq 'ARM64') { $arch = 'arm64' }
$assetNames = @()
foreach ($assetItem in @($release.assets)) { $assetNames += [string]$assetItem.name }
$candidates = @('opencode3-windows-' + $arch + '.exe')
if ($assetNames -contains ('opencode3-windows-' + $arch + '-baseline.exe')) {
  $candidates += ('opencode3-windows-' + $arch + '-baseline.exe')
}

$tmpDir = Join-Path $env:TEMP ('opencode3-update-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $tmpDir -Force | Out-Null
$installedOk = $false
try {
  foreach ($asset in $candidates) {
    if ($assetNames -notcontains $asset) { continue }
    Write-Info "Downloading $asset ($tag)..."
    Get-ChildItem -LiteralPath $tmpDir -File -ErrorAction SilentlyContinue | Remove-Item -Force -ErrorAction SilentlyContinue
    & gh release download $tag -R $DistRepo -p $asset -p SHA256SUMS -D $tmpDir --clobber *> $null
    if ($LASTEXITCODE -ne 0) {
      Write-Warn "Could not download $asset; trying another build for this machine if one exists."
      continue
    }
    $assetPath = Join-Path $tmpDir $asset
    $sumsPath = Join-Path $tmpDir 'SHA256SUMS'
    if (-not (Test-Path -LiteralPath $assetPath) -or -not (Test-Path -LiteralPath $sumsPath)) {
      Write-Warn "Download for $asset was incomplete; trying another build if one exists."
      continue
    }
    $expected = $null
    foreach ($line in Get-Content -LiteralPath $sumsPath) {
      $parts = $line.Trim() -split '\s+'
      if ($parts.Count -ge 2) {
        $name = $parts[1].TrimStart('*')
        if ($name -eq $asset) { $expected = $parts[0]; break }
      }
    }
    if (-not $expected) {
      Write-Warn "SHA256SUMS has no entry for $asset; trying another build if one exists."
      continue
    }
    $actual = (Get-FileHash -Algorithm SHA256 -LiteralPath $assetPath).Hash
    if ($actual.ToLowerInvariant() -ne $expected.ToLowerInvariant()) {
      Stop-WithError "Checksum mismatch for $asset (expected $expected, got $actual)." 1
    }
    & $assetPath --version *> $null
    if ($LASTEXITCODE -ne 0) {
      Write-Warn "$asset does not run on this machine; trying another build if one exists."
      continue
    }
    $binDir = Join-Path $Oc3Home 'bin'
    New-Item -ItemType Directory -Path $binDir -Force | Out-Null
    $target = Join-Path $binDir 'opencode.exe'
    try {
      if (Test-Path -LiteralPath $target) { Remove-Item -LiteralPath $target -Force }
      Move-Item -LiteralPath $assetPath -Destination $target -Force
    } catch {
      Stop-WithError ("Could not replace " + $target + ". Close any running opencode3 windows and run opencode3 update again.") 1
    }
    [IO.File]::WriteAllText($versionFile, ($tag + "`n"))
    $installedOk = $true
    break
  }
} finally {
  Remove-Item -LiteralPath $tmpDir -Recurse -Force -ErrorAction SilentlyContinue
}

if (-not $installedOk) {
  Stop-WithError ("No usable opencode3 build was found for this machine in release " + $tag + ". Ask the owner to publish an asset for your Windows architecture.") 5
}

if ($installed -and $installed -ne $tag) { Write-Ok "opencode3 updated: $installed -> $tag" }
else { Write-Ok "opencode3 installed: $tag" }
exit 0
'@
[IO.File]::WriteAllText((Join-Path $Oc3Home 'update.ps1'), $updateScript, $utf8NoBom)

$wrapperTemplate = @'
@echo off
rem opencode3 launcher (managed by the opencode3-access installer)
setlocal EnableDelayedExpansion
set "OC3_HOME=__OC3_HOME__"
set "OPENCODE_DISABLE_CHANNEL_DB=1"
set "OPENCODE_DISABLE_AUTOUPDATE=1"
if /I "%~1"=="update" goto oc3_update
if /I "%~1"=="upgrade" goto oc3_update
"%OC3_HOME%\bin\opencode.exe" %*
exit /b %ERRORLEVEL%
:oc3_update
shift
set "OC3_ARGS="
:oc3_loop
if "%~1"=="" goto oc3_run_update
set "OC3_ARGS=!OC3_ARGS! "%~1""
shift
goto oc3_loop
:oc3_run_update
powershell -NoProfile -ExecutionPolicy Bypass -File "%OC3_HOME%\update.ps1" !OC3_ARGS!
exit /b %ERRORLEVEL%
'@
$wrapperPath = Join-Path $BinDir 'opencode3.cmd'
if ((Test-Path -LiteralPath $wrapperPath) -and -not (Select-String -LiteralPath $wrapperPath -Pattern 'oc3_update' -Quiet)) {
  Copy-Item -LiteralPath $wrapperPath -Destination ($wrapperPath + '.backup') -Force
  Write-Warn ('Backed up the existing ' + $wrapperPath + ' to ' + $wrapperPath + '.backup')
}
[IO.File]::WriteAllText($wrapperPath, $wrapperTemplate.Replace('__OC3_HOME__', $Oc3Home), $utf8NoBom)

$pathAdded = $false
if ($ModifyPath) {
  $userPath = [Environment]::GetEnvironmentVariable('Path', 'User')
  if (-not $userPath) { $userPath = '' }
  $parts = @($userPath -split ';' | Where-Object { $_ -ne '' })
  if ($parts -notcontains $BinDir) {
    $trimmed = $userPath.TrimEnd(';')
    $newPath = $BinDir
    if ($trimmed) { $newPath = $trimmed + ';' + $BinDir }
    [Environment]::SetEnvironmentVariable('Path', $newPath, 'User')
    $pathAdded = $true
    Write-Info "Added $BinDir to your user PATH; open a new terminal to use it there."
  }
} else {
  Write-Warn "$BinDir is not on PATH; add it manually to use opencode3."
}

Write-Info 'Downloading the latest opencode3 build...'
& powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $Oc3Home 'update.ps1') '--force'
if ($LASTEXITCODE -ne 0) { Stop-WithError 'opencode3 download or installation failed.' 1 }

$binary = Join-Path (Join-Path $Oc3Home 'bin') 'opencode.exe'
$versionOut = & $binary --version 2>$null
if ($LASTEXITCODE -eq 0 -and $versionOut) {
  Write-Ok ('Installed ' + ([string]($versionOut | Select-Object -First 1)).Trim())
}

Write-Host ''
Write-Host 'OpenCode V3 is ready.'
Write-Host ''
Write-Host '  Start it:   opencode3'
Write-Host '  Update it:  opencode3 update'
Write-Host '  Check only: opencode3 update --check'
Write-Host ''
if ($pathAdded) {
  Write-Host "$BinDir was added to your user PATH; open a new terminal first if 'opencode3' is not found."
} elseif (-not $ModifyPath) {
  Write-Host "Add $BinDir to your PATH to run opencode3."
}
exit 0