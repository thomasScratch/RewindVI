<#
.SYNOPSIS
  RewindVI installer backend and ViceHook runtime helper.

.DESCRIPTION
  Default action ('ViceHook') keeps ViceHook.dll and ViceLuau.asi current from
  the official ViceHook repository (https://github.com/0x000NULL/vicehook), never
  from RewindVI's repository.

  Additional actions used by install.bat (paths passed via environment variables
  to avoid cmd.exe quoting/injection/codepage bugs):
    -Action RunInstall    : single-process resolve -> verify -> ViceHook -> install
    -Action RunUninstall  : single-process resolve -> safe uninstall
    -Action VerifyPayload : validate SHA256SUMS.txt strictly (no traversal/ADS/links)
    -Action Install       : check locks/game, back up, atomically install Luau +
                            RewindVI.asi, migrate legacy RewindVI_INI.asi /
                            RewindVI_Rewind.asi into RewindVI-backup\, prune
                            stale modules, write RewindVI.version + path.txt,
                            rollback on failure
    -Action Uninstall     : remove ONLY RewindVI files (preserves RewindVI.ini,
                            ViceHook.dll, ViceLuau.asi, scripts\, other mods)
    -Action ResolveMods   : resolve/detect/prompt mods folder
#>
param(
  [ValidateSet('ViceHook', 'RunInstall', 'RunUninstall', 'VerifyPayload', 'Install', 'Uninstall', 'ResolveMods')]
  [string]$Action = 'ViceHook',
  [string]$ModsFolder,
  [string]$UiMode = '',
  [switch]$ConfirmUninstall,
  [switch]$RemoveDeps,
  [switch]$KeepDeps,
  [switch]$Yes,
  [switch]$DryRun,
  [switch]$Detailed
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
if (Test-Path variable:PSNativeCommandUseErrorActionPreference) {
  $PSNativeCommandUseErrorActionPreference = $false
}

$secProto = [Net.SecurityProtocolType]::Tls12
if ([Enum]::GetNames([Net.SecurityProtocolType]) -contains 'Tls13') {
  $secProto = $secProto -bor [Net.SecurityProtocolType]::Tls13
}
[Net.ServicePointManager]::SecurityProtocol = $secProto

$ViceHookRepo = '0x000NULL/vicehook'
$BundleUrl = "https://github.com/$ViceHookRepo/releases/latest/download/vicehook-bundle.json"
$RequiredViceHookBaseNames = @('ViceHook.dll', 'ViceLuau.asi')
$ViceMenuAsiName = 'ViceMenu.asi'
$RewindViBinaryName = 'RewindVI.asi'
$LegacyRewindViAsiNames = @('RewindVI_INI.asi', 'RewindVI_Rewind.asi')
$AllRewindViBinaryNames = @($RewindViBinaryName) + $LegacyRewindViAsiNames
$SharedDepNames = @('ViceHook.dll', 'ViceLuau.asi', 'ViceMenu.asi')
$OtherModExtensions = @('.asi', '.dll', '.luau', '.lua')
$script:ManualGuidePrinted = $false
$UserAgent = 'RewindVI-installer'
$MaxJsonBytes = 1048576
$MaxViceHookZipBytes = 262144000
$MaxZipEntries = 500
$MaxZipExtractBytes = 314572800
$MaxBinaryBytes = 67108864
$MaxLuauBytes = 262144
$MaxRedirects = 5
$KnownGameProcessNames = @(
  'vodka', 'vodka-launcher', 'tequila', 'tequila-native',
  'gta6', 'gtavi', 'gta6_pc', 'gtavi_pc',
  'playgtavi', 'playgta6', 'larp', 'victory', 'darner'
)

function Get-Sha256([string]$Path) {
  return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()
}

function Read-TextTrimmed([string]$Path) {
  if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return '' }
  $text = [IO.File]::ReadAllText($Path, [Text.Encoding]::UTF8)
  if ($null -eq $text) { return '' }
  if ($text.Length -gt 0 -and $text[0] -eq [char]0xFEFF) { $text = $text.Substring(1) }
  return $text.Trim()
}

function Write-Utf8NoBomAtomic([string]$Path, [string]$Content) {
  $parent = Split-Path -Parent $Path
  if ($parent -and -not (Test-Path -LiteralPath $parent -PathType Container)) {
    [IO.Directory]::CreateDirectory($parent) | Out-Null
  }
  $tmp = "$Path." + [Guid]::NewGuid().ToString('N').Substring(0, 8) + '.tmp'
  $utf8NoBom = New-Object Text.UTF8Encoding($false)
  try {
    [IO.File]::WriteAllText($tmp, $Content, $utf8NoBom)
    Move-Item -LiteralPath $tmp -Destination $Path -Force
  } catch {
    if (Test-Path -LiteralPath $tmp) {
      Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
    }
    throw
  }
}

function Test-ReparsePoint([string]$Path) {
  if (-not (Test-Path -LiteralPath $Path)) { return $false }
  $item = Get-Item -LiteralPath $Path -Force
  return [bool]($item.Attributes -band [IO.FileAttributes]::ReparsePoint)
}

function Assert-NoReparseInside([string]$RootDir, [string]$TargetPath) {
  $rootFull = [IO.Path]::GetFullPath($RootDir).TrimEnd('\')
  $targetFull = [IO.Path]::GetFullPath($TargetPath)
  $rootPrefix = $rootFull + '\'
  if (-not $targetFull.StartsWith($rootPrefix, [StringComparison]::OrdinalIgnoreCase) -and
      -not $targetFull.Equals($rootFull, [StringComparison]::OrdinalIgnoreCase)) {
    throw "Path escapes allowed root: `"$TargetPath`""
  }
  if ($targetFull.Equals($rootFull, [StringComparison]::OrdinalIgnoreCase)) { return }
  $rel = $targetFull.Substring($rootPrefix.Length)
  $cur = $rootFull
  foreach ($seg in ($rel -split '\\')) {
    if (-not $seg) { continue }
    $cur = Join-Path $cur $seg
    if ((Test-Path -LiteralPath $cur) -and (Test-ReparsePoint $cur)) {
      throw "Refusing to traverse symlink/reparse point: `"$cur`""
    }
  }
}

function Test-AllowedGitHubHost([string]$HostName) {
  if (-not $HostName) { return $false }
  $h = $HostName.ToLowerInvariant()
  if ($h -eq 'github.com' -or $h -eq 'codeload.github.com') { return $true }
  if ($h -eq 'objects.githubusercontent.com' -or
      $h -eq 'release-assets.githubusercontent.com' -or
      $h -eq 'github-releases.githubusercontent.com') {
    return $true
  }
  return $false
}

function Assert-SafeHttpsGitHubUri([string]$UriText) {
  if (-not $UriText -or $UriText.StartsWith('-')) {
    throw "Invalid download URL: `"$UriText`""
  }
  $u = $null
  if (-not [Uri]::TryCreate($UriText, [UriKind]::Absolute, [ref]$u)) {
    throw "Malformed download URL: `"$UriText`""
  }
  if ($u.Scheme -ne 'https') {
    throw "Refusing non-HTTPS download URL: `"$UriText`""
  }
  if ($u.UserInfo) {
    throw "Refusing download URL with embedded credentials: `"$UriText`""
  }
  if (-not (Test-AllowedGitHubHost $u.Host)) {
    throw "Refusing download from unexpected host: `"$($u.Host)`""
  }
  return $u
}

function Invoke-CurlDownload([string]$Uri, [string]$OutFile, [int64]$MaxBytes) {
  $null = Assert-SafeHttpsGitHubUri $Uri
  $curlPath = $null
  if ($env:SystemRoot) {
    $sys = Join-Path $env:SystemRoot 'System32\curl.exe'
    if (Test-Path -LiteralPath $sys -PathType Leaf) { $curlPath = $sys }
  }
  if (-not $curlPath) {
    $cmd = Get-Command curl.exe -ErrorAction SilentlyContinue
    if ($cmd) { $curlPath = $cmd.Source }
  }
  if (-not $curlPath) { return $false }

  for ($i = 1; $i -le 3; $i++) {
    if (Test-Path -LiteralPath $OutFile) { Remove-Item -LiteralPath $OutFile -Force -ErrorAction SilentlyContinue }
    $curlArgs = @(
      '--fail', '--silent', '--show-error', '--location',
      '--proto', '=https', '--proto-redir', '=https',
      '--max-redirs', [string]$MaxRedirects,
      '--max-filesize', [string]$MaxBytes,
      '--connect-timeout', '20', '--max-time', '300',
      '-A', $UserAgent,
      '-w', '%{url_effective}',
      '-o', $OutFile,
      '--', $Uri
    )
    $effective = & $curlPath @curlArgs 2>$null
    $code = $LASTEXITCODE
    if ($code -eq 0 -and (Test-Path -LiteralPath $OutFile -PathType Leaf)) {
      $effStr = (@($effective) -join '').Trim()
      if ($effStr) {
        try {
          $null = Assert-SafeHttpsGitHubUri $effStr
        } catch {
          Remove-Item -LiteralPath $OutFile -Force -ErrorAction SilentlyContinue
          throw
        }
      }
      $len = (Get-Item -LiteralPath $OutFile).Length
      if ($len -gt 0 -and $len -le $MaxBytes) {
        return $true
      }
      Remove-Item -LiteralPath $OutFile -Force -ErrorAction SilentlyContinue
      if ($len -gt $MaxBytes) {
        throw "Downloaded file exceeds size limit ($len > $MaxBytes bytes)"
      }
    }
    if ($i -lt 3) { Start-Sleep -Seconds 2 }
  }
  return $false
}

function Invoke-HttpDownloadStrict([string]$Uri, [string]$OutFile, [int64]$MaxBytes, [int]$TimeoutMs) {
  $cur = Assert-SafeHttpsGitHubUri $Uri
  for ($hop = 0; $hop -le $MaxRedirects; $hop++) {
    $req = [Net.HttpWebRequest]::Create($cur)
    $req.Method = 'GET'
    $req.UserAgent = $UserAgent
    $req.AllowAutoRedirect = $false
    $req.Timeout = $TimeoutMs
    $req.ReadWriteTimeout = $TimeoutMs
    $resp = $null
    try {
      $resp = [Net.HttpWebResponse]$req.GetResponse()
      $status = [int]$resp.StatusCode
      if ($status -in @(301, 302, 303, 307, 308)) {
        $loc = $resp.Headers['Location']
        if (-not $loc) { throw "HTTP $status redirect missing Location header" }
        $nextUri = New-Object Uri($cur, $loc)
        $cur = Assert-SafeHttpsGitHubUri $nextUri.AbsoluteUri
        continue
      }
      if ($status -lt 200 -or $status -ge 300) {
        throw "HTTP $status downloading $($cur.AbsoluteUri)"
      }
      if ($resp.ContentLength -gt $MaxBytes) {
        throw "Remote content exceeds size limit ($($resp.ContentLength) > $MaxBytes bytes)"
      }
      $inStream = $resp.GetResponseStream()
      $outStream = [IO.File]::Open($OutFile, [IO.FileMode]::Create, [IO.FileAccess]::Write, [IO.FileShare]::None)
      try {
        $buf = New-Object byte[] 65536
        [int64]$total = 0
        while ($true) {
          $read = $inStream.Read($buf, 0, $buf.Length)
          if ($read -le 0) { break }
          $total += $read
          if ($total -gt $MaxBytes) {
            throw "Downloaded stream exceeds size limit (> $MaxBytes bytes)"
          }
          $outStream.Write($buf, 0, $read)
        }
      } finally {
        $outStream.Dispose()
        $inStream.Dispose()
      }
      if ((Get-Item -LiteralPath $OutFile).Length -le 0) {
        throw "Empty response from $($cur.AbsoluteUri)"
      }
      return
    } catch {
      if (Test-Path -LiteralPath $OutFile) {
        Remove-Item -LiteralPath $OutFile -Force -ErrorAction SilentlyContinue
      }
      throw
    } finally {
      if ($null -ne $resp) { $resp.Dispose() }
    }
  }
  throw "Too many HTTP redirects (> $MaxRedirects)"
}

function Get-UrlText([string]$Uri) {
  $null = Assert-SafeHttpsGitHubUri $Uri
  $tmp = Join-Path ([IO.Path]::GetTempPath()) ('RewindVI-net-' + [Guid]::NewGuid().ToString('N') + '.tmp')
  try {
    if (Invoke-CurlDownload $Uri $tmp $MaxJsonBytes) {
      return [IO.File]::ReadAllText($tmp, [Text.Encoding]::UTF8)
    }
    $last = $null
    for ($i = 1; $i -le 3; $i++) {
      try {
        Invoke-HttpDownloadStrict $Uri $tmp $MaxJsonBytes 30000
        return [IO.File]::ReadAllText($tmp, [Text.Encoding]::UTF8)
      } catch {
        $last = $_
        if ($_.Exception.Message -match '^Refusing ') { throw }
        if ($i -lt 3) { Start-Sleep -Seconds 2 }
      }
    }
    throw $last.Exception
  } finally {
    if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue }
  }
}

function Save-UrlToFile([string]$Uri, [string]$Destination, [int64]$MaxBytes) {
  $null = Assert-SafeHttpsGitHubUri $Uri
  if (Invoke-CurlDownload $Uri $Destination $MaxBytes) { return }
  $last = $null
  for ($i = 1; $i -le 3; $i++) {
    try {
      Invoke-HttpDownloadStrict $Uri $Destination $MaxBytes 300000
      if (Test-Path -LiteralPath $Destination -PathType Leaf) { return }
    } catch {
      $last = $_
      if ($_.Exception.Message -match '^Refusing ') { throw }
      if (Test-Path -LiteralPath $Destination) { Remove-Item -LiteralPath $Destination -Force -ErrorAction SilentlyContinue }
      if ($i -lt 3) { Start-Sleep -Seconds 2 }
    }
  }
  if ($last) { throw $last.Exception }
  throw 'download failed'
}

function Expand-ZipSafe([string]$ZipPath, [string]$DestinationPath, [int64]$MaxTotalBytes, [int]$MaxEntries) {
  Add-Type -AssemblyName System.IO.Compression
  Add-Type -AssemblyName System.IO.Compression.FileSystem
  [IO.Directory]::CreateDirectory($DestinationPath) | Out-Null
  $destFull = [IO.Path]::GetFullPath($DestinationPath).TrimEnd('\')
  $destPrefix = $destFull + '\'
  $seenFiles = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
  [int64]$totalBytes = 0
  $entryCount = 0

  $zip = [IO.Compression.ZipFile]::OpenRead($ZipPath)
  try {
    foreach ($entry in $zip.Entries) {
      $entryCount++
      if ($entryCount -gt $MaxEntries) {
        throw "Archive exceeds maximum entry count ($MaxEntries)"
      }
      $rawName = $entry.FullName
      if (-not $rawName -or $rawName.IndexOf([char]0) -ge 0) {
        throw 'Archive contains invalid empty or NUL entry name'
      }
      # Reject Unix symlink entries (S_IFLNK = 0xA000).
      $unixMode = (($entry.ExternalAttributes -shr 16) -band 0xF000)
      if ($unixMode -eq 0xA000) {
        throw "Archive contains disallowed symlink entry: `"$rawName`""
      }
      if ($rawName.Contains(':') -or $rawName.StartsWith('/') -or $rawName.StartsWith('\')) {
        throw "Archive contains unsafe absolute or ADS entry path: `"$rawName`""
      }
      $norm = $rawName.Replace('/', '\')
      $isDir = $norm.EndsWith('\')
      $parts = @($norm.Split('\') | Where-Object { $_ -ne '' })
      if ($parts.Count -eq 0) {
        if ($isDir) { continue }
        throw "Archive contains empty entry path: `"$rawName`""
      }
      foreach ($seg in $parts) {
        if ($seg -eq '.' -or $seg -eq '..') {
          throw "Archive contains disallowed path traversal segment: `"$rawName`""
        }
      }
      $relWin = $parts -join '\'
      $targetPath = [IO.Path]::GetFullPath((Join-Path $destFull $relWin))
      if (-not $targetPath.StartsWith($destPrefix, [StringComparison]::OrdinalIgnoreCase)) {
        throw "Archive entry escapes destination directory: `"$rawName`""
      }
      Assert-NoReparseInside $destFull $targetPath

      if ($isDir) {
        [IO.Directory]::CreateDirectory($targetPath) | Out-Null
        continue
      }
      if (-not $seenFiles.Add($targetPath)) {
        throw "Archive contains duplicate entry: `"$rawName`""
      }
      $parentDir = Split-Path -Parent $targetPath
      if ($parentDir) {
        [IO.Directory]::CreateDirectory($parentDir) | Out-Null
      }
      $inStream = $entry.Open()
      $outStream = [IO.File]::Open($targetPath, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None)
      try {
        $buf = New-Object byte[] 65536
        while ($true) {
          $read = $inStream.Read($buf, 0, $buf.Length)
          if ($read -le 0) { break }
          $totalBytes += $read
          if ($totalBytes -gt $MaxTotalBytes) {
            throw "Archive uncompressed data exceeds limit ($MaxTotalBytes bytes)"
          }
          $outStream.Write($buf, 0, $read)
        }
      } finally {
        $outStream.Dispose()
        $inStream.Dispose()
      }
    }
  } finally {
    $zip.Dispose()
  }
}

function Trim-TrailingSlashSafe([string]$Path) {
  if (-not $Path) { return '' }
  $p = $Path.Trim()
  while ($p.EndsWith('\') -and $p -notmatch '^[A-Za-z]:\\$') {
    $p = $p.Substring(0, $p.Length - 1)
  }
  return $p
}

function Normalize-FullPath([string]$Path) {
  if (-not $Path) { return '' }
  $clean = $Path.Trim().Trim('"')
  if (-not $clean) { return '' }
  try {
    return (Trim-TrailingSlashSafe ([IO.Path]::GetFullPath($clean)))
  } catch {
    return (Trim-TrailingSlashSafe $clean)
  }
}

function Resolve-ModsFolderCandidate([string]$Given) {
  if (-not $Given) { return $null }
  $p = Trim-TrailingSlashSafe ($Given.Trim().Trim('"'))
  if (-not $p -or -not (Test-Path -LiteralPath $p -PathType Container)) { return $null }
  $item = Get-Item -LiteralPath $p
  $full = Trim-TrailingSlashSafe $item.FullName
  if ($item.Name -ieq 'mods') { return $full }
  if ((Test-Path -LiteralPath (Join-Path $full 'ViceHook.dll')) -or
      (Test-Path -LiteralPath (Join-Path $full 'ViceLuau.asi')) -or
      (Test-Path -LiteralPath (Join-Path $full 'ViceMenu.asi')) -or
      (Test-Path -LiteralPath (Join-Path $full 'ViceHook.log')) -or
      (Test-Path -LiteralPath (Join-Path $full $RewindViBinaryName)) -or
      (Test-Path -LiteralPath (Join-Path $full 'RewindVI_INI.asi')) -or
      (Test-Path -LiteralPath (Join-Path $full 'RewindVI_Rewind.asi')) -or
      (Test-Path -LiteralPath (Join-Path $full 'RewindVI.version')) -or
      (Test-Path -LiteralPath (Join-Path $full 'scripts') -PathType Container)) {
    return $full
  }
  $childMods = Join-Path $full 'mods'
  if (Test-Path -LiteralPath $childMods -PathType Container) {
    return (Trim-TrailingSlashSafe (Get-Item -LiteralPath $childMods).FullName)
  }
  $parentDir = Split-Path -Parent $full
  if ($parentDir) {
    if ((Test-Path -LiteralPath (Join-Path $parentDir 'ViceHook.dll')) -or
        (Test-Path -LiteralPath (Join-Path $parentDir 'ViceLuau.asi')) -or
        (Test-Path -LiteralPath (Join-Path $parentDir 'ViceMenu.asi')) -or
        (Test-Path -LiteralPath (Join-Path $parentDir $RewindViBinaryName)) -or
        (Test-Path -LiteralPath (Join-Path $parentDir 'RewindVI_INI.asi')) -or
        (Test-Path -LiteralPath (Join-Path $parentDir 'RewindVI_Rewind.asi')) -or
        (Test-Path -LiteralPath (Join-Path $parentDir 'RewindVI.version'))) {
      return (Trim-TrailingSlashSafe (Get-Item -LiteralPath $parentDir).FullName)
    }
  }
  return $null
}

function Get-LauncherLabel([string]$ResolvedPath, [string]$HintLabel) {
  if ($ResolvedPath) {
    $parent = Split-Path -Parent $ResolvedPath
    $parentName = if ($parent) { Split-Path -Leaf $parent } else { '' }
    if ($parentName -ieq 'tequila' -or $parentName -ieq 'teqila' -or $ResolvedPath -match '(?i)\\teq?uila\\') { return 'Tequila' }
    if ($parentName -ieq 'VODKA' -or $ResolvedPath -match '(?i)\\VODKA\\') { return 'VODKA' }
    if ($parentName -ieq 'larp' -or $ResolvedPath -match '(?i)\\larp\\') { return 'larp' }
    if ($parentName -ieq 'victory' -or $ResolvedPath -match '(?i)\\victory\\') { return 'VIctory' }
    if ($parentName -ieq 'darner' -or $ResolvedPath -match '(?i)\\darner\\') { return 'darner' }
    if ($HintLabel) { return $HintLabel }
    if ($parentName) { return $parentName }
  }
  if ($HintLabel) { return $HintLabel }
  return 'Saved'
}

function Get-TequilaModsCandidates {
  $cands = @()
  if ($env:APPDATA) {
    $cfgPath = Join-Path $env:APPDATA 'app.tequila.launcher\launcher-config.json'
    if ((Test-Path -LiteralPath $cfgPath -PathType Leaf) -and -not (Test-ReparsePoint $cfgPath)) {
      try {
        $cfg = [IO.File]::ReadAllText($cfgPath, [Text.Encoding]::UTF8) | ConvertFrom-Json
        $larpExe = if ($cfg -and $cfg.paths) { [string]$cfg.paths.larpExe } else { '' }
        if ($larpExe -and (Test-Path -LiteralPath $larpExe -PathType Leaf)) {
          $cands += (Join-Path (Split-Path -Parent $larpExe) 'mods')
        }
      } catch {}
    }
  }
  if ($env:USERPROFILE) {
    $lnkPath = Join-Path $env:USERPROFILE 'Desktop\Tequila.lnk'
    if ((Test-Path -LiteralPath $lnkPath -PathType Leaf) -and -not (Test-ReparsePoint $lnkPath)) {
      try {
        $sh = New-Object -ComObject WScript.Shell
        $target = $sh.CreateShortcut($lnkPath).TargetPath
        if ($target -and (Test-Path -LiteralPath $target -PathType Leaf)) {
          $cands += (Join-Path (Split-Path -Parent $target) 'mods')
        }
      } catch {}
    }
  }
  if ($env:LOCALAPPDATA) {
    $cands += (Join-Path $env:LOCALAPPDATA 'tequila\mods')
    $cands += (Join-Path $env:LOCALAPPDATA 'teqila\mods')
  }
  return $cands
}

function Get-DetectedModsEntries {
  $raw = @()
  if ($env:LOCALAPPDATA) {
    $stateFile = Join-Path $env:LOCALAPPDATA 'RewindVI\path.txt'
    if ((Test-Path -LiteralPath $stateFile -PathType Leaf) -and -not (Test-ReparsePoint $stateFile)) {
      $saved = Read-TextTrimmed $stateFile
      if ($saved) { $raw += @{ Path = $saved; Hint = 'Saved' } }
    }
  }
  foreach ($tq in @(Get-TequilaModsCandidates)) {
    if ($tq) { $raw += @{ Path = $tq; Hint = 'Tequila' } }
  }
  if ($env:LARP_MODS_DIR) { $raw += @{ Path = $env:LARP_MODS_DIR; Hint = 'larp' } }
  if ($env:LOCALAPPDATA) {
    $raw += @{ Path = (Join-Path $env:LOCALAPPDATA 'VODKA\mods'); Hint = 'VODKA' }
    $raw += @{ Path = (Join-Path $env:LOCALAPPDATA 'larp\mods'); Hint = 'larp' }
    $raw += @{ Path = (Join-Path $env:LOCALAPPDATA 'victory\mods'); Hint = 'VIctory' }
  }
  if ($env:DARNER_HOME) { $raw += @{ Path = (Join-Path $env:DARNER_HOME 'mods'); Hint = 'darner' } }
  if ($env:LOCALAPPDATA) { $raw += @{ Path = (Join-Path $env:LOCALAPPDATA 'darner\mods'); Hint = 'darner' } }

  # Quick top-level checks on common roots (no recursive disk crawl).
  $roots = @()
  if ($env:ProgramFiles) { $roots += $env:ProgramFiles }
  if (${env:ProgramFiles(x86)}) { $roots += ${env:ProgramFiles(x86)} }
  if ($env:USERPROFILE) { $roots += $env:USERPROFILE }
  $knownDirs = @(
    @{ Dir = 'tequila'; Label = 'Tequila' },
    @{ Dir = 'teqila'; Label = 'Tequila' },
    @{ Dir = 'VODKA'; Label = 'VODKA' },
    @{ Dir = 'larp'; Label = 'larp' },
    @{ Dir = 'VIctory'; Label = 'VIctory' },
    @{ Dir = 'darner'; Label = 'darner' }
  )
  foreach ($root in $roots) {
    if (-not $root -or -not (Test-Path -LiteralPath $root -PathType Container)) { continue }
    foreach ($kd in $knownDirs) {
      $dirPath = Join-Path $root $kd.Dir
      if (Test-Path -LiteralPath $dirPath -PathType Container) {
        $modsSub = Join-Path $dirPath 'mods'
        if (Test-Path -LiteralPath $modsSub -PathType Container) {
          $raw += @{ Path = $modsSub; Hint = $kd.Label }
        }
      }
    }
  }

  $seen = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
  $out = @()
  foreach ($item in $raw) {
    $r = Resolve-ModsFolderCandidate $item.Path
    if ($r -and $seen.Add($r)) {
      $label = Get-LauncherLabel $r $item.Hint
      $out += @{ Name = $label; Path = $r }
    }
  }
  return $out
}

function Get-DetectedModsCandidates {
  return @(Get-DetectedModsEntries | ForEach-Object { $_.Path })
}

function Get-RequiredViceHookNames([string]$SelectedUiMode) {
  if ($SelectedUiMode -eq 'native') {
    return @($RequiredViceHookBaseNames)
  }
  return @($RequiredViceHookBaseNames + $ViceMenuAsiName)
}

function Normalize-UiMode([string]$Raw) {
  if (-not $Raw) { return '' }
  $v = $Raw.Trim().Trim('"').Trim("'").ToLowerInvariant()
  if ($v -eq 'vicemenu' -or $v -eq 'vice') { return 'vicemenu' }
  if ($v -eq 'native') { return 'native' }
  return ''
}

function Get-IniUiMode([string]$IniPath) {
  if (-not $IniPath -or -not (Test-Path -LiteralPath $IniPath -PathType Leaf)) { return '' }
  try {
    $text = [IO.File]::ReadAllText($IniPath, [Text.Encoding]::UTF8)
  } catch {
    return ''
  }
  if ($null -eq $text) { return '' }
  if ($text.Length -gt 0 -and $text[0] -eq [char]0xFEFF) { $text = $text.Substring(1) }
  $inGeneral = $false
  foreach ($rawLine in ($text -split "\r?\n")) {
    $t = $rawLine.Trim()
    if (-not $t -or $t.StartsWith(';') -or $t.StartsWith('#')) { continue }
    if ($t -match '^\[([^\]]+)\]\s*(?:[;#].*)?$') {
      $inGeneral = ($Matches[1].Trim() -ieq 'General')
      continue
    }
    if ($inGeneral -and $t -match '^ui_mode\s*=\s*([^;#]*)(?:[;#].*)?$') {
      $norm = Normalize-UiMode $Matches[1]
      if ($norm) { return $norm }
    }
  }
  return ''
}

function Set-IniUiMode([string]$IniPath, [string]$Mode) {
  $norm = Normalize-UiMode $Mode
  if (-not $norm) { throw "Invalid ui_mode value: `"$Mode`"" }
  if (-not (Test-Path -LiteralPath $IniPath -PathType Leaf)) {
    Write-Utf8NoBomAtomic $IniPath ("[General]`r`nui_mode = $norm`r`n")
    return
  }
  $raw = [IO.File]::ReadAllText($IniPath, [Text.Encoding]::UTF8)
  if ($null -eq $raw) { $raw = '' }
  if ($raw.Length -gt 0 -and $raw[0] -eq [char]0xFEFF) { $raw = $raw.Substring(1) }
  $eol = if ($raw.Contains("`r`n")) { "`r`n" } elseif ($raw.Contains("`n")) { "`n" } else { "`r`n" }
  $hadTrailingNewline = ($raw.EndsWith("`n") -or $raw.EndsWith("`r"))
  $splitLines = @($raw -split "\r?\n")
  $lines = New-Object 'System.Collections.Generic.List[string]'
  for ($i = 0; $i -lt $splitLines.Count; $i++) {
    if ($hadTrailingNewline -and $i -eq ($splitLines.Count - 1) -and $splitLines[$i] -eq '') { continue }
    $lines.Add($splitLines[$i])
  }

  $inGeneral = $false
  $foundGeneral = $false
  $generalInsertIdx = -1
  $updated = $false
  for ($i = 0; $i -lt $lines.Count; $i++) {
    $line = $lines[$i]
    $trim = $line.Trim()
    if ($trim -match '^\[([^\]]+)\]\s*(?:[;#].*)?$') {
      $inGeneral = ($Matches[1].Trim() -ieq 'General')
      if ($inGeneral) {
        $foundGeneral = $true
        $generalInsertIdx = $i + 1
      }
      continue
    }
    if ($inGeneral) {
      if (-not $updated -and $line -match '^(\s*ui_mode\s*=\s*)([^;#]*)(.*)$') {
        $prefix = $Matches[1]
        $valPart = $Matches[2]
        $suffix = $Matches[3]
        $trailWs = ''
        if ($valPart -match '(\s+)$') { $trailWs = $Matches[1] }
        $lines[$i] = "$prefix$norm$trailWs$suffix"
        $updated = $true
        $generalInsertIdx = $i + 1
      } elseif ($trim -ne '') {
        $generalInsertIdx = $i + 1
      }
    }
  }

  if (-not $updated) {
    if ($foundGeneral) {
      $lines.Insert($generalInsertIdx, "ui_mode = $norm")
    } else {
      if ($lines.Count -gt 0 -and $lines[$lines.Count - 1].Trim() -ne '') {
        $lines.Add('')
      }
      $lines.Add('[General]')
      $lines.Add("ui_mode = $norm")
    }
  }

  $outText = ($lines.ToArray() -join $eol)
  if ($hadTrailingNewline -or $lines.Count -gt 0) { $outText += $eol }
  Write-Utf8NoBomAtomic $IniPath $outText
}

function Write-ManualInstallGuide([string]$TargetMods, [string]$SelectedUiMode, [string]$ScriptDir) {
  if ($script:ManualGuidePrinted) { return }
  $script:ManualGuidePrinted = $true
  $modsDisp = if ($TargetMods) { $TargetMods } else { '<mods>' }
  $srcDisp = if ($ScriptDir) { Join-Path $ScriptDir 'RewindVI' } else { 'RewindVI' }
  $modeDisp = Normalize-UiMode $SelectedUiMode
  $modeLine = if ($modeDisp) { "ui_mode = $modeDisp" } else { 'ui_mode = vicemenu   (or ui_mode = native)' }

  Write-Host ''
  Write-Host '------------------------------------------------------------------'
  Write-Host 'Manual installation instructions:'
  Write-Host '  1. Close the game and launcher if any DLL/ASI file is locked.'
  Write-Host "  2. Copy these files into your mods folder (`"$modsDisp`"):"
  Write-Host "       $srcDisp\RewindVI.luau        -> $modsDisp\scripts\RewindVI.luau"
  Write-Host "       $srcDisp\lib\rewindvi_*.luau  -> $modsDisp\scripts\lib\"
  Write-Host "       $srcDisp\RewindVI.asi         -> $modsDisp\RewindVI.asi"
  Write-Host "     (If upgrading from an older release, move any active RewindVI_INI.asi /"
  Write-Host "       RewindVI_Rewind.asi into $modsDisp\RewindVI-backup\)"
  Write-Host "  3. Install ViceHook runtime files into `"$modsDisp`"\ from:"
  Write-Host '       https://github.com/0x000NULL/vicehook/releases/latest'
  Write-Host "       - ViceHook.dll                -> $modsDisp\ViceHook.dll"
  Write-Host "       - ViceLuau.asi                -> $modsDisp\ViceLuau.asi"
  Write-Host "       - ViceMenu.asi                -> $modsDisp\ViceMenu.asi (required for ui_mode = vicemenu)"
  Write-Host "  4. Create or edit `"$modsDisp\scripts\RewindVI.ini`" and add under [General]:"
  Write-Host "       $modeLine"
  Write-Host '     (Keep any existing settings in that file.)'
  Write-Host '------------------------------------------------------------------'
}

function Resolve-UiModeSelection([string]$ExplicitUiMode, [string]$TargetMods) {
  $raw = $ExplicitUiMode
  if (-not $raw -and $env:REWINDVI_UI_MODE) { $raw = $env:REWINDVI_UI_MODE }
  if ($raw) {
    $norm = Normalize-UiMode $raw
    if (-not $norm) {
      Write-Host "ERROR: invalid -UiMode value `"$raw`" (expected vicemenu or native)."
      return $null
    }
    return $norm
  }

  $iniPath = if ($TargetMods) { Join-Path $TargetMods 'scripts\RewindVI.ini' } else { '' }
  $existing = Get-IniUiMode $iniPath

  if ($env:REWINDVI_FROM_UPDATER -eq '1') {
    if ($existing) { return $existing }
    return 'vicemenu'
  }
  if ($Yes) {
    if ($existing) { return $existing }
    return 'vicemenu'
  }
  if ($DryRun) {
    $dryMode = if ($existing) { $existing } else { 'vicemenu' }
    Write-Host "[dry-run] UI mode defaulted to $dryMode (pass -UiMode vicemenu or -UiMode native to override)."
    return $dryMode
  }

  $defaultNum = if ($existing -eq 'native') { '2' } else { '1' }
  $defaultMode = if ($existing -eq 'native') { 'native' } else { 'vicemenu' }

  Write-Host ''
  Write-Host 'Select Settings UI mode:'
  Write-Host '  [1] ViceMenu (default - installs ViceHook.dll, ViceLuau.asi, ViceMenu.asi; no ViceLua.asi)'
  Write-Host '  [2] Native interface (no ViceMenu.asi, no ViceLua.asi, no extra deps;'
  Write-Host '      skips GitHub completely if ViceHook.dll and ViceLuau.asi already exist)'
  Write-Host 'Note: Dev HUD and top-right mode notifications always stay native.'
  Write-Host 'Switch later only in scripts\RewindVI.ini (ui_mode = vicemenu or ui_mode = native).'
  while ($true) {
    Write-Host -NoNewline "Choice [$defaultNum]: "
    $ans = Read-Host
    if ($null -eq $ans) { return $defaultMode }
    $t = $ans.Trim().ToLowerInvariant()
    if (-not $t) { return $defaultMode }
    if ($t -eq '1' -or $t -eq 'vicemenu' -or $t -eq 'vice') { return 'vicemenu' }
    if ($t -eq '2' -or $t -eq 'native') { return 'native' }
    Write-Host 'ERROR: please enter 1 (ViceMenu) or 2 (Native).'
  }
}

function Get-RunningGameReason([string]$TargetMods) {
  $modsFull = [IO.Path]::GetFullPath($TargetMods).TrimEnd('\')
  $parentFull = Split-Path -Parent $modsFull
  $modsPrefix = $modsFull + '\'
  $parentPrefix = if ($parentFull) { $parentFull.TrimEnd('\') + '\' } else { '' }

  foreach ($pName in $KnownGameProcessNames) {
    foreach ($proc in @(Get-Process -Name $pName -ErrorAction SilentlyContinue)) {
      $inspected = $false
      try {
        $exePath = $proc.MainModule.FileName
        if ($exePath) {
          $inspected = $true
          $exeFull = [IO.Path]::GetFullPath($exePath)
          if ($exeFull.StartsWith($modsPrefix, [StringComparison]::OrdinalIgnoreCase) -or
              ($parentPrefix -and $exeFull.StartsWith($parentPrefix, [StringComparison]::OrdinalIgnoreCase))) {
            return "$($proc.ProcessName) (PID $($proc.Id)) is running from this install"
          }
        }
      } catch {}
      if (-not $inspected) {
        return "$($proc.ProcessName) (PID $($proc.Id)) is running"
      }
      try {
        foreach ($mod in $proc.Modules) {
          if ($mod.FileName -and $mod.FileName.StartsWith($modsPrefix, [StringComparison]::OrdinalIgnoreCase)) {
            return "$($proc.ProcessName) (PID $($proc.Id)) has loaded $([IO.Path]::GetFileName($mod.FileName)) from `"$modsFull`""
          }
        }
      } catch {}
    }
  }
  return $null
}

function Get-TargetFileIssue([string]$Path, [bool]$CheckLock = $true) {
  if (-not (Test-Path -LiteralPath $Path)) { return $null }
  $item = Get-Item -LiteralPath $Path -Force
  if ($item.PSIsContainer) {
    return [pscustomobject]@{ Code = 4; Message = "path is a directory, expected a file: `"$Path`"" }
  }
  if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) {
    return [pscustomobject]@{ Code = 4; Message = "refusing to overwrite symlink/reparse point: `"$Path`"" }
  }
  if ($item.IsReadOnly) {
    return [pscustomobject]@{ Code = 4; Message = "file is read-only: `"$Path`"" }
  }
  if ($CheckLock) {
    $fs = $null
    try {
      $fs = [IO.File]::Open($Path, [IO.FileMode]::Open, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
    } catch [UnauthorizedAccessException] {
      return [pscustomobject]@{ Code = 8; Message = "permission denied accessing file: `"$Path`"" }
    } catch [IO.IOException] {
      return [pscustomobject]@{ Code = 8; Message = "file is locked by another process: `"$Path`"" }
    } finally {
      if ($null -ne $fs) { $fs.Dispose() }
    }
  }
  return $null
}

function Assert-TargetsWritable([string]$TargetMods, [string[]]$BinaryTargets, [bool]$IsDryRun, [bool]$CheckGameProcess) {
  if ($CheckGameProcess) {
    $reason = Get-RunningGameReason $TargetMods
    if ($reason) {
      if ($IsDryRun) {
        Write-Host "[dry-run] WARN: $reason; close the game before installing/updating."
      } else {
        throw "Close the game before modifying DLL/ASI files ($reason)."
      }
    }
  }
  foreach ($bt in $BinaryTargets) {
    $issue = Get-TargetFileIssue $bt $true
    if ($null -ne $issue) {
      if ($IsDryRun) {
        Write-Host "[dry-run] WARN: $($issue.Message)"
      } else {
        throw $issue.Message
      }
    }
  }
}

function New-UniqueBackupDir([string]$TargetMods) {
  $baseRoot = Join-Path $TargetMods 'RewindVI-backup'
  $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
  $candidate = Join-Path $baseRoot $stamp
  $n = 1
  while (Test-Path -LiteralPath $candidate) {
    $candidate = Join-Path $baseRoot ("{0}-{1}" -f $stamp, $n)
    $n++
  }
  return $candidate
}

function Test-PeHeader([string]$Path) {
  $fs = [IO.File]::OpenRead($Path)
  try {
    if ($fs.Length -lt 64) { return $false }
    $b0 = $fs.ReadByte()
    $b1 = $fs.ReadByte()
    return ($b0 -eq 0x4D -and $b1 -eq 0x5A)
  } finally {
    $fs.Dispose()
  }
}

function Get-VerifiedManifestMap([string]$ScriptDir) {
  $sumsPath = Join-Path $ScriptDir 'SHA256SUMS.txt'
  $map = @{}
  if (-not (Test-Path -LiteralPath $sumsPath -PathType Leaf)) {
    return $map
  }
  $rootFull = [IO.Path]::GetFullPath($ScriptDir).TrimEnd('\')
  $rootPrefix = $rootFull + '\'
  $lines = [IO.File]::ReadAllLines($sumsPath, [Text.Encoding]::UTF8)
  $count = 0
  for ($lineIdx = 0; $lineIdx -lt $lines.Count; $lineIdx++) {
    $line = $lines[$lineIdx]
    if ($lineIdx -eq 0 -and $line.Length -gt 0 -and $line[0] -eq [char]0xFEFF) {
      $line = $line.Substring(1)
    }
    if (-not $line -or -not $line.Trim()) { continue }
    $m = [regex]::Match($line, '^([0-9a-fA-F]{64})  (.+)$')
    if (-not $m.Success) {
      throw "Malformed entry in SHA256SUMS.txt: `"$line`""
    }
    $expect = $m.Groups[1].Value.ToLowerInvariant()
    $relRaw = $m.Groups[2].Value
    if ($relRaw.IndexOf([char]0) -ge 0 -or $relRaw.Contains(':') -or
        $relRaw.StartsWith('/') -or $relRaw.StartsWith('\') -or
        $relRaw.EndsWith('/') -or $relRaw.EndsWith('\')) {
      throw "Unsafe path in SHA256SUMS.txt: `"$relRaw`""
    }
    $relNorm = $relRaw.Replace('/', '\')
    $parts = $relNorm.Split('\')
    foreach ($seg in $parts) {
      if (-not $seg -or $seg -eq '.' -or $seg -eq '..') {
        throw "Unsafe path segment in SHA256SUMS.txt: `"$relRaw`""
      }
    }
    $relClean = $parts -join '\'
    $full = [IO.Path]::GetFullPath((Join-Path $rootFull $relClean))
    if (-not $full.StartsWith($rootPrefix, [StringComparison]::OrdinalIgnoreCase)) {
      throw "Path in SHA256SUMS.txt escapes package directory: `"$relRaw`""
    }
    if ($map.ContainsKey($relClean.ToLowerInvariant())) {
      throw "Duplicate entry in SHA256SUMS.txt: `"$relRaw`""
    }
    Assert-NoReparseInside $rootFull $full
    if (-not (Test-Path -LiteralPath $full -PathType Leaf)) {
      throw "Listed in SHA256SUMS.txt but missing: `"$relRaw`""
    }
    $got = Get-Sha256 $full
    if ($got -ne $expect) {
      throw "Checksum mismatch: `"$relRaw`""
    }
    $map[$relClean.ToLowerInvariant()] = $expect
    $count++
  }
  if ($count -eq 0) {
    throw 'SHA256SUMS.txt has no entries'
  }
  return $map
}

function Resolve-TargetModsInternal([string]$ExplicitMods) {
  $given = $ExplicitMods
  if (-not $given -and $env:REWINDVI_MODS_ARG) { $given = $env:REWINDVI_MODS_ARG }
  if ($given) {
    $resolved = Resolve-ModsFolderCandidate $given
    if (-not $resolved) {
      Write-Host "ERROR: not a mods folder: `"$given`""
      return $null
    }
    return $resolved
  }
  if ($env:REWINDVI_FROM_UPDATER -eq '1' -and $env:REWINDVI_MODS_FOLDER) {
    $resolved = Resolve-ModsFolderCandidate $env:REWINDVI_MODS_FOLDER
    if (-not $resolved) {
      Write-Host "ERROR: not a mods folder: `"$($env:REWINDVI_MODS_FOLDER)`""
      return $null
    }
    return $resolved
  }

  $entries = @(Get-DetectedModsEntries)
  if ($Yes) {
    if ($entries.Count -eq 0) {
      Write-Host 'ERROR: no mods folder found'
      return $null
    }
    # Prefer saved path.txt (inserted first when valid), then an existing RewindVI install, else first detected launcher.
    $savedResolved = $null
    if ($env:LOCALAPPDATA) {
      $stateFile = Join-Path $env:LOCALAPPDATA 'RewindVI\path.txt'
      if ((Test-Path -LiteralPath $stateFile -PathType Leaf) -and -not (Test-ReparsePoint $stateFile)) {
        $savedResolved = Resolve-ModsFolderCandidate (Read-TextTrimmed $stateFile)
      }
    }
    if ($savedResolved) { return $savedResolved }
    foreach ($e in $entries) {
      $p = $e.Path
      if ((Test-Path -LiteralPath (Join-Path $p 'scripts\RewindVI.luau') -PathType Leaf) -or
          (Test-Path -LiteralPath (Join-Path $p 'RewindVI.version') -PathType Leaf) -or
          (Test-Path -LiteralPath (Join-Path $p $RewindViBinaryName) -PathType Leaf) -or
          (Test-Path -LiteralPath (Join-Path $p 'RewindVI_INI.asi') -PathType Leaf) -or
          (Test-Path -LiteralPath (Join-Path $p 'RewindVI_Rewind.asi') -PathType Leaf)) {
        return $p
      }
    }
    return $entries[0].Path
  }

  Write-Host 'Detected launchers / mods folders:'
  for ($i = 0; $i -lt $entries.Count; $i++) {
    $num = $i + 1
    $e = $entries[$i]
    Write-Host ("  [{0}] `"{1}`" `"{2}`"" -f $num, $e.Name, $e.Path)
  }
  $customNum = $entries.Count + 1
  Write-Host ("  [{0}] Enter custom path (path)" -f $customNum)

  while ($true) {
    Write-Host -NoNewline ("Choice [1]: ")
    $ans = Read-Host
    if ($null -eq $ans) {
      Write-Host 'ERROR: no path given'
      return $null
    }
    $trimmed = $ans.Trim().Trim('"')
    if (-not $trimmed) {
      if ($entries.Count -gt 0) { return $entries[0].Path }
      $trimmed = [string]$customNum
    }

    if ($trimmed -match '^\d+$') {
      [int]$choice = 0
      if ([int]::TryParse($trimmed, [ref]$choice)) {
        if ($choice -ge 1 -and $choice -le $entries.Count) {
          return $entries[$choice - 1].Path
        }
        if ($choice -eq $customNum) {
          while ($true) {
            Write-Host -NoNewline 'Enter mods folder path: '
            $custom = Read-Host
            if ($null -eq $custom) {
              Write-Host 'ERROR: no path given'
              return $null
            }
            $customClean = $custom.Trim().Trim('"')
            if (-not $customClean) {
              Write-Host 'ERROR: no path given'
              return $null
            }
            $resolved = Resolve-ModsFolderCandidate $customClean
            if ($resolved) { return $resolved }
            Write-Host "ERROR: not a mods folder: `"$customClean`""
          }
        }
      }
      Write-Host "ERROR: invalid choice `"$trimmed`" (enter 1..$customNum)."
      continue
    }

    # Allow directly pasting a valid mods folder path at the choice prompt.
    $direct = Resolve-ModsFolderCandidate $trimmed
    if ($direct) { return $direct }
    Write-Host "ERROR: invalid choice or mods folder: `"$trimmed`""
  }
}

function Get-LatestBundle([string[]]$RequiredNames) {
  $text = Get-UrlText $BundleUrl
  $bundle = $text | ConvertFrom-Json
  if (-not $bundle -or -not $bundle.version -or -not $bundle.zip -or -not $bundle.files) {
    throw 'vicehook-bundle.json is incomplete'
  }
  $null = Assert-SafeHttpsGitHubUri ([string]$bundle.zip.url)
  if (-not $bundle.zip.size -or -not $bundle.zip.sha256) {
    throw 'vicehook-bundle.json is missing zip size or sha256'
  }
  [int64]$zipSize = 0
  if (-not [int64]::TryParse([string]$bundle.zip.size, [ref]$zipSize) -or $zipSize -le 0 -or $zipSize -gt $MaxViceHookZipBytes) {
    throw "vicehook-bundle.json has invalid zip size: $($bundle.zip.size)"
  }
  $zipSha = ([string]$bundle.zip.sha256).Trim().ToLowerInvariant()
  if ($zipSha -notmatch '^[0-9a-f]{64}$') {
    throw 'vicehook-bundle.json has invalid zip sha256'
  }
  foreach ($name in $RequiredNames) {
    $entry = @($bundle.files) | Where-Object { [IO.Path]::GetFileName([string]$_.to) -eq $name } | Select-Object -First 1
    if (-not $entry) { throw "vicehook-bundle.json does not list $name" }
    $es = ([string]$entry.sha256).Trim().ToLowerInvariant()
    if ($es -notmatch '^[0-9a-f]{64}$') {
      throw "vicehook-bundle.json has invalid sha256 for $name"
    }
  }
  return $bundle
}

function Invoke-ViceHookCore([string]$TargetMods, [string]$SelectedUiMode = 'vicemenu') {
  if (-not $TargetMods -or -not (Test-Path -LiteralPath $TargetMods -PathType Container)) {
    Write-Host "ERROR: mods folder not found: `"$TargetMods`""
    return 1
  }
  $TargetMods = Trim-TrailingSlashSafe (Get-Item -LiteralPath $TargetMods).FullName
  $requiredNames = @(Get-RequiredViceHookNames $SelectedUiMode)

  foreach ($name in $requiredNames) {
    $p = Join-Path $TargetMods $name
    try { Assert-NoReparseInside $TargetMods $p } catch {
      Write-Host "ERROR: $($_.Exception.Message)"
      return 1
    }
    if ((Test-Path -LiteralPath $p) -and (Get-Item -LiteralPath $p -Force).PSIsContainer) {
      Write-Host "ERROR: expected file but found directory: `"$p`""
      return 1
    }
  }

  $present = @($requiredNames | Where-Object { Test-Path -LiteralPath (Join-Path $TargetMods $_) -PathType Leaf })
  $missingOffline = @($requiredNames | Where-Object { $present -notcontains $_ })

  # When ViceMenu is declined (native UI mode) and ViceHook.dll + ViceLuau.asi
  # already exist locally, skip GitHub/network checks altogether.
  if ($SelectedUiMode -eq 'native' -and $missingOffline.Count -eq 0) {
    if ($DryRun) {
      Write-Host "[dry-run] native UI mode: ViceHook.dll and ViceLuau.asi already exist in `"$TargetMods`"; skipping GitHub check (no ViceMenu.asi / ViceLua.asi installed)."
    } else {
      Write-Host 'Native UI mode: ViceHook.dll and ViceLuau.asi already present; skipping download (ViceMenu.asi and ViceLua.asi not installed).'
    }
    return 0
  }

  try {
    $bundle = Get-LatestBundle $requiredNames
  } catch {
    if ($missingOffline.Count -eq 0) {
      # Offline (or GitHub is down): the files are there, carry on with them.
      if ($Detailed) { Write-Host "ViceHook check skipped (GitHub unreachable): $($_.Exception.Message)" }
      return 0
    }
    if ($SelectedUiMode -eq 'vicemenu' -and $missingOffline.Count -eq 1 -and $missingOffline[0] -eq $ViceMenuAsiName) {
      Write-Host "ERROR: ViceMenu.asi is missing in `"$TargetMods`" and ViceHook could not be downloaded: $($_.Exception.Message)"
      Write-Host "ERROR: Place ViceMenu.asi manually into `"$TargetMods`" (from https://github.com/0x000NULL/vicehook/releases/latest), or switch to ui_mode = native (pass -UiMode native or edit scripts\RewindVI.ini)."
      return 1
    }
    $missing = $missingOffline -join ', '
    Write-Host "ERROR: RewindVI needs $missing in `"$TargetMods`" and ViceHook could not be downloaded: $($_.Exception.Message)"
    return 1
  }

  $files = @()
  foreach ($name in $requiredNames) {
    $entry = @($bundle.files) | Where-Object { [IO.Path]::GetFileName([string]$_.to) -eq $name } | Select-Object -First 1
    $files += $entry
  }

  # Check writability/locks before hashing existing targets so locked DLL/ASI
  # files exit 8 cleanly instead of throwing an IOException from Get-Sha256.
  $existingTargets = @($requiredNames | ForEach-Object { Join-Path $TargetMods $_ } | Where-Object { Test-Path -LiteralPath $_ -PathType Leaf })
  if ($existingTargets.Count -gt 0) {
    try {
      Assert-TargetsWritable $TargetMods $existingTargets ([bool]$DryRun) $false
    } catch {
      Write-Host "ERROR: $($_.Exception.Message)"
      return 8
    }
  }

  $missingFiles = @()
  $oldFiles = @()
  foreach ($f in $files) {
    $name = [IO.Path]::GetFileName([string]$f.to)
    $expectSha = ([string]$f.sha256).Trim().ToLowerInvariant()
    $local = Join-Path $TargetMods $name
    if (-not (Test-Path -LiteralPath $local -PathType Leaf)) {
      $missingFiles += $name
    } elseif ($DryRun) {
      try {
        if ((Get-Sha256 $local) -ne $expectSha) { $oldFiles += $name }
      } catch {
        Write-Host "[dry-run] WARN: could not hash `"$local`": $($_.Exception.Message)"
      }
    } elseif ((Get-Sha256 $local) -ne $expectSha) {
      $oldFiles += $name
    }
  }

  if ($missingFiles.Count -eq 0 -and $oldFiles.Count -eq 0) {
    if ($Detailed) { Write-Host "ViceHook $($bundle.version) files are current." }
    return 0
  }

  $toInstall = @()
  if ($oldFiles.Count -gt 0) {
    $localVersion = ''
    $vhDll = Join-Path $TargetMods 'ViceHook.dll'
    if (Test-Path -LiteralPath $vhDll -PathType Leaf) {
      $localVersion = (Get-Item -LiteralPath $vhDll).VersionInfo.FileVersion
    }
    $haveText = if ($localVersion) { "ViceHook.dll $localVersion" } else { 'version unknown' }
    if ($DryRun) {
      Write-Host "[dry-run] ViceHook $($bundle.version) is newer than the files in `"$TargetMods`" ($haveText); would ask whether to reinstall them"
      return 0
    }
    $replace = $false
    if ($Yes) {
      $replace = $true
    } else {
      Write-Host "ViceHook $($bundle.version) is the latest release; the files in `"$TargetMods`" are older ($haveText)."
      Write-Host -NoNewline 'Reinstall the latest ViceHook files? [y/N] '
      $answer = Read-Host
      if ($answer -match '^\s*[yY]') { $replace = $true }
    }
    if ($replace) {
      $toInstall = @($requiredNames)
    } elseif ($missingFiles.Count -gt 0) {
      Write-Host "ERROR: Refusing to install mixed ViceHook versions ($($missingFiles -join ', ') from $($bundle.version) alongside older $($oldFiles -join ', '))."
      Write-Host "ERROR: Re-run and accept updating ViceHook, place matching files manually, or use -UiMode native."
      return 1
    } else {
      Write-Host 'Keeping the existing ViceHook files.'
      return 0
    }
  } else {
    $toInstall = $missingFiles
    if ($DryRun) {
      Write-Host "[dry-run] would download ViceHook $($bundle.version) and install $($toInstall -join ', ') into `"$TargetMods`""
      return 0
    }
  }

  $checkTargets = @($toInstall | ForEach-Object { Join-Path $TargetMods $_ } | Where-Object { Test-Path -LiteralPath $_ })
  try {
    Assert-TargetsWritable $TargetMods $checkTargets $false $true
  } catch {
    Write-Host "ERROR: $($_.Exception.Message)"
    return 8
  }

  $rawZipName = [string]$bundle.zip.name
  $zipName = [IO.Path]::GetFileName($rawZipName)
  if (-not $zipName -or $zipName -eq '.' -or $zipName -eq '..' -or -not $zipName.EndsWith('.zip', [StringComparison]::OrdinalIgnoreCase)) {
    $zipName = 'vicehook.zip'
  }
  $zipSize = [int64]$bundle.zip.size
  $zipSha = ([string]$bundle.zip.sha256).Trim().ToLowerInvariant()

  $tmp = Join-Path ([IO.Path]::GetTempPath()) ('RewindVI-vicehook-' + [Guid]::NewGuid().ToString('N'))
  $exitCode = 0
  $backupDir = New-UniqueBackupDir $TargetMods
  $backedUp = @{}
  $replaced = @()
  $created = @()
  $tmpFiles = @()
  try {
    [IO.Directory]::CreateDirectory($tmp) | Out-Null
    $zipPath = Join-Path $tmp $zipName
    Save-UrlToFile ([string]$bundle.zip.url) $zipPath $MaxViceHookZipBytes
    if ((Get-Item -LiteralPath $zipPath).Length -ne $zipSize) { throw 'downloaded zip has the wrong size' }
    if ((Get-Sha256 $zipPath) -ne $zipSha) { throw 'downloaded zip has the wrong SHA-256' }

    $outDir = Join-Path $tmp 'unpacked'
    Expand-ZipSafe $zipPath $outDir $MaxZipExtractBytes $MaxZipEntries
    $binDir = Join-Path $outDir 'bin'

    $plan = @()
    foreach ($f in $files) {
      $name = [IO.Path]::GetFileName([string]$f.to)
      if ($toInstall -notcontains $name) { continue }
      $src = Join-Path $binDir $name
      if (-not (Test-Path -LiteralPath $src -PathType Leaf)) { throw "$name is not in the ViceHook zip" }
      $expectSha = ([string]$f.sha256).Trim().ToLowerInvariant()
      if ((Get-Sha256 $src) -ne $expectSha) { throw "$name does not match the checksum in vicehook-bundle.json" }
      if (-not (Test-PeHeader $src)) { throw "$name is not a valid Windows DLL/ASI (missing MZ header)" }
      $plan += @{ Name = $name; Src = $src; Dst = (Join-Path $TargetMods $name) }
    }

    foreach ($item in $plan) {
      if (Test-Path -LiteralPath $item.Dst -PathType Leaf) {
        [IO.Directory]::CreateDirectory($backupDir) | Out-Null
        $bDst = Join-Path $backupDir $item.Name
        Copy-Item -LiteralPath $item.Dst -Destination $bDst -Force
        $backedUp[$item.Name] = @{ Orig = $item.Dst; Backup = $bDst }
      }
    }

    $installed = @()
    foreach ($item in $plan) {
      $existed = Test-Path -LiteralPath $item.Dst -PathType Leaf
      $tmpDst = "$($item.Dst)." + [Guid]::NewGuid().ToString('N').Substring(0, 8) + '.tmp'
      $tmpFiles += $tmpDst
      Copy-Item -LiteralPath $item.Src -Destination $tmpDst -Force
      Move-Item -LiteralPath $tmpDst -Destination $item.Dst -Force
      if ($existed) { $replaced += $item.Name } else { $created += $item.Dst }
      $installed += $item.Name
    }
    Write-Host "ViceHook $($bundle.version) installed: $($installed -join ', ')"
  } catch {
    $errMsg = $_.Exception.Message
    foreach ($tf in $tmpFiles) {
      if (Test-Path -LiteralPath $tf) { Remove-Item -LiteralPath $tf -Force -ErrorAction SilentlyContinue }
    }
    foreach ($name in $replaced) {
      if ($backedUp.ContainsKey($name)) {
        $b = $backedUp[$name]
        try { Copy-Item -LiteralPath $b.Backup -Destination $b.Orig -Force } catch {
          Write-Host "WARN: rollback failed for `"$($b.Orig)`": $($_.Exception.Message)"
        }
      }
    }
    foreach ($cf in $created) {
      try { if (Test-Path -LiteralPath $cf -PathType Leaf) { Remove-Item -LiteralPath $cf -Force } } catch {}
    }
    if ($missingFiles.Count -gt 0) {
      Write-Host "ERROR: failed to install ViceHook into `"$TargetMods`": $errMsg"
      $exitCode = 1
    } else {
      Write-Host "WARN: could not update ViceHook (keeping the existing files): $errMsg"
      $exitCode = 0
    }
  } finally {
    if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
  }
  return $exitCode
}

function Test-LuauFileValid([string]$Path, [int64]$MaxBytes) {
  $item = Get-Item -LiteralPath $Path -Force
  if ($item.PSIsContainer) { throw "expected Luau script file, found directory: `"$Path`"" }
  if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) {
    throw "refusing symlink/reparse point in payload: `"$Path`""
  }
  if ($item.Length -le 0) { throw "Luau script in payload is empty: `"$Path`"" }
  if ($item.Length -ge $MaxBytes) {
    throw "Luau script exceeds ViceLuau 256 KiB cap ($($item.Length) bytes): `"$Path`""
  }
  $fs = [IO.File]::OpenRead($Path)
  try {
    if ($fs.Length -ge 3) {
      $b0 = $fs.ReadByte(); $b1 = $fs.ReadByte(); $b2 = $fs.ReadByte()
      if ($b0 -eq 0xEF -and $b1 -eq 0xBB -and $b2 -eq 0xBF) {
        throw "Luau script has disallowed UTF-8 BOM: `"$Path`""
      }
    }
  } finally {
    $fs.Dispose()
  }
}

function Test-PayloadValid([string]$ScriptDir, [hashtable]$Manifest) {
  if (-not $ScriptDir -or -not (Test-Path -LiteralPath $ScriptDir -PathType Container)) {
    Write-Host 'ERROR: package directory not found.'
    return 3
  }
  $sdRootFull = [IO.Path]::GetFullPath($ScriptDir).TrimEnd('\')
  $sdPrefix = $sdRootFull + '\'
  $payload = Join-Path $ScriptDir 'RewindVI'
  $payloadEntry = Join-Path $payload 'RewindVI.luau'
  $payloadLib = Join-Path $payload 'lib'
  $payloadBin = Join-Path $payload $RewindViBinaryName
  $verSrc = Join-Path $ScriptDir 'VERSION'
  $newVer = if (Test-Path -LiteralPath $verSrc -PathType Leaf) { Read-TextTrimmed $verSrc } else { 'unknown' }
  if (-not $newVer) { $newVer = 'unknown' }
  if ($newVer -notmatch '^[0-9A-Za-z._+-]+$') {
    Write-Host "ERROR: invalid VERSION string in package: `"$newVer`""
    return 5
  }
  try {
    Assert-NoReparseInside $ScriptDir $payload
    Assert-NoReparseInside $ScriptDir $payloadEntry
    Assert-NoReparseInside $ScriptDir $payloadLib
    Assert-NoReparseInside $ScriptDir $payloadBin
  } catch {
    Write-Host "ERROR: $($_.Exception.Message)"
    return 5
  }
  if (-not (Test-Path -LiteralPath $payload -PathType Container)) {
    Write-Host "ERROR: `"$payload`" is missing - extract the whole zip first"
    return 3
  }
  if (-not (Test-Path -LiteralPath $payloadEntry -PathType Leaf)) {
    Write-Host "ERROR: `"$payloadEntry`" is missing - extract the whole zip first"
    return 3
  }

  # Enforce strictly 1 native .asi binary (RewindVI.asi) and 0 .dll / extra .asi under RewindVI\.
  $asiFound = New-Object 'System.Collections.Generic.List[string]'
  $dllFound = New-Object 'System.Collections.Generic.List[string]'
  try {
    Get-ChildItem -LiteralPath $payload -Force -Recurse | ForEach-Object {
      if ($_.Attributes -band [IO.FileAttributes]::ReparsePoint) {
        throw "refusing symlink/reparse point in payload: `"$($_.FullName)`""
      }
      if (-not $_.PSIsContainer) {
        $ext = $_.Extension.ToLowerInvariant()
        if ($ext -eq '.dll') {
          $dllFound.Add($_.FullName.Substring($sdPrefix.Length))
        } elseif ($ext -eq '.asi') {
          $asiFound.Add($_.FullName.Substring($sdPrefix.Length))
        }
      }
    }
  } catch {
    Write-Host "ERROR: $($_.Exception.Message)"
    return 5
  }
  if ($dllFound.Count -gt 0) {
    Write-Host "ERROR: payload must contain 0 .dll files under RewindVI\, found: $($dllFound -join ', ')"
    return 5
  }
  if ($asiFound.Count -eq 0) {
    Write-Host "ERROR: `"$payloadBin`" is missing - extract the whole zip first"
    return 3
  }
  if ($asiFound.Count -ne 1 -or -not $asiFound[0].Equals(('RewindVI\' + $RewindViBinaryName), [StringComparison]::OrdinalIgnoreCase)) {
    Write-Host "ERROR: payload must contain strictly 1 .asi binary (RewindVI\$RewindViBinaryName), found: $($asiFound -join ', ')"
    return 5
  }
  $binItem = Get-Item -LiteralPath $payloadBin -Force
  if ($binItem.Length -lt 64 -or $binItem.Length -gt $MaxBinaryBytes) {
    Write-Host "ERROR: `"$payloadBin`" has invalid size ($($binItem.Length) bytes)."
    return 5
  }
  if (-not (Test-PeHeader $payloadBin)) {
    Write-Host "ERROR: `"$payloadBin`" is not a valid Windows PE binary (missing MZ header)."
    return 5
  }
  if ($Manifest.Count -gt 0 -and -not $Manifest.ContainsKey(('rewindvi\' + $RewindViBinaryName).ToLowerInvariant())) {
    Write-Host "ERROR: $RewindViBinaryName is missing from SHA256SUMS.txt."
    return 5
  }

  $srcRootScripts = @(Get-ChildItem -LiteralPath $payload -Filter '*.luau' -File -Force -ErrorAction SilentlyContinue | Sort-Object Name)
  foreach ($rs in $srcRootScripts) {
    try { Test-LuauFileValid $rs.FullName $MaxLuauBytes } catch {
      Write-Host "ERROR: $($_.Exception.Message)"
      return 5
    }
  }
  $srcLibs = @(Get-ChildItem -LiteralPath $payloadLib -Filter 'rewindvi_*.luau' -File -Force -ErrorAction SilentlyContinue | Sort-Object Name)
  if ($srcLibs.Count -eq 0) {
    Write-Host "ERROR: `"$payloadLib\rewindvi_*.luau`" is missing - extract the whole zip first"
    return 3
  }
  foreach ($lf in $srcLibs) {
    try { Test-LuauFileValid $lf.FullName $MaxLuauBytes } catch {
      Write-Host "ERROR: $($_.Exception.Message)"
      return 5
    }
  }
  return 0
}

function Invoke-InstallCore([string]$ScriptDir, [string]$TargetMods, [hashtable]$Manifest, [string]$SelectedUiMode = '') {
  $pvRc = Test-PayloadValid $ScriptDir $Manifest
  if ($pvRc -ne 0) { return $pvRc }
  if (-not $TargetMods -or -not (Test-Path -LiteralPath $TargetMods -PathType Container)) {
    Write-Host "ERROR: mods folder not found: `"$TargetMods`""
    return 1
  }
  $uiModeNorm = Normalize-UiMode $SelectedUiMode
  if ($SelectedUiMode -and -not $uiModeNorm) {
    Write-Host "ERROR: invalid ui_mode value: `"$SelectedUiMode`""
    return 2
  }
  $TargetMods = Trim-TrailingSlashSafe (Get-Item -LiteralPath $TargetMods).FullName
  $payload = Join-Path $ScriptDir 'RewindVI'
  $payloadEntry = Join-Path $payload 'RewindVI.luau'
  $payloadLib = Join-Path $payload 'lib'
  $payloadBin = Join-Path $payload $RewindViBinaryName
  $verSrc = Join-Path $ScriptDir 'VERSION'
  $newVer = if (Test-Path -LiteralPath $verSrc -PathType Leaf) { Read-TextTrimmed $verSrc } else { 'unknown' }
  if (-not $newVer) { $newVer = 'unknown' }
  $srcRootScripts = @(Get-ChildItem -LiteralPath $payload -Filter '*.luau' -File -Force -ErrorAction SilentlyContinue | Sort-Object Name)
  $extraRootScripts = @($srcRootScripts | Where-Object { -not $_.Name.Equals('RewindVI.luau', [StringComparison]::OrdinalIgnoreCase) })
  $srcLibs = @(Get-ChildItem -LiteralPath $payloadLib -Filter 'rewindvi_*.luau' -File -Force -ErrorAction SilentlyContinue | Sort-Object Name)

  $dstScripts = Join-Path $TargetMods 'scripts'
  $dstLib = Join-Path $dstScripts 'lib'
  $dstEntry = Join-Path $dstScripts 'RewindVI.luau'
  $dstIni = Join-Path $dstScripts 'RewindVI.ini'
  $dstVer = Join-Path $TargetMods 'RewindVI.version'
  $dstBin = Join-Path $TargetMods $RewindViBinaryName
  $backupRoot = Join-Path $TargetMods 'RewindVI-backup'
  $oldVer = if (Test-Path -LiteralPath $dstVer -PathType Leaf) { Read-TextTrimmed $dstVer } else { '' }

  # Report (never touch) disabled legacy files.
  Get-ChildItem -LiteralPath $TargetMods -File -Force -ErrorAction SilentlyContinue | Sort-Object Name | ForEach-Object {
    if ($_.Name -match '^(?i)rewindvi[_-].+\.(asi|dll)\.disabled$') {
      Write-Host "INFO: Left disabled legacy file untouched: $($_.Name)"
    }
  }

  try {
    Assert-NoReparseInside $TargetMods $dstScripts
    Assert-NoReparseInside $TargetMods $dstLib
    Assert-NoReparseInside $TargetMods $dstEntry
    Assert-NoReparseInside $TargetMods $backupRoot
    if ($uiModeNorm) { Assert-NoReparseInside $TargetMods $dstIni }
    Assert-NoReparseInside $TargetMods $dstBin
    foreach ($rs in $extraRootScripts) { Assert-NoReparseInside $TargetMods (Join-Path $dstScripts $rs.Name) }
    foreach ($lf in $srcLibs) { Assert-NoReparseInside $TargetMods (Join-Path $dstLib $lf.Name) }
    foreach ($legName in $LegacyRewindViAsiNames) { Assert-NoReparseInside $TargetMods (Join-Path $TargetMods $legName) }
    Assert-NoReparseInside $TargetMods $dstVer
  } catch {
    Write-Host "ERROR: $($_.Exception.Message)"
    return 4
  }

  $needBinWrite = $true
  if (Test-Path -LiteralPath $dstBin) {
    $binPre = Get-TargetFileIssue $dstBin $false
    if ($null -ne $binPre) {
      if ($DryRun) {
        Write-Host "[dry-run] WARN: $($binPre.Message)"
      } else {
        Write-Host "ERROR: $($binPre.Message)"
        return $binPre.Code
      }
    } elseif (Test-Path -LiteralPath $dstBin -PathType Leaf) {
      try {
        if ((Get-Sha256 $dstBin) -eq (Get-Sha256 $payloadBin)) {
          $needBinWrite = $false
        }
      } catch {
        # Locked/unreadable target: keep NeedWrite = $true so lock preflight exits 8 cleanly.
        $needBinWrite = $true
      }
    }
  }

  $activeLegacy = @()
  foreach ($legName in $LegacyRewindViAsiNames) {
    $legPath = Join-Path $TargetMods $legName
    if (Test-Path -LiteralPath $legPath) {
      $activeLegacy += [pscustomobject]@{ Name = $legName; Path = $legPath }
    }
  }

  $needBinaryMutation = $needBinWrite -or ($activeLegacy.Count -gt 0)
  if ($needBinaryMutation) {
    $gameReason = Get-RunningGameReason $TargetMods
    if ($gameReason) {
      if ($DryRun) {
        Write-Host "[dry-run] WARN: $gameReason; close the game before installing/updating."
      } else {
        Write-Host "ERROR: Close the game before modifying DLL/ASI files ($gameReason)."
        return 8
      }
    }
  }
  $binaryChecks = @()
  if ($needBinWrite -and (Test-Path -LiteralPath $dstBin)) { $binaryChecks += $dstBin }
  foreach ($leg in $activeLegacy) { $binaryChecks += $leg.Path }
  foreach ($bt in $binaryChecks) {
    $issue = Get-TargetFileIssue $bt $true
    if ($null -ne $issue) {
      if ($DryRun) {
        Write-Host "[dry-run] WARN: $($issue.Message)"
      } else {
        Write-Host "ERROR: $($issue.Message)"
        return $issue.Code
      }
    }
  }

  $srcLibNames = @($srcLibs | ForEach-Object { $_.Name })
  $existingDstLibs = @()
  if (Test-Path -LiteralPath $dstLib -PathType Container) {
    $existingDstLibs = @(Get-ChildItem -LiteralPath $dstLib -Filter 'rewindvi_*.luau' -Force -ErrorAction SilentlyContinue)
  }
  $staleLibs = @($existingDstLibs | Where-Object { -not $_.PSIsContainer -and ($srcLibNames -notcontains $_.Name) })

  if (-not $DryRun) {
    $scriptChecks = @($dstEntry, $dstVer)
    if ($uiModeNorm) { $scriptChecks += $dstIni }
    foreach ($rs in $extraRootScripts) { $scriptChecks += (Join-Path $dstScripts $rs.Name) }
    foreach ($lf in $srcLibs) { $scriptChecks += (Join-Path $dstLib $lf.Name) }
    foreach ($sl in $staleLibs) { $scriptChecks += $sl.FullName }
    foreach ($sc in $scriptChecks) {
      $issue = Get-TargetFileIssue $sc $false
      if ($null -ne $issue) {
        Write-Host "ERROR: $($issue.Message)"
        return $issue.Code
      }
    }
    if ($env:LOCALAPPDATA) {
      $stateFileCheck = Join-Path $env:LOCALAPPDATA 'RewindVI\path.txt'
      $stIssue = Get-TargetFileIssue $stateFileCheck $false
      if ($null -ne $stIssue) {
        Write-Host "ERROR: $($stIssue.Message)"
        return $stIssue.Code
      }
    }
  }

  $ops = @()
  foreach ($lf in $srcLibs) {
    $ops += @{ Src = $lf.FullName; Dst = (Join-Path $dstLib $lf.Name); Rel = ('scripts\lib\' + $lf.Name); Kind = 'copy' }
  }
  foreach ($rs in $extraRootScripts) {
    $ops += @{ Src = $rs.FullName; Dst = (Join-Path $dstScripts $rs.Name); Rel = ('scripts\' + $rs.Name); Kind = 'copy' }
  }
  $ops += @{ Src = $payloadEntry; Dst = $dstEntry; Rel = 'scripts\RewindVI.luau'; Kind = 'copy' }
  if ($needBinWrite) {
    $ops += @{ Src = $payloadBin; Dst = $dstBin; Rel = $RewindViBinaryName; Kind = 'copy' }
  } elseif ($Detailed) {
    Write-Host "$RewindViBinaryName is already current."
  }
  foreach ($sl in $staleLibs) {
    $ops += @{ Src = $null; Dst = $sl.FullName; Rel = ('scripts\lib\' + $sl.Name); Kind = 'delete' }
  }
  foreach ($leg in $activeLegacy) {
    $ops += @{ Src = $null; Dst = $leg.Path; Rel = $leg.Name; Kind = 'delete' }
  }

  $backupDir = New-UniqueBackupDir $TargetMods
  $backupItems = @()
  $seenBackup = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
  foreach ($op in $ops) {
    if ((Test-Path -LiteralPath $op.Dst -PathType Leaf) -and $seenBackup.Add($op.Dst)) {
      $backupItems += @{ Dst = $op.Dst; Rel = $op.Rel }
    }
  }
  if ($uiModeNorm -and (Test-Path -LiteralPath $dstIni -PathType Leaf) -and $seenBackup.Add($dstIni)) {
    $backupItems += @{ Dst = $dstIni; Rel = 'scripts\RewindVI.ini' }
  }
  if ((Test-Path -LiteralPath $dstVer -PathType Leaf) -and $seenBackup.Add($dstVer)) {
    $backupItems += @{ Dst = $dstVer; Rel = 'RewindVI.version' }
  }

  if ($DryRun) {
    if ($backupItems.Count -gt 0) {
      Write-Host "Backing up to `"$backupDir`""
    }
    foreach ($op in $ops) {
      if ($op.Kind -eq 'copy') {
        Write-Host "[dry-run] copy `"$($op.Src)`" -> `"$($op.Dst)`""
      } else {
        Write-Host "[dry-run] delete `"$($op.Dst)`""
      }
    }
    if ($uiModeNorm) {
      Write-Host "[dry-run] would set ui_mode = $uiModeNorm in `"$dstIni`""
      if ($uiModeNorm -eq 'vicemenu') {
        Write-Host "Note: RewindVI's menu hotkey (key_menu) defaults to \ (0xDC) via menuPageOpen; moving ViceMenu's own hotkey off F4 uses open=0xDC in ViceMenu.ini."
      }
    }
    Write-Host 'Dry run complete.'
    return 0
  }

  $backedUp = @{}
  $created = @()
  $modified = @()
  $tmpFiles = @()
  try {
    if ($backupItems.Count -gt 0) {
      foreach ($bi in $backupItems) {
        $bdst = Join-Path $backupDir $bi.Rel
        $bparent = Split-Path -Parent $bdst
        [IO.Directory]::CreateDirectory($bparent) | Out-Null
        Copy-Item -LiteralPath $bi.Dst -Destination $bdst -Force
        $backedUp[$bi.Dst.ToLowerInvariant()] = @{ Orig = $bi.Dst; Backup = $bdst }
      }
      if ($Detailed) { Write-Host "Backing up to `"$backupDir`"" }
    }

    [IO.Directory]::CreateDirectory($dstLib) | Out-Null

    foreach ($op in $ops) {
      $dst = $op.Dst
      $key = $dst.ToLowerInvariant()
      if ($op.Kind -eq 'copy') {
        $existed = Test-Path -LiteralPath $dst -PathType Leaf
        $tmpDst = "$dst." + [Guid]::NewGuid().ToString('N').Substring(0, 8) + '.tmp'
        $tmpFiles += $tmpDst
        Copy-Item -LiteralPath $op.Src -Destination $tmpDst -Force
        Move-Item -LiteralPath $tmpDst -Destination $dst -Force
        if ($existed) {
          if (-not ($modified -contains $key)) { $modified += $key }
        } else {
          if (-not ($created -contains $dst)) { $created += $dst }
        }
        if ($Detailed) { Write-Host "Installed `"$dst`"" }
      } else {
        Remove-Item -LiteralPath $dst -Force
        if (-not ($modified -contains $key)) { $modified += $key }
        if ($Detailed) { Write-Host "Removed `"$dst`"" }
      }
    }

    # Test hook for verifying rollback in isolated smoke tests only.
    if ($env:REWINDVI_TEST_FAIL_AFTER_COPY -eq '1') {
      throw 'simulated post-copy failure for rollback test'
    }

    if ($uiModeNorm) {
      $hadIni = Test-Path -LiteralPath $dstIni -PathType Leaf
      Set-IniUiMode $dstIni $uiModeNorm
      if ($hadIni) {
        $ik = $dstIni.ToLowerInvariant()
        if (-not ($modified -contains $ik)) { $modified += $ik }
      } else {
        if (-not ($created -contains $dstIni)) { $created += $dstIni }
      }
      if ($Detailed) { Write-Host "Configured ui_mode = $uiModeNorm in `"$dstIni`"" }
    }

    $hadVer = Test-Path -LiteralPath $dstVer -PathType Leaf
    Write-Utf8NoBomAtomic $dstVer $newVer
    if ($hadVer) {
      $vk = $dstVer.ToLowerInvariant()
      if (-not ($modified -contains $vk)) { $modified += $vk }
    } else {
      $created += $dstVer
    }

    if ($env:LOCALAPPDATA) {
      $stateFile = Join-Path $env:LOCALAPPDATA 'RewindVI\path.txt'
      Write-Utf8NoBomAtomic $stateFile $TargetMods
    }
  } catch {
    $origErr = $_.Exception.Message
    Write-Host "ERROR: install failed: $origErr"
    foreach ($tf in $tmpFiles) {
      if (Test-Path -LiteralPath $tf) { Remove-Item -LiteralPath $tf -Force -ErrorAction SilentlyContinue }
    }
    $rollbackFailed = $false
    foreach ($mk in $modified) {
      if ($backedUp.ContainsKey($mk)) {
        $entry = $backedUp[$mk]
        try {
          $parent = Split-Path -Parent $entry.Orig
          if ($parent) { [IO.Directory]::CreateDirectory($parent) | Out-Null }
          Copy-Item -LiteralPath $entry.Backup -Destination $entry.Orig -Force
        } catch {
          $rollbackFailed = $true
          Write-Host "WARN: rollback failed for `"$($entry.Orig)`": $($_.Exception.Message)"
        }
      }
    }
    foreach ($cf in $created) {
      try {
        if (Test-Path -LiteralPath $cf -PathType Leaf) { Remove-Item -LiteralPath $cf -Force }
      } catch {
        $rollbackFailed = $true
        Write-Host "WARN: rollback cleanup failed for `"$cf`": $($_.Exception.Message)"
      }
    }
    if (-not $rollbackFailed -and ($modified.Count -gt 0 -or $created.Count -gt 0)) {
      Write-Host 'Rolled back previous installation cleanly.'
    }
    return 4
  }

  if ($activeLegacy.Count -gt 0) {
    $legNames = @($activeLegacy | ForEach-Object { $_.Name }) -join ', '
    Write-Host "Migrated legacy file(s) to RewindVI-backup\: $legNames"
  }
  if ($uiModeNorm -eq 'vicemenu') {
    Write-Host "Note: RewindVI's menu hotkey (key_menu) defaults to \ (0xDC) via menuPageOpen; moving ViceMenu's own hotkey off F4 uses open=0xDC in ViceMenu.ini."
  }
  if ($oldVer -and -not $oldVer.Equals($newVer, [StringComparison]::OrdinalIgnoreCase)) {
    Write-Host "VERSION $oldVer -> $newVer"
  } else {
    Write-Host 'OK'
  }
  return 0
}

function Test-ModFileName([string]$FileName) {
  if (-not $FileName) { return $false }
  $lower = $FileName.ToLowerInvariant()
  if ($lower.EndsWith('.asi.disabled') -or $lower.EndsWith('.dll.disabled')) { return $true }
  $ext = [IO.Path]::GetExtension($lower)
  return ($OtherModExtensions -contains $ext)
}

function Get-OtherMods([string]$TargetMods) {
  $found = New-Object 'System.Collections.Generic.List[string]'
  $ignoreRoot = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
  foreach ($a in $AllRewindViBinaryNames) { $null = $ignoreRoot.Add($a) }
  foreach ($s in $SharedDepNames) { $null = $ignoreRoot.Add($s) }

  Get-ChildItem -LiteralPath $TargetMods -File -Force -ErrorAction SilentlyContinue | Sort-Object Name | ForEach-Object {
    $isRewindBackup = ($_.Name -match '(?i)^rewindvi([_-][A-Za-z0-9._-]+)?\.(asi|dll)\.(disabled|bak)$')
    if (-not $ignoreRoot.Contains($_.Name) -and -not $isRewindBackup -and (Test-ModFileName $_.Name)) {
      $found.Add($_.Name)
    }
  }

  $pluginsDir = Join-Path $TargetMods 'plugins'
  if ((Test-Path -LiteralPath $pluginsDir -PathType Container) -and -not (Test-ReparsePoint $pluginsDir)) {
    Get-ChildItem -LiteralPath $pluginsDir -File -Force -ErrorAction SilentlyContinue | Sort-Object Name | ForEach-Object {
      if (Test-ModFileName $_.Name) {
        $found.Add('plugins\' + $_.Name)
      }
    }
  }

  $scriptsDir = Join-Path $TargetMods 'scripts'
  if ((Test-Path -LiteralPath $scriptsDir -PathType Container) -and -not (Test-ReparsePoint $scriptsDir)) {
    Get-ChildItem -LiteralPath $scriptsDir -File -Force -ErrorAction SilentlyContinue | Sort-Object Name | ForEach-Object {
      if (-not $_.Name.Equals('RewindVI.luau', [StringComparison]::OrdinalIgnoreCase) -and (Test-ModFileName $_.Name)) {
        $found.Add('scripts\' + $_.Name)
      }
    }
    $libDir = Join-Path $scriptsDir 'lib'
    if ((Test-Path -LiteralPath $libDir -PathType Container) -and -not (Test-ReparsePoint $libDir)) {
      Get-ChildItem -LiteralPath $libDir -File -Force -ErrorAction SilentlyContinue | Sort-Object Name | ForEach-Object {
        $isRewindLib = ($_.Name -match '(?i)^rewindvi_.*\.luau$')
        if (-not $isRewindLib -and (Test-ModFileName $_.Name)) {
          $found.Add('scripts\lib\' + $_.Name)
        }
      }
    }
    $pkgDir = Join-Path $scriptsDir 'packages'
    if ((Test-Path -LiteralPath $pkgDir -PathType Container) -and -not (Test-ReparsePoint $pkgDir)) {
      Get-ChildItem -LiteralPath $pkgDir -Directory -Force -ErrorAction SilentlyContinue | Sort-Object Name | ForEach-Object {
        if (-not (Test-ReparsePoint $_.FullName)) {
          $found.Add('scripts\packages\' + $_.Name + '\')
        }
      }
    }
  }

  return $found.ToArray()
}

function Write-OtherModsWarning([string]$TargetMods, [string[]]$OtherMods, [string[]]$SharedFound = @()) {
  if (-not $OtherMods -or $OtherMods.Count -eq 0) { return }
  $maxShow = 15
  Write-Host ''
  Write-Host "WARNING: $($OtherMods.Count) other mod file(s) detected in `"$TargetMods`":"
  for ($i = 0; $i -lt [Math]::Min($OtherMods.Count, $maxShow); $i++) {
    Write-Host "  - $($OtherMods[$i])"
  }
  if ($OtherMods.Count -gt $maxShow) {
    Write-Host "  ... and $($OtherMods.Count - $maxShow) more."
  }
  $sharedLabel = if ($SharedFound -and $SharedFound.Count -gt 0) { $SharedFound -join ' / ' } else { 'shared ViceHook files' }
  Write-Host "WARNING: Deleting $sharedLabel may BREAK those mods!"
  Write-Host 'Other mod files themselves will NOT be modified or deleted.'
}

function Read-YesNo([string]$Prompt, [bool]$DefaultOnEmpty, [bool]$DefaultOnEof) {
  Write-Host -NoNewline $Prompt
  $ans = Read-Host
  if ($null -eq $ans) { return $DefaultOnEof }
  $t = $ans.Trim()
  if (-not $t) { return $DefaultOnEmpty }
  return ($t -match '^[yY]')
}

function Invoke-UninstallCore([string]$TargetMods, [string]$DepsMode = 'ask') {
  if (-not $TargetMods -or -not (Test-Path -LiteralPath $TargetMods -PathType Container)) {
    Write-Host "ERROR: mods folder not found: `"$TargetMods`""
    return 1
  }
  $TargetMods = Trim-TrailingSlashSafe (Get-Item -LiteralPath $TargetMods -Force).FullName
  $dstScripts = Join-Path $TargetMods 'scripts'
  $dstLib = Join-Path $dstScripts 'lib'
  $dstEntry = Join-Path $dstScripts 'RewindVI.luau'
  $dstVer = Join-Path $TargetMods 'RewindVI.version'

  try {
    Assert-NoReparseInside $TargetMods $dstScripts
    Assert-NoReparseInside $TargetMods $dstLib
    Assert-NoReparseInside $TargetMods $dstEntry
    Assert-NoReparseInside $TargetMods $dstVer
    foreach ($aName in $AllRewindViBinaryNames) {
      Assert-NoReparseInside $TargetMods (Join-Path $TargetMods $aName)
    }
    foreach ($sName in $SharedDepNames) {
      Assert-NoReparseInside $TargetMods (Join-Path $TargetMods $sName)
    }
  } catch {
    Write-Host "ERROR: $($_.Exception.Message)"
    return 4
  }

  $coreFiles = New-Object 'System.Collections.Generic.List[string]'
  if (Test-Path -LiteralPath $dstEntry -PathType Leaf) { $coreFiles.Add($dstEntry) }
  if (Test-Path -LiteralPath $dstLib -PathType Container) {
    Get-ChildItem -LiteralPath $dstLib -Filter 'rewindvi_*.luau' -File -Force -ErrorAction SilentlyContinue | Sort-Object Name | ForEach-Object {
      if ($_.Attributes -band [IO.FileAttributes]::ReparsePoint) {
        Write-Host "WARN: skipping symlink/reparse point: `"$($_.FullName)`""
      } else {
        $coreFiles.Add($_.FullName)
      }
    }
  }
  if (Test-Path -LiteralPath $dstVer -PathType Leaf) { $coreFiles.Add($dstVer) }

  $rewindAsiPaths = New-Object 'System.Collections.Generic.List[string]'
  foreach ($aName in $AllRewindViBinaryNames) {
    $ap = Join-Path $TargetMods $aName
    if (Test-Path -LiteralPath $ap -PathType Leaf) {
      $rewindAsiPaths.Add($ap)
    }
  }
  $rewindAsiNamesFound = @($rewindAsiPaths | ForEach-Object { [IO.Path]::GetFileName($_) })
  $sharedDepPaths = New-Object 'System.Collections.Generic.List[string]'
  foreach ($sName in $SharedDepNames) {
    $sp = Join-Path $TargetMods $sName
    if (Test-Path -LiteralPath $sp -PathType Leaf) {
      $sharedDepPaths.Add($sp)
    }
  }

  $stateFile = ''
  $removeStateFile = $false
  if ($env:LOCALAPPDATA) {
    $candState = Join-Path $env:LOCALAPPDATA 'RewindVI\path.txt'
    if ((Test-Path -LiteralPath $candState -PathType Leaf) -and -not (Test-ReparsePoint $candState)) {
      $savedNorm = Normalize-FullPath (Read-TextTrimmed $candState)
      $targetNorm = Normalize-FullPath $TargetMods
      if ($savedNorm -and $savedNorm.Equals($targetNorm, [StringComparison]::OrdinalIgnoreCase)) {
        $stateFile = $candState
        $removeStateFile = $true
      }
    }
  }

  $otherMods = @(Get-OtherMods $TargetMods)

  $preservedList = New-Object 'System.Collections.Generic.List[string]'
  foreach ($relKeep in @(
    'scripts\RewindVI.ini',
    'RewindVI.ini',
    'scripts\.data\RewindVI.json',
    'ViceHook.ini',
    'ViceMenu.ini',
    'RewindVI-backup'
  )) {
    if (Test-Path -LiteralPath (Join-Path $TargetMods $relKeep)) {
      $preservedList.Add($relKeep)
    }
  }

  Write-Host ''
  Write-Host "Target mods folder: `"$TargetMods`""
  if ($coreFiles.Count -gt 0) {
    Write-Host "RewindVI core files found: $($coreFiles.Count)"
    if ($Detailed) {
      foreach ($cf in $coreFiles) {
        Write-Host "  - $($cf.Substring($TargetMods.Length).TrimStart('\'))"
      }
    }
  } else {
    Write-Host 'No RewindVI core script/version files found in this folder.'
  }
  if ($rewindAsiPaths.Count -gt 0) {
    $depLabel = if ($rewindAsiPaths.Count -eq 1) { 'dependency' } else { 'dependencies' }
    Write-Host "RewindVI-specific $depLabel found: $($rewindAsiNamesFound -join ', ')"
  }
  if ($sharedDepPaths.Count -gt 0) {
    $sharedNamesFound = @($sharedDepPaths | ForEach-Object { [IO.Path]::GetFileName($_) })
    Write-Host "Shared ViceHook dependencies found: $($sharedNamesFound -join ', ')"
  }
  if ($preservedList.Count -gt 0) {
    Write-Host "Preserved configs/backups: $($preservedList -join ', ')"
  }

  $interactive = (-not $Yes -and -not $DryRun)
  if ($interactive) {
    Write-Host ''
    $proceed = Read-YesNo "Remove RewindVI from `"$TargetMods`"? (RewindVI.ini, RewindVI-backup\, and other mods are kept) [y/N] " $false $false
    if (-not $proceed) {
      Write-Host 'Cancelled.'
      return 0
    }
  }

  $removeRewindAsis = $false
  $removeSharedDeps = $false

  $sharedNamesFound = @($sharedDepPaths | ForEach-Object { [IO.Path]::GetFileName($_) })
  if ($DepsMode -eq 'keep') {
    $removeRewindAsis = $false
    $removeSharedDeps = $false
  } elseif ($DepsMode -eq 'remove') {
    $removeRewindAsis = ($rewindAsiPaths.Count -gt 0)
    $removeSharedDeps = ($sharedDepPaths.Count -gt 0)
    if ($removeSharedDeps -and $otherMods.Count -gt 0) {
      Write-OtherModsWarning $TargetMods $otherMods $sharedNamesFound
    }
  } elseif ($Yes -or $DryRun) {
    $removeRewindAsis = ($rewindAsiPaths.Count -gt 0)
    $removeSharedDeps = $false
    if ($DryRun -and $sharedDepPaths.Count -gt 0) {
      Write-Host ''
      Write-Host '[dry-run] Interactive run would ask separately whether to delete shared ViceHook dependencies:'
      foreach ($sp in $sharedDepPaths) {
        Write-Host "  - $([IO.Path]::GetFileName($sp))"
      }
      if ($otherMods.Count -gt 0) {
        Write-OtherModsWarning $TargetMods $otherMods $sharedNamesFound
      }
    }
  } else {
    if ($rewindAsiPaths.Count -gt 0) {
      Write-Host ''
      $depLabel = if ($rewindAsiPaths.Count -eq 1) { 'dependency' } else { 'dependencies' }
      Write-Host "RewindVI-specific $depLabel (.asi) found:"
      foreach ($an in $rewindAsiNamesFound) {
        Write-Host "  - $an"
      }
      Write-Host 'Used only by RewindVI.'
      $removeRewindAsis = Read-YesNo "Delete $($rewindAsiNamesFound -join ', ')? [Y/n] " $true $false
    }
    if ($sharedDepPaths.Count -gt 0) {
      Write-Host ''
      Write-Host 'Shared ViceHook dependencies (.asi/.dll) found:'
      foreach ($sn in $sharedNamesFound) {
        Write-Host "  - $sn"
      }
      if ($otherMods.Count -gt 0) {
        Write-OtherModsWarning $TargetMods $otherMods $sharedNamesFound
      } else {
        Write-Host 'No other .asi/.dll/.luau/.lua mods were detected in this folder.'
      }
      $removeSharedDeps = Read-YesNo "Also delete shared ViceHook dependencies ($($sharedNamesFound -join ', '))? [y/N] " $false $false
    }
  }

  $binaryTargets = New-Object 'System.Collections.Generic.List[string]'
  if ($removeRewindAsis) {
    foreach ($ap in $rewindAsiPaths) { $binaryTargets.Add($ap) }
  }
  if ($removeSharedDeps) {
    foreach ($sp in $sharedDepPaths) { $binaryTargets.Add($sp) }
  }

  $allTargets = New-Object 'System.Collections.Generic.List[string]'
  foreach ($cf in $coreFiles) { $allTargets.Add($cf) }
  foreach ($bt in $binaryTargets) { $allTargets.Add($bt) }

  # Always check running game and file locks when any binary target is selected.
  if ($binaryTargets.Count -gt 0) {
    $gameReason = Get-RunningGameReason $TargetMods
    if ($gameReason) {
      if ($DryRun) {
        Write-Host "[dry-run] WARN: $gameReason; close the game before deleting .asi/.dll files."
      } else {
        Write-Host "ERROR: Close the game and launcher before deleting .asi/.dll files ($gameReason)."
        Write-Host 'Nothing was deleted. Close the game/launcher (or clear read-only flags) and try again.'
        return 8
      }
    }
    $hasBinaryIssues = $false
    $binaryExitCode = 0
    foreach ($bt in $binaryTargets) {
      $issue = Get-TargetFileIssue $bt $true
      if ($null -ne $issue) {
        if ($DryRun) {
          Write-Host "[dry-run] WARN: $($issue.Message)"
        } else {
          Write-Host "ERROR: $($issue.Message)"
          $hasBinaryIssues = $true
          if ($binaryExitCode -ne 8) { $binaryExitCode = $issue.Code }
        }
      }
    }
    if ($hasBinaryIssues) {
      Write-Host 'Nothing was deleted. Close the game/launcher (or clear read-only flags) and try again.'
      return $(if ($binaryExitCode -ne 0) { $binaryExitCode } else { 8 })
    }
  }

  $hasCoreIssues = $false
  foreach ($cf in $coreFiles) {
    $it = Get-Item -LiteralPath $cf -Force
    $issue = $null
    if ($it.PSIsContainer) {
      $issue = "path is a directory, expected a file: `"$cf`""
    } elseif ($it.Attributes -band [IO.FileAttributes]::ReparsePoint) {
      $issue = "refusing to delete symlink/reparse point: `"$cf`""
    } elseif ($it.IsReadOnly) {
      $issue = "file is read-only: `"$cf`""
    }
    if ($issue) {
      if ($DryRun) {
        Write-Host "[dry-run] WARN: $issue"
      } else {
        Write-Host "ERROR: $issue"
        $hasCoreIssues = $true
      }
    }
  }
  if ($hasCoreIssues) {
    Write-Host 'Nothing was deleted. Fix the reported file issue(s) and try again.'
    return 4
  }

  $hadError = $false
  foreach ($f in $allTargets) {
    if ($DryRun) {
      Write-Host "[dry-run] delete `"$f`""
      continue
    }
    try {
      Assert-NoReparseInside $TargetMods $f
      Remove-Item -LiteralPath $f -Force
      if ($Detailed) { Write-Host "Removed `"$f`"" }
    } catch {
      $hadError = $true
      Write-Host "ERROR: could not delete `"$f`": $($_.Exception.Message)"
    }
  }

  if ($removeStateFile -and $stateFile) {
    if ($DryRun) {
      Write-Host "[dry-run] delete `"$stateFile`""
    } else {
      try {
        if ((Test-Path -LiteralPath $stateFile -PathType Leaf) -and -not (Test-ReparsePoint $stateFile)) {
          Remove-Item -LiteralPath $stateFile -Force -ErrorAction SilentlyContinue
          if ($Detailed) { Write-Host "Removed `"$stateFile`"" }
        }
      } catch {
        $hadError = $true
        Write-Host "ERROR: could not delete `"$stateFile`": $($_.Exception.Message)"
      }
    }
  }

  if ($DryRun) {
    if ($rewindAsiPaths.Count -gt 0 -and -not $removeRewindAsis) {
      foreach ($ap in $rewindAsiPaths) {
        Write-Host "[dry-run] keep `"$ap`""
      }
    }
    if (-not $removeSharedDeps) {
      foreach ($sp in $sharedDepPaths) {
        Write-Host "[dry-run] keep `"$sp`""
      }
    }
    Write-Host 'Dry run complete.'
    return 0
  }

  if ($hadError) { return 4 }

  if ($rewindAsiPaths.Count -gt 0 -and -not $removeRewindAsis) {
    Write-Host "Kept $($rewindAsiNamesFound -join ', ')"
  }
  if (-not $removeSharedDeps -and $sharedDepPaths.Count -gt 0) {
    $keptShared = @($sharedDepPaths | ForEach-Object { [IO.Path]::GetFileName($_) })
    Write-Host "Kept shared ViceHook dependencies: $($keptShared -join ', ')"
  }
  if ($preservedList.Count -gt 0) {
    Write-Host "Kept configs/backups: $($preservedList -join ', ')"
  }
  Write-Host 'OK'
  return 0
}

# ---- dispatch ----
switch ($Action) {
  'VerifyPayload' {
    $sd = $env:REWINDVI_SCRIPT_DIR
    if (-not $sd -or -not (Test-Path -LiteralPath $sd -PathType Container)) {
      Write-Host 'ERROR: package directory not found.'
      exit 5
    }
    try {
      $null = Get-VerifiedManifestMap $sd
      exit 0
    } catch {
      Write-Host "ERROR: $($_.Exception.Message)"
      exit 5
    }
  }
  'ResolveMods' {
    $r = Resolve-TargetModsInternal $ModsFolder
    if (-not $r) { exit 1 }
    Write-Output $r
    exit 0
  }
  'RunInstall' {
    $sd = $env:REWINDVI_SCRIPT_DIR
    $targetMods = ''
    $selectedUi = ''
    try {
      if (-not $sd -or -not (Test-Path -LiteralPath $sd -PathType Container)) {
        Write-Host 'ERROR: package directory not found.'
        Write-ManualInstallGuide $targetMods $selectedUi $sd
        exit 3
      }
      $targetMods = Resolve-TargetModsInternal $ModsFolder
      if (-not $targetMods) {
        Write-ManualInstallGuide $targetMods $selectedUi $sd
        exit 1
      }

      $selectedUi = Resolve-UiModeSelection $UiMode $targetMods
      if (-not $selectedUi) {
        Write-ManualInstallGuide $targetMods $selectedUi $sd
        exit 2
      }

      $manifest = @{}
      try {
        $manifest = Get-VerifiedManifestMap $sd
      } catch {
        Write-Host "ERROR: $($_.Exception.Message)"
        Write-ManualInstallGuide $targetMods $selectedUi $sd
        exit 5
      }

      # Validate payload structure, VERSION format, and PE header BEFORE touching ViceHook.
      $pvRc = Test-PayloadValid $sd $manifest
      if ($pvRc -ne 0) {
        Write-ManualInstallGuide $targetMods $selectedUi $sd
        exit $pvRc
      }

      $vhRc = Invoke-ViceHookCore $targetMods $selectedUi
      if ($vhRc -ne 0) {
        Write-ManualInstallGuide $targetMods $selectedUi $sd
        if ($vhRc -eq 8) { exit 8 }
        exit 6
      }

      $instRc = Invoke-InstallCore $sd $targetMods $manifest $selectedUi
      if ($instRc -ne 0) {
        Write-ManualInstallGuide $targetMods $selectedUi $sd
      }
      exit $instRc
    } catch {
      Write-Host "ERROR: unexpected installer failure: $($_.Exception.Message)"
      Write-ManualInstallGuide $targetMods $selectedUi $sd
      exit 1
    }
  }
  'RunUninstall' {
    if ($RemoveDeps -and $KeepDeps) {
      Write-Host 'ERROR: -RemoveDeps and -KeepDeps cannot be used together'
      exit 2
    }
    $depsMode = if ($RemoveDeps) { 'remove' } elseif ($KeepDeps) { 'keep' } else { 'ask' }
    $targetMods = Resolve-TargetModsInternal $ModsFolder
    if (-not $targetMods) { exit 1 }
    $unRc = Invoke-UninstallCore $targetMods $depsMode
    exit $unRc
  }
  'Install' {
    $sd = $env:REWINDVI_SCRIPT_DIR
    $targetMods = if ($ModsFolder) { $ModsFolder } else { $env:REWINDVI_MODS_FOLDER }
    $selectedUi = if ($UiMode) { $UiMode } else { $env:REWINDVI_UI_MODE }
    try {
      if (-not $sd -or -not (Test-Path -LiteralPath $sd -PathType Container)) {
        Write-Host 'ERROR: package directory not found.'
        Write-ManualInstallGuide $targetMods $selectedUi $sd
        exit 3
      }
      $manifest = @{}
      try {
        $manifest = Get-VerifiedManifestMap $sd
      } catch {
        Write-Host "ERROR: $($_.Exception.Message)"
        Write-ManualInstallGuide $targetMods $selectedUi $sd
        exit 5
      }
      $instRc = Invoke-InstallCore $sd $targetMods $manifest $selectedUi
      if ($instRc -ne 0) {
        Write-ManualInstallGuide $targetMods $selectedUi $sd
      }
      exit $instRc
    } catch {
      Write-Host "ERROR: unexpected installer failure: $($_.Exception.Message)"
      Write-ManualInstallGuide $targetMods $selectedUi $sd
      exit 1
    }
  }
  'Uninstall' {
    if ($RemoveDeps -and $KeepDeps) {
      Write-Host 'ERROR: -RemoveDeps and -KeepDeps cannot be used together'
      exit 2
    }
    $depsMode = if ($RemoveDeps) { 'remove' } elseif ($KeepDeps) { 'keep' } else { 'ask' }
    $targetMods = if ($ModsFolder) { $ModsFolder } else { $env:REWINDVI_MODS_FOLDER }
    exit (Invoke-UninstallCore $targetMods $depsMode)
  }
  default {
    $targetMods = if ($ModsFolder) { $ModsFolder } else { $env:REWINDVI_MODS_FOLDER }
    $selectedUi = if ($UiMode) { Normalize-UiMode $UiMode } else { Normalize-UiMode $env:REWINDVI_UI_MODE }
    if (-not $selectedUi) { $selectedUi = 'vicemenu' }
    exit (Invoke-ViceHookCore $targetMods $selectedUi)
  }
}
