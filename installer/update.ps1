<#
.SYNOPSIS
  Updates RewindVI to the latest GitHub release.

.DESCRIPTION
  Compares the installed version (<mods>\RewindVI.version) with the latest
  RewindVI release (rewindvi-release.json on the GitHub release), downloads
  the newer package, verifies its size, SHA-256, safe archive layout,
  SHA256SUMS.txt and VERSION, extracts it and runs that package's install.bat
  against the same mods folder.

  When RewindVI files are not installed at all, asks whether to run the
  install.bat that sits next to this script.

  REWINDVI_RELEASE_URL overrides the release metadata URL (https:// for remote
  feeds; local path or file:/// URI is accepted ONLY when this override is set
  explicitly for offline/smoke tests). REWINDVI_REPO overrides the owner/repo
  slug; otherwise REPO.txt written into the release zip is used.

  Exit code 0: up to date, installed/updated, dry-run, help, or user declined.
  Exit code 1: error (network, bad release data, checksum mismatch, zip slip, ...).
#>
param(
  [string]$ModsFolder,
  [switch]$Yes,
  [switch]$DryRun,
  [switch]$Verbose,
  [switch]$Help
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

$UserAgent = 'RewindVI-updater'
$MaxJsonBytes = 1048576
$MaxZipBytes = 104857600
$MaxZipEntries = 500
$MaxZipExtractBytes = 104857600
$MaxRedirects = 5
$scriptDir = $PSScriptRoot
if (-not $scriptDir) { $scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path }

if (-not $ModsFolder -and $env:REWINDVI_MODS_ARG) {
  $ModsFolder = $env:REWINDVI_MODS_ARG
}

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

function Trim-TrailingSlashSafe([string]$Path) {
  if (-not $Path) { return '' }
  $p = $Path.Trim()
  while ($p.EndsWith('\') -and $p -notmatch '^[A-Za-z]:\\$') {
    $p = $p.Substring(0, $p.Length - 1)
  }
  return $p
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

function Get-LocalPath([string]$Uri) {
  if (-not $Uri) { return $null }
  if ($Uri -match '^file://') {
    try {
      $u = [Uri]$Uri
      # Reject remote UNC file://host/share references.
      if ($u.Host -and $u.Host -ne 'localhost') { return $null }
      if ($u.IsUnc) { return $null }
      return $u.LocalPath
    } catch { return $null }
  }
  if ($Uri -notmatch '^[a-zA-Z][a-zA-Z0-9+.-]*://') {
    # Reject UNC network paths (\\server\share) for local override.
    if ($Uri.StartsWith('\\')) { return $null }
    if (Test-Path -LiteralPath $Uri -PathType Leaf) {
      return (Resolve-Path -LiteralPath $Uri).Path
    }
  }
  return $null
}

# Windows PowerShell 5.1 (.NET HttpWebRequest) sometimes fails TLS handshakes
# with GitHub. curl.exe ships with Windows 10/11 and uses Schannel, so try it
# first with HTTPS-only redirect enforcement, then fall back to strict HttpWebRequest.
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

function Get-Text([string]$Uri, [bool]$AllowLocal) {
  if ($AllowLocal) {
    $local = Get-LocalPath $Uri
    if ($local) {
      $len = (Get-Item -LiteralPath $local).Length
      if ($len -gt $MaxJsonBytes) { throw "Release metadata exceeds $MaxJsonBytes bytes" }
      return [IO.File]::ReadAllText($local, [Text.Encoding]::UTF8)
    }
  }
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

function Save-UrlToFile([string]$Uri, [string]$Destination, [bool]$AllowLocal, [int64]$MaxBytes) {
  if ($AllowLocal) {
    $local = Get-LocalPath $Uri
    if ($local) {
      $len = (Get-Item -LiteralPath $local).Length
      if ($len -le 0 -or $len -gt $MaxBytes) { throw "Local release zip has invalid size: $len" }
      Copy-Item -LiteralPath $local -Destination $Destination -Force
      return
    }
  }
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

function Test-PackageManifest([string]$PkgDir) {
  $sumsPath = Join-Path $PkgDir 'SHA256SUMS.txt'
  if (-not (Test-Path -LiteralPath $sumsPath -PathType Leaf)) {
    throw 'the release zip has no SHA256SUMS.txt'
  }
  $rootFull = [IO.Path]::GetFullPath($PkgDir).TrimEnd('\')
  $rootPrefix = $rootFull + '\'
  $seen = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
  $lines = [IO.File]::ReadAllLines($sumsPath, [Text.Encoding]::UTF8)
  $count = 0
  for ($lineIdx = 0; $lineIdx -lt $lines.Count; $lineIdx++) {
    $line = $lines[$lineIdx]
    if ($lineIdx -eq 0 -and $line.Length -gt 0 -and $line[0] -eq [char]0xFEFF) {
      $line = $line.Substring(1)
    }
    if (-not $line -or -not $line.Trim()) { continue }
    $m = [regex]::Match($line, '^([0-9a-fA-F]{64})  (.+)$')
    if (-not $m.Success) { throw "malformed entry in SHA256SUMS.txt: `"$line`"" }
    $expect = $m.Groups[1].Value.ToLowerInvariant()
    $relRaw = $m.Groups[2].Value
    if ($relRaw.IndexOf([char]0) -ge 0 -or $relRaw.Contains(':') -or
        $relRaw.StartsWith('/') -or $relRaw.StartsWith('\') -or
        $relRaw.EndsWith('/') -or $relRaw.EndsWith('\')) {
      throw "unsafe path in SHA256SUMS.txt: `"$relRaw`""
    }
    $relNorm = $relRaw.Replace('/', '\')
    $parts = $relNorm.Split('\')
    foreach ($seg in $parts) {
      if (-not $seg -or $seg -eq '.' -or $seg -eq '..') {
        throw "unsafe path segment in SHA256SUMS.txt: `"$relRaw`""
      }
    }
    $relClean = $parts -join '\'
    $full = [IO.Path]::GetFullPath((Join-Path $rootFull $relClean))
    if (-not $full.StartsWith($rootPrefix, [StringComparison]::OrdinalIgnoreCase)) {
      throw "path in SHA256SUMS.txt escapes package root: `"$relRaw`""
    }
    if (-not $seen.Add($relClean)) {
      throw "duplicate entry in SHA256SUMS.txt: `"$relRaw`""
    }
    Assert-NoReparseInside $rootFull $full
    if (-not (Test-Path -LiteralPath $full -PathType Leaf)) {
      throw "listed in SHA256SUMS.txt but missing: `"$relRaw`""
    }
    if ((Get-Sha256 $full) -ne $expect) {
      throw "checksum mismatch inside release zip: `"$relRaw`""
    }
    $count++
  }
  if ($count -eq 0) { throw 'SHA256SUMS.txt in release zip has no entries' }
}

function ConvertTo-SemVer([string]$Text) {
  if (-not $Text) { return $null }
  $t = $Text.Trim()
  if ($t -match '^[vV]') { $t = $t.Substring(1) }
  $m = [regex]::Match($t, '^(\d+)\.(\d+)\.(\d+)(?:-[0-9A-Za-z.-]+)?$')
  if (-not $m.Success) { return $null }
  try {
    return [version]("{0}.{1}.{2}" -f $m.Groups[1].Value, $m.Groups[2].Value, $m.Groups[3].Value)
  } catch {
    return $null
  }
}

function Resolve-ModsFolder([string]$Given) {
  if ($Given) {
    $p = Trim-TrailingSlashSafe ($Given.Trim().Trim('"'))
    if (-not $p -or -not (Test-Path -LiteralPath $p -PathType Container)) { return $null }
    $item = Get-Item -LiteralPath $p
    $full = Trim-TrailingSlashSafe $item.FullName
    if ($item.Name -ieq 'mods') { return $full }
    if ((Test-Path -LiteralPath (Join-Path $full 'ViceHook.dll')) -or
        (Test-Path -LiteralPath (Join-Path $full 'ViceLuau.asi')) -or
        (Test-Path -LiteralPath (Join-Path $full 'ViceHook.log')) -or
        (Test-Path -LiteralPath (Join-Path $full 'RewindVI_INI.asi')) -or
        (Test-Path -LiteralPath (Join-Path $full 'RewindVI_Rewind.asi')) -or
        (Test-Path -LiteralPath (Join-Path $full 'RewindVI.version')) -or
        (Test-Path -LiteralPath (Join-Path $full 'scripts') -PathType Container)) {
      return $full
    }
    $child = Join-Path $full 'mods'
    if (Test-Path -LiteralPath $child -PathType Container) {
      return (Trim-TrailingSlashSafe (Get-Item -LiteralPath $child).FullName)
    }
    $parentDir = Split-Path -Parent $full
    if ($parentDir) {
      if ((Test-Path -LiteralPath (Join-Path $parentDir 'ViceHook.dll')) -or
          (Test-Path -LiteralPath (Join-Path $parentDir 'ViceLuau.asi'))) {
        return (Trim-TrailingSlashSafe (Get-Item -LiteralPath $parentDir).FullName)
      }
    }
    return $null
  }

  # Remembered by install.bat: %LOCALAPPDATA%\RewindVI\path.txt
  if ($env:LOCALAPPDATA) {
    $stateFile = Join-Path $env:LOCALAPPDATA 'RewindVI\path.txt'
    if (Test-Path -LiteralPath $stateFile -PathType Leaf) {
      $saved = Trim-TrailingSlashSafe (Read-TextTrimmed $stateFile)
      if ($saved -and (Test-Path -LiteralPath $saved -PathType Container)) {
        return (Trim-TrailingSlashSafe (Get-Item -LiteralPath $saved).FullName)
      }
    }
  }

  $cands = @()
  if ($env:LARP_MODS_DIR) { $cands += $env:LARP_MODS_DIR }
  if ($env:LOCALAPPDATA) {
    $cands += (Join-Path $env:LOCALAPPDATA 'VODKA\mods')
    $cands += (Join-Path $env:LOCALAPPDATA 'larp\mods')
    $cands += (Join-Path $env:LOCALAPPDATA 'victory\mods')
  }
  if ($env:DARNER_HOME) { $cands += (Join-Path $env:DARNER_HOME 'mods') }
  if ($env:LOCALAPPDATA) { $cands += (Join-Path $env:LOCALAPPDATA 'darner\mods') }

  $fallback = $null
  foreach ($c in $cands) {
    if (-not $c) { continue }
    $r = Resolve-ModsFolder $c
    if (-not $r) { continue }
    if (-not $fallback) { $fallback = $r }
    if ((Test-Path -LiteralPath (Join-Path $r 'scripts\RewindVI.luau')) -or
        (Test-Path -LiteralPath (Join-Path $r 'RewindVI.version')) -or
        (Test-Path -LiteralPath (Join-Path $r 'RewindVI_INI.asi')) -or
        (Test-Path -LiteralPath (Join-Path $r 'RewindVI_Rewind.asi'))) {
      return $r
    }
  }
  return $fallback
}

function Test-Installed([string]$Mods) {
  if (-not $Mods) { return $false }
  if (Test-Path -LiteralPath (Join-Path $Mods 'scripts\RewindVI.luau') -PathType Leaf) { return $true }
  if (Test-Path -LiteralPath (Join-Path $Mods 'RewindVI.version') -PathType Leaf) { return $true }
  if (Test-Path -LiteralPath (Join-Path $Mods 'RewindVI_INI.asi') -PathType Leaf) { return $true }
  if (Test-Path -LiteralPath (Join-Path $Mods 'RewindVI_Rewind.asi') -PathType Leaf) { return $true }
  return $false
}

function Invoke-InstallBat([string]$InstallBat, [string]$ModsArg, [bool]$PassMods, [bool]$PassYes, [bool]$PassVerbose) {
  $hadNoPause = Test-Path Env:REWINDVI_NO_PAUSE
  $oldNoPause = $env:REWINDVI_NO_PAUSE
  $hadFromUp = Test-Path Env:REWINDVI_FROM_UPDATER
  $oldFromUp = $env:REWINDVI_FROM_UPDATER
  $hadModsEnv = Test-Path Env:REWINDVI_MODS_FOLDER
  $oldModsEnv = $env:REWINDVI_MODS_FOLDER
  # update.bat owns the pause prompt for this window.
  $env:REWINDVI_NO_PAUSE = '1'
  try {
    $batText = ''
    try { $batText = [IO.File]::ReadAllText($InstallBat, [Text.Encoding]::ASCII) } catch {}
    $supportsEnvMods = $batText.Contains('REWINDVI_FROM_UPDATER')

    $psArgs = @()
    if ($PassMods) {
      if ($supportsEnvMods) {
        $env:REWINDVI_FROM_UPDATER = '1'
        $env:REWINDVI_MODS_FOLDER = $ModsArg
      } else {
        if ($ModsArg -match '["&|<>^%!]') {
          throw "Legacy install.bat cannot safely accept mods path containing cmd.exe metacharacters: `"$ModsArg`""
        }
        $psArgs += '-ModsFolder'
        $psArgs += $ModsArg
      }
    }
    if ($PassYes) { $psArgs += '-Yes' }
    if ($PassVerbose) { $psArgs += '-Verbose' }

    # Do NOT capture output into a variable, otherwise interactive prompts are hidden.
    # Use a script-scoped return slot so stdout stays live and unpolluted.
    $script:LastInstallRc = 1
    & $InstallBat @psArgs
    $script:LastInstallRc = $LASTEXITCODE
  } finally {
    if ($hadNoPause) { $env:REWINDVI_NO_PAUSE = $oldNoPause }
    else { Remove-Item Env:REWINDVI_NO_PAUSE -ErrorAction SilentlyContinue }
    if ($hadFromUp) { $env:REWINDVI_FROM_UPDATER = $oldFromUp }
    else { Remove-Item Env:REWINDVI_FROM_UPDATER -ErrorAction SilentlyContinue }
    if ($hadModsEnv) { $env:REWINDVI_MODS_FOLDER = $oldModsEnv }
    else { Remove-Item Env:REWINDVI_MODS_FOLDER -ErrorAction SilentlyContinue }
  }
}

if ($Help -or ($ModsFolder -and ($ModsFolder -ieq '-Help' -or $ModsFolder -eq '/?'))) {
  Write-Host @'
RewindVI updater

  update.bat                   check GitHub for a newer RewindVI and install it
  update.bat PATH              use PATH as the mods folder
  update.bat -ModsFolder DIR   same as update.bat DIR
  update.bat -DryRun           show what would happen, change nothing
  update.bat -Verbose          print every step
  update.bat -Yes              answer yes to prompts (install / ViceHook)
  update.bat -Help             this text

If RewindVI is not installed yet, update.bat asks whether to run install.bat.
'@
  exit 0
}

$mods = Resolve-ModsFolder $ModsFolder
if ($ModsFolder -and -not $mods) {
  Write-Host "ERROR: not a mods folder: `"$ModsFolder`""
  exit 1
}
$installBat = Join-Path $scriptDir 'install.bat'

# ---- not installed: offer to run install.bat -------------------------
if (-not (Test-Installed $mods)) {
  if ($DryRun) {
    if ($mods) { Write-Host "[dry-run] RewindVI is not installed in `"$mods`"; would offer to run install.bat" }
    else { Write-Host '[dry-run] RewindVI is not installed; would offer to run install.bat' }
    exit 0
  }
  $run = $false
  if ($Yes) {
    $run = $true
  } else {
    if ($mods) { Write-Host "RewindVI is not installed in `"$mods`"." }
    else { Write-Host 'RewindVI is not installed (no mods folder found).' }
    Write-Host -NoNewline 'Run install.bat? [y/N] '
    $answer = Read-Host
    if ($answer -match '^\s*[yY]') { $run = $true }
  }
  if (-not $run) {
    Write-Host 'Nothing to update.'
    exit 0
  }
  if (-not (Test-Path -LiteralPath $installBat -PathType Leaf)) {
    Write-Host "ERROR: install.bat was not found next to update.ps1 (`"$scriptDir`")"
    exit 1
  }
  Invoke-InstallBat $installBat $mods ([bool]$mods) ([bool]$Yes) ([bool]$Verbose)
  exit $script:LastInstallRc
}

# ---- installed: compare with the latest GitHub release ---------------
$localText = ''
$verFile = Join-Path $mods 'RewindVI.version'
if (Test-Path -LiteralPath $verFile -PathType Leaf) {
  $localText = Read-TextTrimmed $verFile
}
$localVer = ConvertTo-SemVer $localText
if (-not $localVer) {
  if ($localText) {
    Write-Host "WARN: installed RewindVI.version (`"$localText`") is not a valid semver; treating as 0.0.0."
  }
  $localVer = [version]'0.0.0'
}
$localDisplay = if ($localText) { $localText } else { '0.0.0' }

$repo = if ($env:REWINDVI_REPO) { $env:REWINDVI_REPO.Trim() } else { '' }
if (-not $repo) {
  $repoFile = Join-Path $scriptDir 'REPO.txt'
  if (Test-Path -LiteralPath $repoFile -PathType Leaf) {
    $repo = Read-TextTrimmed $repoFile
  }
}
if ($repo -and $repo -notmatch '^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$') {
  Write-Host "ERROR: invalid repository slug: `"$repo`""
  exit 1
}
if ($repo -and $repo.Contains('..')) {
  Write-Host "ERROR: invalid repository slug: `"$repo`""
  exit 1
}

$releaseUrlOverride = if ($env:REWINDVI_RELEASE_URL) { $env:REWINDVI_RELEASE_URL.Trim() } else { '' }
$allowLocalOverride = $false
if ($releaseUrlOverride) {
  $releaseUrl = $releaseUrlOverride
  $localOverridePath = Get-LocalPath $releaseUrlOverride
  if ($localOverridePath) {
    $allowLocalOverride = $true
  } else {
    try {
      $null = Assert-SafeHttpsGitHubUri $releaseUrlOverride
    } catch {
      Write-Host "ERROR: invalid REWINDVI_RELEASE_URL: $($_.Exception.Message)"
      exit 1
    }
  }
} else {
  if (-not $repo) {
    Write-Host 'ERROR: cannot tell which GitHub repository to check (REPO.txt is missing from this package).'
    Write-Host 'Set REWINDVI_REPO=owner/repo or REWINDVI_RELEASE_URL to override.'
    exit 1
  }
  $releaseUrl = "https://github.com/$repo/releases/latest/download/rewindvi-release.json"
}

try {
  $releaseText = Get-Text $releaseUrl $allowLocalOverride
  if (-not $releaseText -or -not $releaseText.Trim()) { throw 'release metadata is empty' }
  $release = $releaseText | ConvertFrom-Json
} catch {
  Write-Host "ERROR: could not check the latest RewindVI release: $($_.Exception.Message)"
  exit 1
}

if (-not $release -or ($release -isnot [pscustomobject]) -or -not $release.version -or -not $release.zip) {
  Write-Host 'ERROR: the release metadata is incomplete (version / zip missing).'
  exit 1
}
$latestText = ([string]$release.version).Trim()
$latestVer = ConvertTo-SemVer $latestText
if (-not $latestVer) {
  Write-Host "ERROR: the release metadata has an invalid version: `"$latestText`""
  exit 1
}

if ($latestVer -lt $localVer) {
  Write-Host "RewindVI $localDisplay is newer than the latest release ($latestText); nothing to do."
  exit 0
}
if ($latestVer -eq $localVer) {
  Write-Host "RewindVI $localDisplay is up to date."
  exit 0
}

$zipInfo = $release.zip
if (-not $zipInfo.sha256 -or -not $zipInfo.size) {
  Write-Host 'ERROR: the release metadata has no zip checksum or size.'
  exit 1
}
[int64]$zipSize = 0
if (-not [int64]::TryParse([string]$zipInfo.size, [ref]$zipSize) -or $zipSize -le 0 -or $zipSize -gt $MaxZipBytes) {
  Write-Host "ERROR: the release metadata has an invalid zip size: `"$($zipInfo.size)`""
  exit 1
}
$zipSha = ([string]$zipInfo.sha256).Trim().ToLowerInvariant()
if ($zipSha -notmatch '^[0-9a-f]{64}$') {
  Write-Host 'ERROR: the release metadata has an invalid zip SHA-256.'
  exit 1
}

$rawZipName = [string]$zipInfo.name
if (-not $rawZipName) { $rawZipName = "RewindVI-$latestText.zip" }
$zipName = [IO.Path]::GetFileName($rawZipName)
if (-not $zipName -or $zipName -eq '.' -or $zipName -eq '..' -or
    $zipName -ne $rawZipName -or
    $zipName.IndexOfAny([IO.Path]::GetInvalidFileNameChars()) -ge 0 -or
    -not $zipName.EndsWith('.zip', [StringComparison]::OrdinalIgnoreCase)) {
  Write-Host "ERROR: the release metadata has an unsafe zip filename: `"$rawZipName`""
  exit 1
}

$zipUrl = [string]$zipInfo.url
if (-not $zipUrl) {
  if (-not $repo) {
    Write-Host 'ERROR: the release metadata has no zip URL and the repository is unknown.'
    exit 1
  }
  $zipUrl = "https://github.com/$repo/releases/download/v$latestText/$zipName"
}
if (-not ($allowLocalOverride -and (Get-LocalPath $zipUrl))) {
  try {
    $null = Assert-SafeHttpsGitHubUri $zipUrl
  } catch {
    Write-Host "ERROR: the release metadata has an unsafe zip URL: $($_.Exception.Message)"
    exit 1
  }
}

if ($DryRun) {
  Write-Host "[dry-run] RewindVI ${localDisplay} -> $latestText would be downloaded ($zipName, $zipSize bytes) and installed into `"$mods`""
  exit 0
}

$tmp = Join-Path ([IO.Path]::GetTempPath()) ('RewindVI-update-' + [Guid]::NewGuid().ToString('N'))
$exitCode = 1
try {
  [IO.Directory]::CreateDirectory($tmp) | Out-Null
  $zipPath = Join-Path $tmp $zipName
  try {
    Save-UrlToFile $zipUrl $zipPath $allowLocalOverride $MaxZipBytes
    if ((Get-Item -LiteralPath $zipPath).Length -ne $zipSize) { throw 'downloaded zip has the wrong size' }
    if ((Get-Sha256 $zipPath) -ne $zipSha) { throw 'downloaded zip has the wrong SHA-256' }

    $pkg = Join-Path $tmp 'pkg'
    Expand-ZipSafe $zipPath $pkg $MaxZipExtractBytes $MaxZipEntries

    $newInstall = Join-Path $pkg 'install.bat'
    if (-not (Test-Path -LiteralPath $newInstall -PathType Leaf)) { throw 'the release zip has no install.bat' }
    $pkgVerFile = Join-Path $pkg 'VERSION'
    if (-not (Test-Path -LiteralPath $pkgVerFile -PathType Leaf)) { throw 'the release zip has no VERSION file' }
    $pkgVer = Read-TextTrimmed $pkgVerFile
    $pkgSemVer = ConvertTo-SemVer $pkgVer
    if (-not $pkgSemVer -or $pkgSemVer -ne $latestVer) {
      throw "the release zip contains version $pkgVer, expected $latestText"
    }
    Test-PackageManifest $pkg

    Invoke-InstallBat $newInstall $mods $true ([bool]$Yes) ([bool]$Verbose)
    if ($script:LastInstallRc -ne 0) { throw "install.bat from the new release failed (exit $($script:LastInstallRc))" }
    $exitCode = 0
  } catch {
    Write-Host "ERROR: update failed: $($_.Exception.Message)"
    $exitCode = 1
  }
} finally {
  if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
}
exit $exitCode
