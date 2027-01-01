<#
.SYNOPSIS
  Updates RewindVI to the latest GitHub release.

.DESCRIPTION
  Compares the installed version (<mods>\RewindVI.version) with the latest
  RewindVI release (rewindvi-release.json on the GitHub release), downloads
  the newer package, verifies schema, size, SHA-256, safe archive layout,
  strict single-binary payload (1 RewindVI.asi, 0 extra .asi/.dll),
  SHA256SUMS.txt and VERSION, and atomically installs it into the same mods
  folder (backing up and removing active legacy RewindVI_INI.asi /
  RewindVI_Rewind.asi without touching configs, backups, *.disabled, *.bak,
  or running updater scripts).

  When RewindVI files are not installed at all, asks whether to run the
  install.bat that sits next to this script.

  REWINDVI_RELEASE_URL overrides the release metadata URL (https:// for remote
  feeds; local path or file:/// URI is accepted ONLY when this override is set
  explicitly for offline/smoke tests). REWINDVI_REPO overrides the owner/repo
  slug; otherwise REPO.txt written into the release zip is used.

  Exit code 0: up to date, installed/updated, dry-run, help, or user declined.
  Exit code 1: error (network, schema, bad release data, checksum mismatch, zip slip, ...).
  Exit code 4: target path error (reparse/dir/read-only) or rolled-back deploy failure.
  Exit code 8: game/launcher running or binary/legacy file locked.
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
$MaxSupportedSchema = 1
$MaxJsonBytes = 1048576
$MaxZipBytes = 104857600
$MaxZipEntries = 500
$MaxZipExtractBytes = 104857600
$MaxBinaryBytes = 67108864
$MaxLuauBytes = 262144
$MaxRedirects = 5
$RewindViBinaryName = 'RewindVI.asi'
$LegacyRewindViAsiNames = @('RewindVI_INI.asi', 'RewindVI_Rewind.asi')
$RequiredViceHookBaseNames = @('ViceHook.dll', 'ViceLuau.asi')
$ViceMenuAsiName = 'ViceMenu.asi'
$SharedDepNames = @('ViceHook.dll', 'ViceLuau.asi', 'ViceMenu.asi')
$KnownGameProcessNames = @(
  'vodka', 'vodka-launcher', 'tequila', 'tequila-native',
  'gta6', 'gtavi', 'gta6_pc', 'gtavi_pc',
  'playgtavi', 'playgta6', 'larp', 'victory', 'darner'
)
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
  $map = @{}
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
    $key = $relClean.ToLowerInvariant()
    if ($map.ContainsKey($key)) {
      throw "duplicate entry in SHA256SUMS.txt: `"$relRaw`""
    }
    Assert-NoReparseInside $rootFull $full
    if (-not (Test-Path -LiteralPath $full -PathType Leaf)) {
      throw "listed in SHA256SUMS.txt but missing: `"$relRaw`""
    }
    if ((Get-Sha256 $full) -ne $expect) {
      throw "checksum mismatch inside release zip: `"$relRaw`""
    }
    $map[$key] = $expect
    $count++
  }
  if ($count -eq 0) { throw 'SHA256SUMS.txt in release zip has no entries' }
  return $map
}

function Get-StrictInt64($Value) {
  if ($null -eq $Value) { return $null }
  if ($Value -is [bool]) { return $null }
  if ($Value -is [byte] -or $Value -is [sbyte] -or
      $Value -is [int16] -or $Value -is [uint16] -or
      $Value -is [int32] -or $Value -is [uint32] -or
      $Value -is [int64] -or $Value -is [uint64]) {
    try { return [int64]$Value } catch { return $null }
  }
  return $null
}

function ConvertTo-SemVer([string]$Text) {
  if (-not $Text) { return $null }
  $t = $Text.Trim()
  if ($t -match '^[vV]') { $t = $t.Substring(1) }
  $m = [regex]::Match($t, '^(\d+)\.(\d+)\.(\d+)(?:-([0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*))?(?:\+[0-9A-Za-z.-]+)?$')
  if (-not $m.Success) { return $null }
  [int]$maj = 0; [int]$min = 0; [int]$pat = 0
  if (-not [int]::TryParse($m.Groups[1].Value, [ref]$maj)) { return $null }
  if (-not [int]::TryParse($m.Groups[2].Value, [ref]$min)) { return $null }
  if (-not [int]::TryParse($m.Groups[3].Value, [ref]$pat)) { return $null }
  $pre = if ($m.Groups[4].Success) { $m.Groups[4].Value } else { '' }
  $preParts = if ($pre) { @($pre.Split('.')) } else { @() }
  return [pscustomobject]@{
    Major    = $maj
    Minor    = $min
    Patch    = $pat
    Pre      = $pre
    PreParts = $preParts
    Raw      = $t
  }
}

function Compare-SemVer($A, $B) {
  if ($A.Major -ne $B.Major) { return [Math]::Sign($A.Major - $B.Major) }
  if ($A.Minor -ne $B.Minor) { return [Math]::Sign($A.Minor - $B.Minor) }
  if ($A.Patch -ne $B.Patch) { return [Math]::Sign($A.Patch - $B.Patch) }
  $aHas = ($A.PreParts.Count -gt 0)
  $bHas = ($B.PreParts.Count -gt 0)
  if (-not $aHas -and -not $bHas) { return 0 }
  if (-not $aHas -and $bHas) { return 1 }
  if ($aHas -and -not $bHas) { return -1 }
  $n = [Math]::Min($A.PreParts.Count, $B.PreParts.Count)
  for ($i = 0; $i -lt $n; $i++) {
    $pa = $A.PreParts[$i]
    $pb = $B.PreParts[$i]
    if ($pa -ceq $pb) { continue }
    $aNum = ($pa -match '^\d+$')
    $bNum = ($pb -match '^\d+$')
    if ($aNum -and $bNum) {
      $sa = $pa.TrimStart('0'); if (-not $sa) { $sa = '0' }
      $sb = $pb.TrimStart('0'); if (-not $sb) { $sb = '0' }
      if ($sa.Length -ne $sb.Length) { return [Math]::Sign($sa.Length - $sb.Length) }
      $cmp = [string]::CompareOrdinal($sa, $sb)
      if ($cmp -ne 0) { return [Math]::Sign($cmp) }
    } elseif ($aNum -and -not $bNum) {
      return -1
    } elseif (-not $aNum -and $bNum) {
      return 1
    } else {
      $cmp = [string]::CompareOrdinal($pa, $pb)
      if ($cmp -ne 0) { return [Math]::Sign($cmp) }
    }
  }
  return [Math]::Sign($A.PreParts.Count - $B.PreParts.Count)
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

function Resolve-ModsFolder([string]$Given) {
  if ($Given) {
    $p = Trim-TrailingSlashSafe ($Given.Trim().Trim('"'))
    if (-not $p -or -not (Test-Path -LiteralPath $p -PathType Container)) { return $null }
    $item = Get-Item -LiteralPath $p -Force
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
    $child = Join-Path $full 'mods'
    if (Test-Path -LiteralPath $child -PathType Container) {
      return (Trim-TrailingSlashSafe (Get-Item -LiteralPath $child -Force).FullName)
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
        return (Trim-TrailingSlashSafe (Get-Item -LiteralPath $parentDir -Force).FullName)
      }
    }
    return $null
  }

  # Remembered by install.bat / update.ps1: %LOCALAPPDATA%\RewindVI\path.txt
  if ($env:LOCALAPPDATA) {
    $stateFile = Join-Path $env:LOCALAPPDATA 'RewindVI\path.txt'
    if ((Test-Path -LiteralPath $stateFile -PathType Leaf) -and -not (Test-ReparsePoint $stateFile)) {
      $saved = Trim-TrailingSlashSafe (Read-TextTrimmed $stateFile)
      if ($saved -and (Test-Path -LiteralPath $saved -PathType Container) -and -not (Test-ReparsePoint $saved)) {
        $resolvedSaved = Resolve-ModsFolder $saved
        if ($resolvedSaved) { return $resolvedSaved }
      }
    }
  }

  $cands = @()
  $cands += @(Get-TequilaModsCandidates)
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
        (Test-Path -LiteralPath (Join-Path $r $RewindViBinaryName)) -or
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
  if (Test-Path -LiteralPath (Join-Path $Mods $RewindViBinaryName) -PathType Leaf) { return $true }
  if (Test-Path -LiteralPath (Join-Path $Mods 'RewindVI_INI.asi') -PathType Leaf) { return $true }
  if (Test-Path -LiteralPath (Join-Path $Mods 'RewindVI_Rewind.asi') -PathType Leaf) { return $true }
  return $false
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

function Resolve-PayloadSpec($ReleaseObj) {
  $binaryRel = 'RewindVI/RewindVI.asi'
  $entryRel = 'RewindVI/RewindVI.luau'
  $libDirRel = 'RewindVI/lib'
  $legacySet = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
  $legacyList = New-Object 'System.Collections.Generic.List[string]'
  foreach ($floorName in $LegacyRewindViAsiNames) {
    if ($legacySet.Add($floorName)) { $legacyList.Add($floorName) }
  }

  $payloadProp = $ReleaseObj.PSObject.Properties['payload']
  if ($null -ne $payloadProp -and $null -ne $payloadProp.Value) {
    $p = $payloadProp.Value
    if ($p -isnot [pscustomobject]) {
      throw 'the release metadata payload field must be a JSON object.'
    }

    $binProp = $p.PSObject.Properties['binary']
    if ($null -ne $binProp -and $null -ne $binProp.Value) {
      if ($binProp.Value -isnot [string]) {
        throw 'the release metadata payload.binary field must be a string.'
      }
      $rawBin = $binProp.Value.Trim()
      if ($rawBin -notmatch '^(?i)RewindVI/RewindVI[A-Za-z0-9._-]*\.asi$' -or $rawBin.Contains('..')) {
        throw "the release metadata has an unsafe payload.binary path: `"$rawBin`""
      }
      $binLeaf = $rawBin.Substring($rawBin.LastIndexOf('/') + 1)
      if (($SharedDepNames -contains $binLeaf) -or $binLeaf -ieq 'RewindVI.ini' -or $binLeaf -ieq 'RewindVI.version') {
        throw "the release metadata payload.binary targets a reserved filename: `"$binLeaf`""
      }
      $binaryRel = $rawBin
    }

    $entryProp = $p.PSObject.Properties['entry']
    if ($null -ne $entryProp -and $null -ne $entryProp.Value) {
      if ($entryProp.Value -isnot [string]) {
        throw 'the release metadata payload.entry field must be a string.'
      }
      $rawEntry = $entryProp.Value.Trim()
      if ($rawEntry -notmatch '^(?i)RewindVI/[A-Za-z0-9._-]+\.luau$' -or $rawEntry.Contains('..')) {
        throw "the release metadata has an unsafe payload.entry path: `"$rawEntry`""
      }
      $entryRel = $rawEntry
    }

    $libProp = $p.PSObject.Properties['lib_dir']
    if ($null -ne $libProp -and $null -ne $libProp.Value) {
      if ($libProp.Value -isnot [string]) {
        throw 'the release metadata payload.lib_dir field must be a string.'
      }
      $rawLib = $libProp.Value.Trim().TrimEnd('/')
      if ($rawLib -notmatch '^(?i)RewindVI/[A-Za-z0-9._-]+(/[A-Za-z0-9._-]+)*$' -or $rawLib.Contains('..')) {
        throw "the release metadata has an unsafe payload.lib_dir path: `"$rawLib`""
      }
      $libDirRel = $rawLib
    }

    $legProp = $p.PSObject.Properties['legacy_remove']
    if ($null -ne $legProp -and $null -ne $legProp.Value) {
      $legVal = $legProp.Value
      if (-not ($legVal -is [array]) -and -not ($legVal -is [System.Collections.IList])) {
        throw 'the release metadata payload.legacy_remove field must be an array.'
      }
      foreach ($item in $legVal) {
        if ($item -isnot [string]) {
          throw 'payload.legacy_remove entries must be strings.'
        }
        $name = $item.Trim()
        if (-not $name -or
            $name.IndexOf([char]0) -ge 0 -or
            $name.Contains('/') -or $name.Contains('\') -or $name.Contains(':') -or
            $name.Contains('..') -or
            $name.IndexOfAny([IO.Path]::GetInvalidFileNameChars()) -ge 0 -or
            $name -notmatch '^(?i)rewindvi[_-].+\.(asi|dll)$') {
          throw "the release metadata has an unsafe payload.legacy_remove filename: `"$name`""
        }
        if (($SharedDepNames -contains $name) -or
            $name -ieq 'RewindVI.ini' -or
            $name -ieq 'RewindVI.version' -or
            $name -ieq 'ViceHook.ini' -or
            $name -ieq 'ViceMenu.ini') {
          throw "payload.legacy_remove cannot target protected file: `"$name`""
        }
        if ($legacySet.Add($name)) { $legacyList.Add($name) }
      }
    }
  }

  $binaryName = $binaryRel.Substring($binaryRel.LastIndexOf('/') + 1)
  $entryName = $entryRel.Substring($entryRel.LastIndexOf('/') + 1)
  $filteredLegacy = @($legacyList | Where-Object { -not $_.Equals($binaryName, [StringComparison]::OrdinalIgnoreCase) })
  return [pscustomobject]@{
    BinaryRel    = $binaryRel
    BinaryName   = $binaryName
    EntryRel     = $entryRel
    EntryName    = $entryName
    LibDirRel    = $libDirRel
    LegacyRemove = $filteredLegacy
  }
}

function Get-RunningGameReason([string]$TargetMods) {
  $modsFull = Trim-TrailingSlashSafe ([IO.Path]::GetFullPath($TargetMods))
  $parentFull = Split-Path -Parent $modsFull
  $modsPrefix = if ($modsFull.EndsWith('\')) { $modsFull } else { $modsFull + '\' }
  $parentPrefix = if ($parentFull) {
    $pf = Trim-TrailingSlashSafe $parentFull
    if ($pf.EndsWith('\')) { $pf } else { $pf + '\' }
  } else { '' }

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

function Get-TargetFileIssue([string]$Path, [bool]$CheckLock) {
  if (-not (Test-Path -LiteralPath $Path)) { return $null }
  $item = Get-Item -LiteralPath $Path -Force
  if ($item.PSIsContainer) {
    return [pscustomobject]@{ Code = 4; Message = "path is a directory, expected a file: `"$Path`"" }
  }
  if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) {
    return [pscustomobject]@{ Code = 4; Message = "refusing to modify symlink/reparse point: `"$Path`"" }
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
      return [pscustomobject]@{ Code = 8; Message = "file is locked by another process (close GTA6/launcher first): `"$Path`"" }
    } finally {
      if ($null -ne $fs) { $fs.Dispose() }
    }
  }
  return $null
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

function Invoke-SelfContainedUpdate(
  [string]$PkgDir,
  [string]$ModsDir,
  [hashtable]$ManifestMap,
  $Spec,
  [string]$LocalDisplay,
  [string]$PkgVer,
  [bool]$AllowLocalOverride,
  [bool]$PassYes,
  [bool]$PassVerbose
) {
  $pkgRootFull = [IO.Path]::GetFullPath($PkgDir).TrimEnd('\')
  $pkgPrefix = $pkgRootFull + '\'
  $payloadRoot = Join-Path $PkgDir 'RewindVI'
  $binRelWin = $Spec.BinaryRel.Replace('/', '\')
  $entryRelWin = $Spec.EntryRel.Replace('/', '\')
  $libDirRelWin = $Spec.LibDirRel.Replace('/', '\')
  $srcBin = Join-Path $PkgDir $binRelWin
  $srcEntry = Join-Path $PkgDir $entryRelWin
  $srcLibDir = Join-Path $PkgDir $libDirRelWin

  if (-not (Test-Path -LiteralPath $payloadRoot -PathType Container)) {
    throw 'the release zip has no RewindVI\ folder'
  }
  Assert-NoReparseInside $PkgDir $payloadRoot
  Assert-NoReparseInside $PkgDir $srcBin
  Assert-NoReparseInside $PkgDir $srcEntry
  Assert-NoReparseInside $PkgDir $srcLibDir

  # Enforce strictly 1 native .asi binary and 0 .dll / extra .asi under RewindVI\.
  $asiFound = New-Object 'System.Collections.Generic.List[string]'
  $dllFound = New-Object 'System.Collections.Generic.List[string]'
  Get-ChildItem -LiteralPath $payloadRoot -Force -Recurse | ForEach-Object {
    if ($_.Attributes -band [IO.FileAttributes]::ReparsePoint) {
      throw "release payload contains symlink/reparse point: `"$($_.FullName)`""
    }
    if (-not $_.PSIsContainer) {
      $ext = $_.Extension.ToLowerInvariant()
      if ($ext -eq '.dll') {
        $dllFound.Add($_.FullName.Substring($pkgPrefix.Length))
      } elseif ($ext -eq '.asi') {
        $asiFound.Add($_.FullName.Substring($pkgPrefix.Length))
      }
    }
  }
  if ($dllFound.Count -gt 0) {
    throw "release payload must contain 0 .dll files under RewindVI\, found: $($dllFound -join ', ')"
  }
  if ($asiFound.Count -ne 1) {
    throw "release payload must contain strictly 1 .asi binary under RewindVI\, found $($asiFound.Count): $($asiFound -join ', ')"
  }
  if (-not $asiFound[0].Equals($binRelWin, [StringComparison]::OrdinalIgnoreCase)) {
    throw "release payload binary `"$($asiFound[0])`" does not match manifest payload.binary `"$binRelWin`""
  }
  $binKey = $binRelWin.ToLowerInvariant()
  if (-not $ManifestMap.ContainsKey($binKey)) {
    throw "native binary `"$binRelWin`" is not listed in SHA256SUMS.txt"
  }
  $binItem = Get-Item -LiteralPath $srcBin -Force
  if ($binItem.Length -lt 64 -or $binItem.Length -gt $MaxBinaryBytes) {
    throw "native binary `"$binRelWin`" has invalid size ($($binItem.Length) bytes)"
  }
  if (-not (Test-PeHeader $srcBin)) {
    throw "native binary `"$binRelWin`" is not a valid Windows PE binary (missing MZ header)"
  }

  # Dynamically discover RewindVI\*.luau + RewindVI\lib\rewindvi_*.luau (no hardcoded module names).
  if (-not (Test-Path -LiteralPath $srcEntry -PathType Leaf)) {
    throw "release payload is missing entry script `"$entryRelWin`""
  }
  $entryKey = $entryRelWin.ToLowerInvariant()
  if (-not $ManifestMap.ContainsKey($entryKey)) {
    throw "entry script `"$entryRelWin`" is not listed in SHA256SUMS.txt"
  }
  Test-LuauFileValid $srcEntry $MaxLuauBytes

  $srcRootScripts = @(Get-ChildItem -LiteralPath $payloadRoot -Filter '*.luau' -File -Force | Sort-Object Name)
  $extraRootScripts = @()
  foreach ($rs in $srcRootScripts) {
    $rsRel = $rs.FullName.Substring($pkgPrefix.Length)
    if (-not $ManifestMap.ContainsKey($rsRel.ToLowerInvariant())) {
      throw "root Luau script `"$rsRel`" is not listed in SHA256SUMS.txt"
    }
    Test-LuauFileValid $rs.FullName $MaxLuauBytes
    if (-not $rs.Name.Equals($Spec.EntryName, [StringComparison]::OrdinalIgnoreCase)) {
      $extraRootScripts += $rs
    }
  }

  if (-not (Test-Path -LiteralPath $srcLibDir -PathType Container)) {
    throw "release payload is missing lib directory `"$libDirRelWin`""
  }
  $srcLibs = @(Get-ChildItem -LiteralPath $srcLibDir -Filter 'rewindvi_*.luau' -File -Force | Sort-Object Name)
  if ($srcLibs.Count -eq 0) {
    throw "release payload has no rewindvi_*.luau modules in `"$libDirRelWin`""
  }
  foreach ($lf in $srcLibs) {
    $lfRel = $lf.FullName.Substring($pkgPrefix.Length)
    if (-not $ManifestMap.ContainsKey($lfRel.ToLowerInvariant())) {
      throw "lib module `"$lfRel`" is not listed in SHA256SUMS.txt"
    }
    Test-LuauFileValid $lf.FullName $MaxLuauBytes
  }

  # Read existing ui_mode without modifying scripts\RewindVI.ini.
  $dstScripts = Join-Path $ModsDir 'scripts'
  $dstLib = Join-Path $dstScripts 'lib'
  $dstEntry = Join-Path $dstScripts $Spec.EntryName
  $dstIni = Join-Path $dstScripts 'RewindVI.ini'
  $dstVer = Join-Path $ModsDir 'RewindVI.version'
  $dstBin = Join-Path $ModsDir $Spec.BinaryName
  $backupRoot = Join-Path $ModsDir 'RewindVI-backup'
  $existingUiMode = Get-IniUiMode $dstIni
  $uiMode = if ($existingUiMode) { $existingUiMode } else { 'vicemenu' }

  # Check shared ViceHook files; invoke packaged vicehook.ps1 only when missing or online update needed.
  $reqVhNames = if ($uiMode -eq 'native') { @($RequiredViceHookBaseNames) } else { @($RequiredViceHookBaseNames + $ViceMenuAsiName) }
  $missingVh = @($reqVhNames | Where-Object { -not (Test-Path -LiteralPath (Join-Path $ModsDir $_) -PathType Leaf) })
  $pkgVhScript = Join-Path $PkgDir 'vicehook.ps1'
  $needVhCheck = ($missingVh.Count -gt 0) -or ((-not $AllowLocalOverride) -and ($uiMode -ne 'native'))
  if ($needVhCheck -and (Test-Path -LiteralPath $pkgVhScript -PathType Leaf) -and -not (Test-ReparsePoint $pkgVhScript)) {
    $psExe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    if (-not (Test-Path -LiteralPath $psExe -PathType Leaf)) {
      $psCmd = Get-Command powershell.exe -ErrorAction SilentlyContinue
      $psExe = if ($psCmd) { $psCmd.Source } else { 'powershell.exe' }
    }
    $vhArgs = @(
      '-NoProfile', '-ExecutionPolicy', 'Bypass',
      '-File', $pkgVhScript,
      '-Action', 'ViceHook',
      '-ModsFolder', $ModsDir,
      '-UiMode', $uiMode
    )
    if ($PassYes) { $vhArgs += '-Yes' }
    if ($PassVerbose) { $vhArgs += '-Detailed' }
    & $psExe @vhArgs
    $vhRc = $LASTEXITCODE
    if ($vhRc -eq 8) {
      Write-Host 'ERROR: ViceHook files are locked or the game is running.'
      return 8
    }
    if ($vhRc -ne 0) {
      throw "ViceHook runtime check failed (exit $vhRc)"
    }
  }

  # Self-update safeguard: never overwrite the running update.bat / update.ps1.
  $newerHelpers = @()
  foreach ($helperName in @('update.bat', 'update.ps1')) {
    $pkgHelper = Join-Path $PkgDir $helperName
    $curHelper = Join-Path $scriptDir $helperName
    if ((Test-Path -LiteralPath $pkgHelper -PathType Leaf) -and -not (Test-ReparsePoint $pkgHelper)) {
      $curExists = (Test-Path -LiteralPath $curHelper -PathType Leaf) -and -not (Test-ReparsePoint $curHelper)
      if (-not $curExists -or (Get-Sha256 $pkgHelper) -ne (Get-Sha256 $curHelper)) {
        $newerHelpers += $helperName
      }
    }
  }

  # Report (never touch) disabled legacy files.
  Get-ChildItem -LiteralPath $ModsDir -File -Force -ErrorAction SilentlyContinue | Sort-Object Name | ForEach-Object {
    if ($_.Name -match '^(?i)rewindvi[_-].+\.(asi|dll)\.disabled$') {
      Write-Host "INFO: Left disabled legacy file untouched: $($_.Name)"
    }
  }

  # Verify no reparse traversal inside mods\ for any destination path.
  try {
    Assert-NoReparseInside $ModsDir $dstScripts
    Assert-NoReparseInside $ModsDir $dstLib
    Assert-NoReparseInside $ModsDir $dstEntry
    Assert-NoReparseInside $ModsDir $dstVer
    Assert-NoReparseInside $ModsDir $dstBin
    Assert-NoReparseInside $ModsDir $backupRoot
    foreach ($rs in $extraRootScripts) { Assert-NoReparseInside $ModsDir (Join-Path $dstScripts $rs.Name) }
    foreach ($lf in $srcLibs) { Assert-NoReparseInside $ModsDir (Join-Path $dstLib $lf.Name) }
    foreach ($legName in $Spec.LegacyRemove) { Assert-NoReparseInside $ModsDir (Join-Path $ModsDir $legName) }
  } catch {
    Write-Host "ERROR: $($_.Exception.Message)"
    return 4
  }

  # Determine binary write need (skip overwrite if SHA-256 matches).
  $needBinWrite = $true
  if (Test-Path -LiteralPath $dstBin -PathType Leaf) {
    $binPre = Get-TargetFileIssue $dstBin $false
    if ($null -ne $binPre) {
      Write-Host "ERROR: $($binPre.Message)"
      return $binPre.Code
    }
    try {
      if ((Get-Sha256 $dstBin) -eq (Get-Sha256 $srcBin)) {
        $needBinWrite = $false
      }
    } catch {
      $needBinWrite = $true
    }
  }

  # Collect active legacy binaries slated for backup + removal.
  $activeLegacy = @()
  foreach ($legName in $Spec.LegacyRemove) {
    $legPath = Join-Path $ModsDir $legName
    if (Test-Path -LiteralPath $legPath) {
      $activeLegacy += [pscustomobject]@{ Name = $legName; Path = $legPath }
    }
  }

  # Preflight locks/game-running (exit 8) and reparse/dir/RO (exit 4) BEFORE any mutation.
  $needBinaryMutation = $needBinWrite -or ($activeLegacy.Count -gt 0)
  if ($needBinaryMutation) {
    $gameReason = Get-RunningGameReason $ModsDir
    if ($gameReason) {
      Write-Host "ERROR: Close the game before modifying DLL/ASI files ($gameReason)."
      return 8
    }
  }
  if ($needBinWrite -and (Test-Path -LiteralPath $dstBin)) {
    $issue = Get-TargetFileIssue $dstBin $true
    if ($null -ne $issue) {
      Write-Host "ERROR: $($issue.Message)"
      return $issue.Code
    }
  }
  foreach ($leg in $activeLegacy) {
    $issue = Get-TargetFileIssue $leg.Path $true
    if ($null -ne $issue) {
      Write-Host "ERROR: $($issue.Message)"
      return $issue.Code
    }
  }

  $srcLibNames = @($srcLibs | ForEach-Object { $_.Name })
  $existingDstLibs = @()
  if (Test-Path -LiteralPath $dstLib -PathType Container) {
    $existingDstLibs = @(Get-ChildItem -LiteralPath $dstLib -Filter 'rewindvi_*.luau' -Force -ErrorAction SilentlyContinue)
  }
  $staleLibs = @($existingDstLibs | Where-Object { -not $_.PSIsContainer -and ($srcLibNames -notcontains $_.Name) })

  $scriptChecks = @($dstEntry, $dstVer)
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

  $stateFile = if ($env:LOCALAPPDATA) { Join-Path $env:LOCALAPPDATA 'RewindVI\path.txt' } else { '' }
  if ($stateFile -and (Test-Path -LiteralPath $stateFile)) {
    $issue = Get-TargetFileIssue $stateFile $false
    if ($null -ne $issue) {
      Write-Host "ERROR: $($issue.Message)"
      return $issue.Code
    }
  }

  # Build ordered transaction: libs -> extra root scripts -> entry last -> binary -> deletes.
  $ops = @()
  foreach ($lf in $srcLibs) {
    $ops += @{ Src = $lf.FullName; Dst = (Join-Path $dstLib $lf.Name); Rel = ('scripts\lib\' + $lf.Name); Kind = 'copy' }
  }
  foreach ($rs in $extraRootScripts) {
    $ops += @{ Src = $rs.FullName; Dst = (Join-Path $dstScripts $rs.Name); Rel = ('scripts\' + $rs.Name); Kind = 'copy' }
  }
  $ops += @{ Src = $srcEntry; Dst = $dstEntry; Rel = ('scripts\' + $Spec.EntryName); Kind = 'copy' }
  if ($needBinWrite) {
    $ops += @{ Src = $srcBin; Dst = $dstBin; Rel = $Spec.BinaryName; Kind = 'copy' }
  } elseif ($PassVerbose) {
    Write-Host "$($Spec.BinaryName) is already current."
  }
  foreach ($sl in $staleLibs) {
    $ops += @{ Src = $null; Dst = $sl.FullName; Rel = ('scripts\lib\' + $sl.Name); Kind = 'delete' }
  }
  foreach ($leg in $activeLegacy) {
    $ops += @{ Src = $null; Dst = $leg.Path; Rel = $leg.Name; Kind = 'delete' }
  }

  # Backup overwritten files, stale libs, active legacy ASIs, and version file.
  $backupDir = New-UniqueBackupDir $ModsDir
  $backupItems = @()
  $seenBackup = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
  foreach ($op in $ops) {
    if ((Test-Path -LiteralPath $op.Dst -PathType Leaf) -and $seenBackup.Add($op.Dst)) {
      $backupItems += @{ Dst = $op.Dst; Rel = $op.Rel }
    }
  }
  if ((Test-Path -LiteralPath $dstVer -PathType Leaf) -and $seenBackup.Add($dstVer)) {
    $backupItems += @{ Dst = $dstVer; Rel = 'RewindVI.version' }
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
      if ($PassVerbose) { Write-Host "Backing up to `"$backupDir`"" }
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
        if ($PassVerbose) { Write-Host "Installed `"$dst`"" }
      } else {
        Remove-Item -LiteralPath $dst -Force
        if (-not ($modified -contains $key)) { $modified += $key }
        if ($PassVerbose) { Write-Host "Removed `"$dst`"" }
      }
    }

    # Test hook for verifying rollback in isolated smoke tests only.
    if ($env:REWINDVI_TEST_FAIL_AFTER_COPY -eq '1') {
      throw 'simulated post-copy failure for rollback test'
    }

    $hadVer = Test-Path -LiteralPath $dstVer -PathType Leaf
    Write-Utf8NoBomAtomic $dstVer $PkgVer
    if ($hadVer) {
      $vk = $dstVer.ToLowerInvariant()
      if (-not ($modified -contains $vk)) { $modified += $vk }
    } else {
      $created += $dstVer
    }

    if ($stateFile) {
      Write-Utf8NoBomAtomic $stateFile $ModsDir
    }
  } catch {
    $origErr = $_.Exception.Message
    Write-Host "ERROR: update failed: $origErr"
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
  if ($newerHelpers.Count -gt 0) {
    Write-Host "INFO: Newer helper script(s) ($($newerHelpers -join ', ')) are available in the release zip; running updater was left untouched."
  }
  Write-Host "VERSION $LocalDisplay -> $PkgVer"
  return 0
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
  $localVer = ConvertTo-SemVer '0.0.0'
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

if (-not $release -or ($release -isnot [pscustomobject])) {
  Write-Host 'ERROR: the release metadata must be a JSON object.'
  exit 1
}

$releasesUrl = if ($repo) {
  "https://github.com/$repo/releases"
} elseif ($release.PSObject.Properties['repo'] -and ($release.repo -is [string]) -and $release.repo -match '^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$' -and -not $release.repo.Contains('..')) {
  "https://github.com/$($release.repo)/releases"
} else {
  'https://github.com'
}

$schemaProp = $release.PSObject.Properties['schema']
if ($null -ne $schemaProp -and $null -ne $schemaProp.Value) {
  $schemaVer = Get-StrictInt64 $schemaProp.Value
  if ($null -eq $schemaVer -or $schemaVer -lt 1) {
    Write-Host "ERROR: the release metadata has an invalid schema version: `"$($schemaProp.Value)`""
    exit 1
  }
  if ($schemaVer -gt $MaxSupportedSchema) {
    Write-Host "ERROR: release metadata schema $schemaVer is newer than this updater supports (max schema $MaxSupportedSchema)."
    Write-Host "Download the latest release manually from: $releasesUrl"
    exit 1
  }
}

$minUpdaterProp = $release.PSObject.Properties['min_updater_schema']
if ($null -ne $minUpdaterProp -and $null -ne $minUpdaterProp.Value) {
  $minUpdater = Get-StrictInt64 $minUpdaterProp.Value
  if ($null -eq $minUpdater -or $minUpdater -lt 1) {
    Write-Host "ERROR: the release metadata has an invalid min_updater_schema value: `"$($minUpdaterProp.Value)`""
    exit 1
  }
  if ($minUpdater -gt $MaxSupportedSchema) {
    Write-Host "ERROR: this release requires updater schema $minUpdater (this updater supports schema $MaxSupportedSchema)."
    Write-Host "Download the latest release manually from: $releasesUrl"
    exit 1
  }
}

if (-not $release.PSObject.Properties['version'] -or -not $release.version -or
    -not $release.PSObject.Properties['zip'] -or -not $release.zip) {
  Write-Host 'ERROR: the release metadata is incomplete (version / zip missing).'
  exit 1
}
$latestText = ([string]$release.version).Trim()
$latestVer = ConvertTo-SemVer $latestText
if (-not $latestVer) {
  Write-Host "ERROR: the release metadata has an invalid version: `"$latestText`""
  exit 1
}

try {
  $payloadSpec = Resolve-PayloadSpec $release
} catch {
  Write-Host "ERROR: $($_.Exception.Message)"
  exit 1
}

$cmpVer = Compare-SemVer $latestVer $localVer
if ($cmpVer -lt 0) {
  Write-Host "RewindVI $localDisplay is newer than the latest release ($latestText); nothing to do."
  exit 0
}
if ($cmpVer -eq 0) {
  Write-Host "RewindVI $localDisplay is up to date."
  exit 0
}

$zipInfo = $release.zip
if (($zipInfo -isnot [pscustomobject]) -or -not $zipInfo.sha256 -or -not $zipInfo.size) {
  Write-Host 'ERROR: the release metadata has no zip checksum or size.'
  exit 1
}
$zipSize = Get-StrictInt64 $zipInfo.size
if ($null -eq $zipSize -or $zipSize -le 0 -or $zipSize -gt $MaxZipBytes) {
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

    $pkgVerFile = Join-Path $pkg 'VERSION'
    if (-not (Test-Path -LiteralPath $pkgVerFile -PathType Leaf)) { throw 'the release zip has no VERSION file' }
    $pkgVer = Read-TextTrimmed $pkgVerFile
    if (-not $pkgVer -or $pkgVer -notmatch '^[0-9A-Za-z._+-]+$') {
      throw "the release zip has an invalid VERSION string: `"$pkgVer`""
    }
    $pkgSemVer = ConvertTo-SemVer $pkgVer
    if (-not $pkgSemVer -or (Compare-SemVer $pkgSemVer $latestVer) -ne 0) {
      throw "the release zip contains version $pkgVer, expected $latestText"
    }
    $manifestMap = Test-PackageManifest $pkg

    $exitCode = Invoke-SelfContainedUpdate `
      -PkgDir $pkg `
      -ModsDir $mods `
      -ManifestMap $manifestMap `
      -Spec $payloadSpec `
      -LocalDisplay $localDisplay `
      -PkgVer $pkgVer `
      -AllowLocalOverride $allowLocalOverride `
      -PassYes ([bool]$Yes) `
      -PassVerbose ([bool]$Verbose)
  } catch {
    Write-Host "ERROR: update failed: $($_.Exception.Message)"
    $exitCode = 1
  }
} finally {
  if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
}
exit $exitCode
