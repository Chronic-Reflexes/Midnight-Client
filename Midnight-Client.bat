<# : Midnight client launcher. The batch part is below; PowerShell reads this block as a comment.
@echo off
setlocal
title Midnight Client
set "MC_SELF=%~f0"
set "MC_ARG=%~1"
powershell -NoProfile -ExecutionPolicy Bypass -Command "$s = [IO.File]::ReadAllText($env:MC_SELF); & ([scriptblock]::Create($s))"
set "MC_RC=%errorlevel%"
if "%MC_RC%"=="99" if exist "%~f0.new" (
    move /y "%~f0.new" "%~f0" >nul
    "%~f0" %*
)
if not "%MC_RC%"=="0" (
    echo.
    echo Something went wrong, see the messages above.
    pause
)
endlocal
exit /b %MC_RC%
#>

# ---------------------------------------------------------------------------
# Midnight client launcher (PowerShell part)
#  1. updates itself if a newer launcher is published
#  2. finds Black Ops 3 (saved path, then known places for 5 seconds, then asks)
#  3. downloads boiii.exe from Ezz-lol/boiii-free if it is missing
#  4. installs or updates the Midnight client scripts from the public repo
#  5. starts BOIII
# Run it again any time: it only downloads what changed.
# ---------------------------------------------------------------------------

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

$LauncherVersion = '1.0.0'
$RepoOwner = 'Chronic-Reflexes'
$RepoName = 'Midnight-Client'
$Branch = 'main'
$BoiiiUrl = 'https://github.com/Ezz-lol/boiii-free/releases/latest/download/boiii.exe'
$SearchSeconds = 5

try {
	[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
} catch { }

$self = $env:MC_SELF
$dataDir = Join-Path $env:LOCALAPPDATA 'MidnightClient'
New-Item -ItemType Directory -Force -Path $dataDir | Out-Null
$savedPath = Join-Path $dataDir 'game_path.txt'

function Write-Step($text) {
	Write-Host ''
	Write-Host "== $text" -ForegroundColor Cyan
}

function New-WebClient {
	$wc = New-Object System.Net.WebClient
	$wc.Headers.Add('User-Agent', 'MidnightClient')
	$wc.Encoding = [System.Text.Encoding]::UTF8
	return $wc
}

function Get-Json($url) {
	$wc = New-WebClient
	try { return ($wc.DownloadString($url) | ConvertFrom-Json) } finally { $wc.Dispose() }
}

function Get-File($url, $dest) {
	$wc = New-WebClient
	try { $wc.DownloadFile($url, $dest) } finally { $wc.Dispose() }
}

function Get-Sha256($path) {
	return (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash.ToLowerInvariant()
}

# Join-Path fails on a drive that no longer exists (Steam often still lists removed
# libraries), so paths are joined as text and a missing drive just means "not here".
function Join-Safe($base, $child) { return ($base.TrimEnd('\') + '\' + $child) }

function Test-Safe($path) {
	try { return [bool](Test-Path -LiteralPath $path -ErrorAction Stop) } catch { return $false }
}

function Test-GameFolder($path) {
	if ([string]::IsNullOrWhiteSpace($path)) { return $false }
	return ((Test-Safe (Join-Safe $path 'BlackOps3.exe')) -or (Test-Safe (Join-Safe $path 'boiii.exe')))
}

# Accepts the game folder, or a Steam library / steamapps / common folder above it.
function Resolve-GameFolder($path) {
	if ([string]::IsNullOrWhiteSpace($path)) { return $null }
	$path = $path.Trim().Trim('"').TrimEnd('\')
	foreach ($t in @($path,
			(Join-Safe $path 'Call of Duty Black Ops III'),
			(Join-Safe $path 'common\Call of Duty Black Ops III'),
			(Join-Safe $path 'steamapps\common\Call of Duty Black Ops III'))) {
		if (Test-GameFolder $t) { return $t }
	}
	return $null
}

# Runs in a separate runspace so it can be abandoned after $SearchSeconds
# (a sleeping USB or network drive can make a single check hang).
$searchScript = {
	function Join-Safe($base, $child) { return ($base.TrimEnd('\') + '\' + $child) }
	function Test-Safe($path) {
		try { return [bool](Test-Path -LiteralPath $path -ErrorAction Stop) } catch { return $false }
	}
	function Test-GameFolder($path) {
		return ((Test-Safe (Join-Safe $path 'BlackOps3.exe')) -or (Test-Safe (Join-Safe $path 'boiii.exe')))
	}

	$candidates = New-Object System.Collections.Generic.List[string]
	$libraries = New-Object System.Collections.Generic.List[string]

	foreach ($key in @('HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\Steam App 311210',
			'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\Steam App 311210')) {
		try { $i = Get-ItemProperty -Path $key -ErrorAction Stop; if ($i.InstallLocation) { $candidates.Add($i.InstallLocation) } } catch { }
	}
	foreach ($key in @('HKCU:\Software\Valve\Steam', 'HKLM:\SOFTWARE\WOW6432Node\Valve\Steam', 'HKLM:\SOFTWARE\Valve\Steam')) {
		try {
			$i = Get-ItemProperty -Path $key -ErrorAction Stop
			foreach ($root in @($i.SteamPath, $i.InstallPath)) {
				if (-not $root) { continue }
				$root = $root -replace '/', '\'
				$libraries.Add($root)
				$vdf = Join-Safe $root 'steamapps\libraryfolders.vdf'
				if (Test-Safe $vdf) {
					foreach ($line in (Get-Content -LiteralPath $vdf)) {
						if ($line -match '"path"\s+"([^"]+)"') { $libraries.Add(($Matches[1] -replace '\\\\', '\')) }
					}
				}
			}
		} catch { }
	}

	$drives = @()
	try {
		$drives = [System.IO.DriveInfo]::GetDrives() | Where-Object {
			($_.DriveType -eq 'Fixed' -or $_.DriveType -eq 'Removable') -and $_.IsReady
		}
	} catch { }
	foreach ($d in $drives) {
		$r = $d.RootDirectory.FullName.TrimEnd('\')
		foreach ($sub in @('SteamLibrary', 'Steam', 'Program Files (x86)\Steam', 'Program Files\Steam',
				'Games\Steam', 'Games\SteamLibrary', 'Games')) {
			$libraries.Add("$r\$sub")
		}
		foreach ($sub in @('Call of Duty Black Ops III', 'Games\Call of Duty Black Ops III', 'Black Ops 3',
				'Games\Black Ops 3', 'BO3', 'Games\BO3')) {
			$candidates.Add("$r\$sub")
		}
	}
	foreach ($lib in $libraries) { $candidates.Add((Join-Safe $lib 'steamapps\common\Call of Duty Black Ops III')) }

	$seen = @{}
	foreach ($c in $candidates) {
		try {
			if (-not (Test-GameFolder $c)) { continue }
			$real = (Get-Item -LiteralPath $c -ErrorAction Stop).FullName.TrimEnd('\')
			if (-not $seen.ContainsKey($real.ToLowerInvariant())) {
				$seen[$real.ToLowerInvariant()] = $true
				$real
			}
		} catch { }
	}
}

function Find-GameFolders {
	$ps = [PowerShell]::Create()
	[void]$ps.AddScript($searchScript.ToString())
	$handle = $ps.BeginInvoke()
	if ($handle.AsyncWaitHandle.WaitOne($SearchSeconds * 1000)) {
		try { return @($ps.EndInvoke($handle) | ForEach-Object { "$_" }) } catch { return @() } finally { $ps.Dispose() }
	}
	try { [void]$ps.BeginStop($null, $null) } catch { }
	Write-Host "  Gave up searching after $SearchSeconds seconds." -ForegroundColor Yellow
	return @()
}

function Select-GameFolderDialog {
	try {
		Add-Type -AssemblyName System.Windows.Forms
		$dialog = New-Object System.Windows.Forms.FolderBrowserDialog
		$dialog.Description = 'Select your Call of Duty Black Ops III folder (the one with BlackOps3.exe)'
		$owner = New-Object System.Windows.Forms.Form
		$owner.TopMost = $true
		$owner.ShowInTaskbar = $false
		$owner.WindowState = 'Minimized'
		$owner.Show()
		$owner.Activate()
		try {
			if ($dialog.ShowDialog($owner) -eq [System.Windows.Forms.DialogResult]::OK) { return $dialog.SelectedPath }
		} finally { $owner.Close() }
	} catch { }
	return $null
}

function Test-SafeRelativePath($p) {
	return ($p -and $p -notmatch '\.\.' -and $p -notmatch ':' -and -not $p.StartsWith('/') -and -not $p.StartsWith('\'))
}

Write-Host "Midnight Client launcher v$LauncherVersion" -ForegroundColor Magenta

# ---- 1. Latest release info (and launcher self-update) ---------------------
Write-Step 'Checking for updates'
$manifest = $null
$base = $null
try {
	$ref = $Branch
	# A commit id gives an exact snapshot; raw links to a branch can lag a few minutes.
	try {
		$commit = Get-Json "https://api.github.com/repos/$RepoOwner/$RepoName/commits/$Branch"
		if ($commit.sha) { $ref = $commit.sha }
	} catch { }
	$base = "https://raw.githubusercontent.com/$RepoOwner/$RepoName/$ref"
	$manifest = Get-Json "$base/manifest.json"
	Write-Host "  Latest Midnight client: v$($manifest.version)"
} catch {
	Write-Host "  Could not reach GitHub ($($_.Exception.Message))." -ForegroundColor Yellow
	Write-Host '  Carrying on with what is already installed.' -ForegroundColor Yellow
}

if ($manifest -and $self -and $manifest.launcher_version -and
	([version]$manifest.launcher_version -gt [version]$LauncherVersion)) {
	Write-Host "  New launcher v$($manifest.launcher_version) found, updating myself..."
	$newSelf = "$self.new"
	try {
		Get-File "$base/Midnight-Client.bat" $newSelf
		if ($manifest.launcher_sha256 -and ((Get-Sha256 $newSelf) -ne $manifest.launcher_sha256)) {
			throw 'the download did not match the published launcher (GitHub may still be updating)'
		}
		exit 99
	} catch {
		Write-Host "  Launcher update skipped: $($_.Exception.Message)" -ForegroundColor Yellow
		Remove-Item -LiteralPath $newSelf -Force -ErrorAction SilentlyContinue
	}
}

# ---- 2. Find Black Ops 3 ---------------------------------------------------
Write-Step 'Finding Black Ops 3'
$game = $null

if ($env:MC_ARG) {
	$game = Resolve-GameFolder $env:MC_ARG
	if ($game) { Write-Host "  Using the folder you gave: $game" }
	else { Write-Host "  No Black Ops 3 in: $($env:MC_ARG)" -ForegroundColor Red }
}

if (-not $game) {
	$oldSaved = if ($self) { Join-Path (Split-Path $self -Parent) 'game_path.txt' } else { $null }
	foreach ($file in @($savedPath, $oldSaved)) {
		if ($file -and (Test-Safe $file)) {
			$game = Resolve-GameFolder (Get-Content -LiteralPath $file -Raw)
			if ($game) { Write-Host "  Using the saved folder: $game"; break }
		}
	}
}

if (-not $game) {
	Write-Host "  Searching your drives (up to $SearchSeconds seconds)..."
	$found = @(Find-GameFolders)
	if ($found.Count -eq 1) {
		$game = $found[0]
		Write-Host "  Found: $game"
	} elseif ($found.Count -gt 1) {
		Write-Host '  Found more than one Black Ops 3 folder:'
		for ($i = 0; $i -lt $found.Count; $i++) { Write-Host ('    [{0}] {1}' -f ($i + 1), $found[$i]) }
		$pick = Read-Host '  Type a number, or press Enter to type your own path'
		$n = 0
		if ([int]::TryParse($pick, [ref]$n) -and $n -ge 1 -and $n -le $found.Count) { $game = $found[$n - 1] }
	}
}

while (-not $game) {
	Write-Host ''
	Write-Host '  Could not find Black Ops 3 automatically.' -ForegroundColor Yellow
	Write-Host '  Paste the folder that has BlackOps3.exe and press Enter,' -ForegroundColor Yellow
	Write-Host '  or just press Enter to browse for it.' -ForegroundColor Yellow
	Write-Host '  (Steam: right-click Black Ops III > Manage > Browse local files, copy the address bar.)' -ForegroundColor DarkGray
	$typed = Read-Host '  Path (Q to quit)'
	if ($typed -eq 'q' -or $typed -eq 'Q') { Write-Host 'Cancelled.'; exit 1 }
	if ([string]::IsNullOrWhiteSpace($typed)) { $typed = Select-GameFolderDialog }
	if ([string]::IsNullOrWhiteSpace($typed)) { continue }
	$game = Resolve-GameFolder $typed
	if (-not $game) { Write-Host '  No BlackOps3.exe there. Try again.' -ForegroundColor Red }
}

Set-Content -LiteralPath $savedPath -Value $game -Encoding ascii

# ---- 3. boiii.exe ----------------------------------------------------------
$boiii = Join-Path $game 'boiii.exe'
if (-not (Test-Path -LiteralPath $boiii)) {
	Write-Step 'Downloading BOIII (boiii.exe) from Ezz-lol/boiii-free'
	$tmp = "$boiii.download"
	try {
		Get-File $BoiiiUrl $tmp
		$head = New-Object byte[] 2
		$fs = [IO.File]::OpenRead($tmp)
		try { [void]$fs.Read($head, 0, 2) } finally { $fs.Close() }
		if ((Get-Item -LiteralPath $tmp).Length -lt 1MB -or $head[0] -ne 0x4D -or $head[1] -ne 0x5A) {
			throw 'the download is not a valid program'
		}
		Move-Item -LiteralPath $tmp -Destination $boiii -Force
		Write-Host "  Installed: $boiii" -ForegroundColor Green
	} catch {
		Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
		Write-Host "  Could not download boiii.exe: $($_.Exception.Message)" -ForegroundColor Red
		Write-Host '  If your antivirus removed it, allow it and run this again, or download it from' -ForegroundColor Red
		Write-Host '  https://github.com/Ezz-lol/boiii-free/releases and put it next to BlackOps3.exe.' -ForegroundColor Red
		exit 1
	}
}

# ---- 4. Midnight client files ----------------------------------------------
$target = Join-Path $game 'boiii'
$stateFile = Join-Path $target 'midnight_client.json'
$installed = $null
if (Test-Safe $stateFile) {
	try { $installed = Get-Content -LiteralPath $stateFile -Raw | ConvertFrom-Json } catch { }
}
$installedVersion = if ($installed) { $installed.version } else { 'none' }

if ($manifest) {
	Write-Step 'Midnight client files'
	New-Item -ItemType Directory -Force -Path $target | Out-Null
	$stamp = Get-Date -Format 'yyyyMMdd_HHmmss'
	$backup = Join-Path $target "_client_install_backup\$stamp"
	$tmpDir = Join-Path $dataDir 'download'
	New-Item -ItemType Directory -Force -Path $tmpDir | Out-Null

	function Save-Backup($path, $relative) {
		$to = Join-Path $backup ($relative -replace '/', '\')
		New-Item -ItemType Directory -Force -Path (Split-Path $to -Parent) | Out-Null
		Copy-Item -LiteralPath $path -Destination $to -Force
	}

	$todo = @()
	foreach ($f in $manifest.files) {
		if (-not (Test-SafeRelativePath $f.path)) { continue }
		$local = Join-Path $target ($f.path -replace '/', '\')
		if ((Test-Path -LiteralPath $local) -and ((Get-Sha256 $local) -eq $f.sha256)) { continue }
		$todo += $f
	}

	$failed = 0
	$changed = 0
	foreach ($f in $todo) {
		$local = Join-Path $target ($f.path -replace '/', '\')
		$tmp = Join-Path $tmpDir ([IO.Path]::GetRandomFileName())
		try {
			$url = "$base/files/" + (($f.path -split '/' | ForEach-Object { [Uri]::EscapeDataString($_) }) -join '/')
			Get-File $url $tmp
			if ((Get-Sha256 $tmp) -ne $f.sha256) { throw 'download did not match (GitHub may still be updating)' }
			New-Item -ItemType Directory -Force -Path (Split-Path $local -Parent) | Out-Null
			if (Test-Path -LiteralPath $local) {
				try { (Get-Item -LiteralPath $local).IsReadOnly = $false } catch { }
				Save-Backup $local $f.path
			}
			Move-Item -LiteralPath $tmp -Destination $local -Force
			$changed++
			Write-Host "  updated  $($f.path)"
		} catch {
			$failed++
			Write-Host "  FAILED   $($f.path): $($_.Exception.Message)" -ForegroundColor Red
			Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
		}
	}

	# Files an older version installed that are no longer part of the client.
	$removed = 0
	if ($installed -and $installed.files) {
		$keep = @{}
		foreach ($f in $manifest.files) { $keep[$f.path.ToLowerInvariant()] = $true }
		foreach ($f in $installed.files) {
			if (-not (Test-SafeRelativePath $f.path) -or $keep.ContainsKey($f.path.ToLowerInvariant())) { continue }
			$local = Join-Path $target ($f.path -replace '/', '\')
			if (Test-Path -LiteralPath $local) {
				Save-Backup $local $f.path
				Remove-Item -LiteralPath $local -Force
				$removed++
				Write-Host "  removed  $($f.path)"
			}
		}
	}

	if ($failed -eq 0) {
		$manifest | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $stateFile -Encoding ascii
		if ($changed -eq 0 -and $removed -eq 0) {
			Write-Host "  Up to date (v$($manifest.version))." -ForegroundColor Green
		} else {
			Write-Host "  Updated v$installedVersion -> v$($manifest.version) ($changed updated, $removed removed)." -ForegroundColor Green
			if (Test-Path -LiteralPath $backup) { Write-Host "  Old copies saved in: $backup" -ForegroundColor DarkGray }
		}
	} else {
		Write-Host "  $failed file(s) failed. Run the launcher again in a few minutes." -ForegroundColor Yellow
	}
} elseif ($installed) {
	Write-Host "  Using installed Midnight client v$installedVersion." -ForegroundColor Yellow
} else {
	Write-Host '  The Midnight client is not installed yet and GitHub could not be reached.' -ForegroundColor Red
}

# ---- 5. Start the game -------------------------------------------------------
Write-Host ''
Write-Host 'Starting BOIII in 5 seconds. Press N to close without starting, any other key to start now.'
$start = $true
try {
	$deadline = (Get-Date).AddSeconds(5)
	while ((Get-Date) -lt $deadline) {
		if ([Console]::KeyAvailable) {
			$key = [Console]::ReadKey($true)
			if ($key.Key -eq 'N') { $start = $false }
			break
		}
		Start-Sleep -Milliseconds 100
	}
} catch { }

if ($start) {
	Start-Process -FilePath $boiii -WorkingDirectory $game
	Write-Host 'BOIII started. Have fun!' -ForegroundColor Green
	Start-Sleep -Seconds 2
}
exit 0
