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
                            RewindVI_INI.asi (if present), prune stale modules,
                            write RewindVI.version + path.txt, rollback on failure
    -Action Uninstall     : remove ONLY RewindVI files (preserves RewindVI.ini,
                            ViceHook.dll, ViceLuau.asi, scripts\, other mods)
    -Action ResolveMods   : resolve/detect/prompt mods folder
#>
param(
  [ValidateSet('ViceHook', 'RunInstall', 'RunUninstall', 'VerifyPayload', 'Install', 'Uninstall', 'ResolveMods')]
  [string]$Action = 'ViceHook',
  [string]$ModsFolder,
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
$RequiredViceHookNames = @('ViceHook.dll', 'ViceLuau.asi')
$UserAgent = 'RewindVI-installer'
$MaxJsonBytes = 1048576
$MaxViceHookZipBytes = 262144000
$MaxZipEntries = 500
$MaxZipExtractBytes = 314572800
$MaxRedirects = 5
$KnownGameProcessNames = @(
  'vodka', 'vodka-launcher', 'gta6', 'gtavi',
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

function Resolve-ModsFolderCandidate([string]$Given) {
  if (-not $Given) { return $null }
  $p = Trim-TrailingSlashSafe ($Given.Trim().Trim('"'))
  if (-not $p -or -not (Test-Path -LiteralPath $p -PathType Container)) { return $null }
  $item = Get-Item -LiteralPath $p
  $full = Trim-TrailingSlashSafe $item.FullName
  if ($item.Name -ieq 'mods') { return $full }
  if ((Test-Path -LiteralPath (Join-Path $full 'ViceHook.dll')) -or
      (Test-Path -LiteralPath (Join-Path $full 'ViceLuau.asi')) -or
      (Test-Path -LiteralPath (Join-Path $full 'ViceHook.log')) -or
      (Test-Path -LiteralPath (Join-Path $full 'RewindVI_INI.asi')) -or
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
        (Test-Path -LiteralPath (Join-Path $parentDir 'ViceLuau.asi'))) {
      return (Trim-TrailingSlashSafe (Get-Item -LiteralPath $parentDir).FullName)
    }
  }
  return $null
}

function Get-DetectedModsCandidates {
  $raw = @()
  if ($env:LARP_MODS_DIR) { $raw += $env:LARP_MODS_DIR }
  if ($env:LOCALAPPDATA) {
    $raw += (Join-Path $env:LOCALAPPDATA 'VODKA\mods')
    $raw += (Join-Path $env:LOCALAPPDATA 'larp\mods')
    $raw += (Join-Path $env:LOCALAPPDATA 'victory\mods')
  }
  if ($env:DARNER_HOME) { $raw += (Join-Path $env:DARNER_HOME 'mods') }
  if ($env:LOCALAPPDATA) { $raw += (Join-Path $env:LOCALAPPDATA 'darner\mods') }

  $seen = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
  $out = @()
  foreach ($c in $raw) {
    $r = Resolve-ModsFolderCandidate $c
    if ($r -and $seen.Add($r)) { $out += $r }
  }
  return $out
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

function Get-TargetFileIssue([string]$Path) {
  if (-not (Test-Path -LiteralPath $Path)) { return $null }
  $item = Get-Item -LiteralPath $Path -Force
  if ($item.PSIsContainer) { return "path is a directory, expected a file: `"$Path`"" }
  if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) {
    return "refusing to overwrite symlink/reparse point: `"$Path`""
  }
  if ($item.IsReadOnly) {
    return "file is read-only: `"$Path`""
  }
  $fs = $null
  try {
    $fs = [IO.File]::Open($Path, [IO.FileMode]::Open, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
  } catch [UnauthorizedAccessException] {
    return "permission denied accessing file: `"$Path`""
  } catch [IO.IOException] {
    return "file is locked by another process: `"$Path`""
  } finally {
    if ($null -ne $fs) { $fs.Dispose() }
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
    $issue = Get-TargetFileIssue $bt
    if ($issue) {
      if ($IsDryRun) {
        Write-Host "[dry-run] WARN: $issue"
      } else {
        throw $issue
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
  foreach ($rawLine in $lines) {
    $line = $rawLine
    if ($count -eq 0 -and $line.Length -gt 0 -and $line[0] -eq [char]0xFEFF) {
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
  if ($env:LOCALAPPDATA) {
    $stateFile = Join-Path $env:LOCALAPPDATA 'RewindVI\path.txt'
    if (Test-Path -LiteralPath $stateFile -PathType Leaf) {
      $saved = Read-TextTrimmed $stateFile
      $resolved = Resolve-ModsFolderCandidate $saved
      if ($resolved) { return $resolved }
    }
  }
  $cands = @(Get-DetectedModsCandidates)
  if ($Yes) {
    if ($cands.Count -eq 0) {
      Write-Host 'ERROR: no mods folder found'
      return $null
    }
    return $cands[0]
  }
  $default = if ($cands.Count -eq 1) { $cands[0] } else { '' }
  while ($true) {
    if ($default) {
      Write-Host -NoNewline "Mods folder [$default]: "
    } else {
      Write-Host -NoNewline 'Mods folder: '
    }
    $ans = Read-Host
    if ($null -eq $ans) { $ans = '' }
    $ans = $ans.Trim().Trim('"')
    if (-not $ans) { $ans = $default }
    if (-not $ans) {
      Write-Host 'ERROR: no path given'
      return $null
    }
    $resolved = Resolve-ModsFolderCandidate $ans
    if ($resolved) { return $resolved }
    Write-Host "ERROR: not a mods folder: `"$ans`""
  }
}

function Get-LatestBundle {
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
  foreach ($name in $RequiredViceHookNames) {
    $entry = @($bundle.files) | Where-Object { [IO.Path]::GetFileName([string]$_.to) -eq $name } | Select-Object -First 1
    if (-not $entry) { throw "vicehook-bundle.json does not list $name" }
    $es = ([string]$entry.sha256).Trim().ToLowerInvariant()
    if ($es -notmatch '^[0-9a-f]{64}$') {
      throw "vicehook-bundle.json has invalid sha256 for $name"
    }
  }
  return $bundle
}

function Invoke-ViceHookCore([string]$TargetMods) {
  if (-not $TargetMods -or -not (Test-Path -LiteralPath $TargetMods -PathType Container)) {
    Write-Host "ERROR: mods folder not found: `"$TargetMods`""
    return 1
  }
  $TargetMods = Trim-TrailingSlashSafe (Get-Item -LiteralPath $TargetMods).FullName

  foreach ($name in $RequiredViceHookNames) {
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

  $present = @($RequiredViceHookNames | Where-Object { Test-Path -LiteralPath (Join-Path $TargetMods $_) -PathType Leaf })

  try {
    $bundle = Get-LatestBundle
  } catch {
    if ($present.Count -eq $RequiredViceHookNames.Count) {
      # Offline (or GitHub is down): the files are there, carry on with them.
      if ($Detailed) { Write-Host "ViceHook check skipped (GitHub unreachable): $($_.Exception.Message)" }
      return 0
    }
    $missing = @($RequiredViceHookNames | Where-Object { $present -notcontains $_ }) -join ', '
    Write-Host "ERROR: RewindVI needs $missing in `"$TargetMods`" and ViceHook could not be downloaded: $($_.Exception.Message)"
    return 1
  }

  $files = @()
  foreach ($name in $RequiredViceHookNames) {
    $entry = @($bundle.files) | Where-Object { [IO.Path]::GetFileName([string]$_.to) -eq $name } | Select-Object -First 1
    $files += $entry
  }

  $missingFiles = @()
  $oldFiles = @()
  foreach ($f in $files) {
    $name = [IO.Path]::GetFileName([string]$f.to)
    $expectSha = ([string]$f.sha256).Trim().ToLowerInvariant()
    $local = Join-Path $TargetMods $name
    if (-not (Test-Path -LiteralPath $local -PathType Leaf)) {
      $missingFiles += $name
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
      $toInstall = @($RequiredViceHookNames)
    } else {
      $toInstall = $missingFiles
      if ($toInstall.Count -eq 0) {
        Write-Host 'Keeping the existing ViceHook files.'
        return 0
      }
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

function Test-PayloadValid([string]$ScriptDir, [hashtable]$Manifest) {
  if (-not $ScriptDir -or -not (Test-Path -LiteralPath $ScriptDir -PathType Container)) {
    Write-Host 'ERROR: package directory not found.'
    return 3
  }
  $payload = Join-Path $ScriptDir 'RewindVI'
  $payloadEntry = Join-Path $payload 'RewindVI.luau'
  $payloadLib = Join-Path $payload 'lib'
  $payloadAsi = Join-Path $payload 'RewindVI_INI.asi'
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
    Assert-NoReparseInside $ScriptDir $payloadAsi
  } catch {
    Write-Host "ERROR: $($_.Exception.Message)"
    return 5
  }
  if (-not (Test-Path -LiteralPath $payloadEntry -PathType Leaf)) {
    Write-Host "ERROR: `"$payloadEntry`" is missing - extract the whole zip first"
    return 3
  }
  $srcLibs = @(Get-ChildItem -LiteralPath $payloadLib -Filter 'rewindvi_*.luau' -File -ErrorAction SilentlyContinue | Sort-Object Name)
  if ($srcLibs.Count -eq 0) {
    Write-Host "ERROR: `"$payloadLib\rewindvi_*.luau`" is missing - extract the whole zip first"
    return 3
  }
  foreach ($lf in $srcLibs) {
    if ($lf.Attributes -band [IO.FileAttributes]::ReparsePoint) {
      Write-Host "ERROR: refusing symlink/reparse point in payload: `"$($lf.FullName)`""
      return 5
    }
  }
  $hasAsi = Test-Path -LiteralPath $payloadAsi -PathType Leaf
  if ($hasAsi) {
    if (-not (Test-PeHeader $payloadAsi)) {
      Write-Host "ERROR: `"$payloadAsi`" is not a valid Windows DLL/ASI (missing MZ header)."
      return 5
    }
  } elseif ($Manifest.ContainsKey('rewindvi\rewindvi_ini.asi')) {
    Write-Host 'ERROR: RewindVI_INI.asi is listed in SHA256SUMS.txt but missing from payload.'
    return 5
  }
  return 0
}

function Invoke-InstallCore([string]$ScriptDir, [string]$TargetMods, [hashtable]$Manifest) {
  $pvRc = Test-PayloadValid $ScriptDir $Manifest
  if ($pvRc -ne 0) { return $pvRc }
  if (-not $TargetMods -or -not (Test-Path -LiteralPath $TargetMods -PathType Container)) {
    Write-Host "ERROR: mods folder not found: `"$TargetMods`""
    return 1
  }
  $TargetMods = Trim-TrailingSlashSafe (Get-Item -LiteralPath $TargetMods).FullName
  $payload = Join-Path $ScriptDir 'RewindVI'
  $payloadEntry = Join-Path $payload 'RewindVI.luau'
  $payloadLib = Join-Path $payload 'lib'
  $payloadAsi = Join-Path $payload 'RewindVI_INI.asi'
  $verSrc = Join-Path $ScriptDir 'VERSION'
  $newVer = if (Test-Path -LiteralPath $verSrc -PathType Leaf) { Read-TextTrimmed $verSrc } else { 'unknown' }
  if (-not $newVer) { $newVer = 'unknown' }
  $srcLibs = @(Get-ChildItem -LiteralPath $payloadLib -Filter 'rewindvi_*.luau' -File -ErrorAction SilentlyContinue | Sort-Object Name)
  $hasAsi = Test-Path -LiteralPath $payloadAsi -PathType Leaf
  if (-not $hasAsi) {
    Write-Host 'WARN: RewindVI_INI.asi not found in payload; INI persistence bridge will not be installed (fallback JSON storage).'
  }

  $dstScripts = Join-Path $TargetMods 'scripts'
  $dstLib = Join-Path $dstScripts 'lib'
  $dstEntry = Join-Path $dstScripts 'RewindVI.luau'
  $dstAsi = Join-Path $TargetMods 'RewindVI_INI.asi'
  $dstVer = Join-Path $TargetMods 'RewindVI.version'
  $oldVer = if (Test-Path -LiteralPath $dstVer -PathType Leaf) { Read-TextTrimmed $dstVer } else { '' }

  try {
    Assert-NoReparseInside $TargetMods $dstScripts
    Assert-NoReparseInside $TargetMods $dstLib
    Assert-NoReparseInside $TargetMods $dstEntry
    Assert-NoReparseInside $TargetMods $dstAsi
    Assert-NoReparseInside $TargetMods $dstVer
  } catch {
    Write-Host "ERROR: $($_.Exception.Message)"
    return 4
  }

  $needAsiWrite = $false
  if ($hasAsi) {
    $needAsiWrite = $true
    if (Test-Path -LiteralPath $dstAsi -PathType Leaf) {
      try {
        if ((Get-Sha256 $dstAsi) -eq (Get-Sha256 $payloadAsi)) {
          $needAsiWrite = $false
        }
      } catch {
        # Locked/unreadable target: keep $needAsiWrite = $true so Assert-TargetsWritable reports exit 8 cleanly.
        $needAsiWrite = $true
      }
    }
  }
  $binaryChecks = @()
  if ($needAsiWrite -and (Test-Path -LiteralPath $dstAsi)) { $binaryChecks += $dstAsi }
  try {
    Assert-TargetsWritable $TargetMods $binaryChecks ([bool]$DryRun) $needAsiWrite
  } catch {
    Write-Host "ERROR: $($_.Exception.Message)"
    return 8
  }

  $srcLibNames = @($srcLibs | ForEach-Object { $_.Name })
  $existingDstLibs = @()
  if (Test-Path -LiteralPath $dstLib -PathType Container) {
    $existingDstLibs = @(Get-ChildItem -LiteralPath $dstLib -Filter 'rewindvi_*.luau' -Force -ErrorAction SilentlyContinue)
  }
  $staleLibs = @($existingDstLibs | Where-Object { -not $_.PSIsContainer -and ($srcLibNames -notcontains $_.Name) })

  if (-not $DryRun) {
    $scriptChecks = @($dstEntry, $dstVer)
    foreach ($lf in $srcLibs) { $scriptChecks += (Join-Path $dstLib $lf.Name) }
    foreach ($sl in $staleLibs) { $scriptChecks += $sl.FullName }
    try {
      foreach ($sc in $scriptChecks) {
        if (Test-Path -LiteralPath $sc) {
          $it = Get-Item -LiteralPath $sc -Force
          if ($it.PSIsContainer) { throw "Path is a directory, expected a file: `"$sc`"" }
          if ($it.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "Refusing to overwrite symlink/reparse point: `"$sc`"" }
          if ($it.IsReadOnly) { throw "File is read-only: `"$sc`"" }
        }
      }
    } catch {
      Write-Host "ERROR: $($_.Exception.Message)"
      return 4
    }
  }

  $ops = @()
  foreach ($lf in $srcLibs) {
    $ops += @{ Src = $lf.FullName; Dst = (Join-Path $dstLib $lf.Name); Rel = ('scripts\lib\' + $lf.Name); Kind = 'copy' }
  }
  $ops += @{ Src = $payloadEntry; Dst = $dstEntry; Rel = 'scripts\RewindVI.luau'; Kind = 'copy' }
  if ($hasAsi) {
    if ($needAsiWrite) {
      $ops += @{ Src = $payloadAsi; Dst = $dstAsi; Rel = 'RewindVI_INI.asi'; Kind = 'copy' }
    } elseif ($Detailed) {
      Write-Host 'RewindVI_INI.asi is already current.'
    }
  }
  foreach ($sl in $staleLibs) {
    $ops += @{ Src = $null; Dst = $sl.FullName; Rel = ('scripts\lib\' + $sl.Name); Kind = 'delete' }
  }

  $backupDir = New-UniqueBackupDir $TargetMods
  $backupItems = @()
  if (Test-Path -LiteralPath $dstEntry -PathType Leaf) { $backupItems += @{ Dst = $dstEntry; Rel = 'scripts\RewindVI.luau' } }
  foreach ($el in $existingDstLibs) {
    if (-not $el.PSIsContainer) { $backupItems += @{ Dst = $el.FullName; Rel = ('scripts\lib\' + $el.Name) } }
  }
  if ($needAsiWrite -and (Test-Path -LiteralPath $dstAsi -PathType Leaf)) {
    $backupItems += @{ Dst = $dstAsi; Rel = 'RewindVI_INI.asi' }
  }
  if (Test-Path -LiteralPath $dstVer -PathType Leaf) { $backupItems += @{ Dst = $dstVer; Rel = 'RewindVI.version' } }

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

  if ($oldVer -and -not $oldVer.Equals($newVer, [StringComparison]::OrdinalIgnoreCase)) {
    Write-Host "VERSION $oldVer -> $newVer"
  } else {
    Write-Host 'OK'
  }
  return 0
}

function Invoke-UninstallCore([string]$TargetMods) {
  if (-not $TargetMods -or -not (Test-Path -LiteralPath $TargetMods -PathType Container)) {
    Write-Host "ERROR: mods folder not found: `"$TargetMods`""
    return 1
  }
  $TargetMods = Trim-TrailingSlashSafe (Get-Item -LiteralPath $TargetMods).FullName
  $dstScripts = Join-Path $TargetMods 'scripts'
  $dstLib = Join-Path $dstScripts 'lib'
  $dstEntry = Join-Path $dstScripts 'RewindVI.luau'
  $dstAsi = Join-Path $TargetMods 'RewindVI_INI.asi'
  $dstVer = Join-Path $TargetMods 'RewindVI.version'

  try {
    Assert-NoReparseInside $TargetMods $dstScripts
    Assert-NoReparseInside $TargetMods $dstLib
    Assert-NoReparseInside $TargetMods $dstEntry
    Assert-NoReparseInside $TargetMods $dstAsi
    Assert-NoReparseInside $TargetMods $dstVer
  } catch {
    Write-Host "ERROR: $($_.Exception.Message)"
    return 4
  }

  $asiExists = Test-Path -LiteralPath $dstAsi -PathType Leaf
  if ($asiExists) {
    try {
      Assert-TargetsWritable $TargetMods @($dstAsi) ([bool]$DryRun) $true
    } catch {
      Write-Host "ERROR: $($_.Exception.Message)"
      return 8
    }
  }

  $toRemove = @()
  if (Test-Path -LiteralPath $dstEntry -PathType Leaf) { $toRemove += $dstEntry }
  if (Test-Path -LiteralPath $dstLib -PathType Container) {
    Get-ChildItem -LiteralPath $dstLib -Filter 'rewindvi_*.luau' -File -Force -ErrorAction SilentlyContinue | ForEach-Object {
      if (-not ($_.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        $toRemove += $_.FullName
      }
    }
  }
  if ($asiExists) { $toRemove += $dstAsi }
  if (Test-Path -LiteralPath $dstVer -PathType Leaf) { $toRemove += $dstVer }

  $hadError = $false
  foreach ($f in $toRemove) {
    if ($DryRun) {
      Write-Host "[dry-run] delete `"$f`""
      continue
    }
    try {
      Remove-Item -LiteralPath $f -Force
      if ($Detailed) { Write-Host "Removed `"$f`"" }
    } catch {
      $hadError = $true
      Write-Host "ERROR: could not delete `"$f`": $($_.Exception.Message)"
    }
  }

  # Only clear remembered path.txt when it points to THIS mods folder.
  if ($env:LOCALAPPDATA) {
    $stateFile = Join-Path $env:LOCALAPPDATA 'RewindVI\path.txt'
    if (Test-Path -LiteralPath $stateFile -PathType Leaf) {
      $saved = Trim-TrailingSlashSafe (Read-TextTrimmed $stateFile)
      if ($saved -and $saved.Equals($TargetMods, [StringComparison]::OrdinalIgnoreCase)) {
        if ($DryRun) {
          Write-Host "[dry-run] delete `"$stateFile`""
        } else {
          Remove-Item -LiteralPath $stateFile -Force -ErrorAction SilentlyContinue
        }
      }
    }
  }

  if ($hadError) { return 4 }
  if ($DryRun) {
    Write-Host 'Dry run complete.'
  } else {
    Write-Host 'OK'
  }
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
    if (-not $sd -or -not (Test-Path -LiteralPath $sd -PathType Container)) {
      Write-Host 'ERROR: package directory not found.'
      exit 3
    }
    $targetMods = Resolve-TargetModsInternal $ModsFolder
    if (-not $targetMods) { exit 1 }

    $manifest = @{}
    try {
      $manifest = Get-VerifiedManifestMap $sd
    } catch {
      Write-Host "ERROR: $($_.Exception.Message)"
      exit 5
    }

    # Validate payload structure, VERSION format, and PE header BEFORE touching ViceHook.
    $pvRc = Test-PayloadValid $sd $manifest
    if ($pvRc -ne 0) { exit $pvRc }

    $vhRc = Invoke-ViceHookCore $targetMods
    if ($vhRc -ne 0) {
      if ($vhRc -eq 8) { exit 8 }
      exit 6
    }

    $instRc = Invoke-InstallCore $sd $targetMods $manifest
    exit $instRc
  }
  'RunUninstall' {
    $targetMods = Resolve-TargetModsInternal $ModsFolder
    if (-not $targetMods) { exit 1 }
    $unRc = Invoke-UninstallCore $targetMods
    exit $unRc
  }
  'Install' {
    $sd = $env:REWINDVI_SCRIPT_DIR
    if (-not $sd -or -not (Test-Path -LiteralPath $sd -PathType Container)) {
      Write-Host 'ERROR: package directory not found.'
      exit 3
    }
    $targetMods = if ($ModsFolder) { $ModsFolder } else { $env:REWINDVI_MODS_FOLDER }
    $manifest = @{}
    try {
      $manifest = Get-VerifiedManifestMap $sd
    } catch {
      Write-Host "ERROR: $($_.Exception.Message)"
      exit 5
    }
    exit (Invoke-InstallCore $sd $targetMods $manifest)
  }
  'Uninstall' {
    $targetMods = if ($ModsFolder) { $ModsFolder } else { $env:REWINDVI_MODS_FOLDER }
    exit (Invoke-UninstallCore $targetMods)
  }
  default {
    $targetMods = if ($ModsFolder) { $ModsFolder } else { $env:REWINDVI_MODS_FOLDER }
    exit (Invoke-ViceHookCore $targetMods)
  }
}
