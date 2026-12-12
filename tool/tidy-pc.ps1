# Clears what's no longer needed on this PC from the WatcherApp, MoviePedia and Watcher project
# folders, and Watcher's Docker build cache. By default it only lists what would go, with sizes;
# -Apply removes it:
#   powershell -ExecutionPolicy Bypass -File tool\tidy-pc.ps1           # what would go
#   powershell -ExecutionPolicy Bypass -File tool\tidy-pc.ps1 -Apply    # remove it
# What goes:
#   - dist\old\<version> older than the release published, and dist\symbols\<version> older than
#     the one published before it (symbols of the release out now and the one before stay, as
#     people may still run either), and the test builds in dist\test and dist\android-test. What's
#     published comes from dist\published-version.txt, which tool\publish-update.ps1 writes once a
#     release is out (dist\final may hold a newer build not published yet); with no record, dist\old
#     and dist\symbols are left.
#   - build\, which Flutter makes again at the next build; not while a build runs.
#   - with -EnginePrev: engine\out\*-prev*, the engines kept for going back, once a release newer
#     than -PrevKeptAfter (the one they were replaced after) is published.
#   - Watcher's Docker build cache (the engines' downloaded sources and their builds, the Linux
#     build image's steps) unused for -CacheDays days; not while a build runs. Only records made
#     by Watcher's Dockerfiles: other projects' cache, images and containers are left alone.
#   - MoviePedia\data\row-map.backup.json, the undated backup from before dated ones.
# Never touched: node_modules, .dart_tool, dist\final, dist\windows and dist\linux (the current
# packages' parts), engine\out's current engines, anything outside the three project folders.
param(
  [switch]$Apply,
  [switch]$EnginePrev,
  [string]$PrevKeptAfter = '1.0.18',
  # The release last published; read from dist\published-version.txt when not given.
  [string]$Published = '',
  [int]$CacheDays = 7
)
$ErrorActionPreference = 'Stop'

$App = Split-Path -Parent $PSScriptRoot
$Projects = Split-Path -Parent $App
$Roots = @('WatcherApp', 'MoviePedia', 'Watcher') | ForEach-Object { Join-Path $Projects $_ }
$Plan = New-Object System.Collections.ArrayList

# Only paths inside one of the three project folders, never a project folder itself.
function Test-Inside([string]$Path) {
  $full = [IO.Path]::GetFullPath($Path).TrimEnd('\')
  foreach ($r in $Roots) {
    if ($full.StartsWith("$r\", [StringComparison]::OrdinalIgnoreCase)) { return $true }
  }
  return $false
}

function Get-Size([string]$Path) {
  $item = Get-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue
  if (-not $item) { return 0 }
  if (-not $item.PSIsContainer) { return $item.Length }
  $sum = (Get-ChildItem -LiteralPath $Path -Recurse -Force -File -ErrorAction SilentlyContinue |
    Measure-Object -Property Length -Sum).Sum
  if ($sum) { return [long]$sum } else { return 0 }
}

function Format-Size([double]$Bytes) {
  if ($Bytes -ge 1GB) { return '{0:N2} GB' -f ($Bytes / 1GB) }
  if ($Bytes -ge 1MB) { return '{0:N0} MB' -f ($Bytes / 1MB) }
  return '{0:N0} KB' -f [math]::Ceiling($Bytes / 1KB)
}

# [Held] says why it stays this time; it's listed, not removed.
function Add-Path([string]$Path, [string]$Why, [string]$Held = '') {
  if (-not (Test-Path -LiteralPath $Path)) { return }
  if (-not (Test-Inside $Path)) { throw "Refusing a path outside the project folders: $Path" }
  [void]$Plan.Add([pscustomobject]@{
    Kind = 'path'; What = $Path; Why = $Why; Held = $Held; Bytes = (Get-Size $Path); Id = ''
  })
}

function Get-VersionOf([string]$Name) {
  if ($Name -match '(\d+\.\d+\.\d+)') { return [version]$Matches[1] }
  return $null
}

# Builds running now: Flutter, Gradle, Cargo, MSBuild, CMake, Inno Setup, Docker builds and the
# packaging scripts. Their outputs and cache are left until they're done.
function Get-Builds {
  Get-CimInstance Win32_Process -ErrorAction SilentlyContinue | Where-Object {
    $c = "$($_.CommandLine)"
    ($c -match 'flutter_tools\.snapshot' -and $c -match '\s(build|test|run|drive|assemble)\b') -or
    $c -match 'GradleWrapperMain|gradlew' -or
    $_.Name -match '^(cargo|rustc|msbuild|ninja|cmake|iscc)\.exe$' -or
    ($_.Name -match '^(docker|com\.docker\.cli)(\.exe)?$' -and $c -match '\s(build|buildx|compose)\b') -or
    $c -match 'package-(windows|android|sources|macos)\.ps1|package-linux\.sh|linux-build\.sh|linux-selftest\.sh'
  }
}

$Builds = @(Get-Builds)
$Building = if ($Builds.Count) {
  'a build is running (' + (($Builds | ForEach-Object { $_.Name } | Sort-Object -Unique) -join ', ') + ')'
} else { '' }

# --- dist ---
$Dist = Join-Path $App 'dist'
# The release out now and the one before it, as publish-update.ps1 recorded them.
$Before = ''
$Record = Join-Path $Dist 'published-version.txt'
if (Test-Path -LiteralPath $Record) {
  $lines = @(Get-Content -LiteralPath $Record | ForEach-Object { $_.Trim() } | Where-Object { $_ -match '^\d+\.\d+\.\d+$' })
  if (-not $Published -and $lines.Count) { $Published = $lines[0] }
  if ($lines.Count -gt 1 -and $lines[0] -eq $Published) { $Before = $lines[1] }
}
if ($Published) {
  $out = [version]$Published
  Get-ChildItem -LiteralPath (Join-Path $Dist 'old') -Directory -ErrorAction SilentlyContinue | ForEach-Object {
    $v = Get-VersionOf $_.Name
    if ($v -and $v -lt $out) { Add-Path $_.FullName "older than $Published, the release published" }
  }
  # Symbols: those of the release out now and the one before stay. With the one before unknown,
  # the newest symbols older than the release out now count as it.
  $symbolFolders = @(Get-ChildItem -LiteralPath (Join-Path $Dist 'symbols') -Directory -ErrorAction SilentlyContinue |
    Where-Object { Get-VersionOf $_.Name })
  $keepFrom = if ($Before) { [version]$Before } else {
    $older = @($symbolFolders | ForEach-Object { Get-VersionOf $_.Name } | Where-Object { $_ -lt $out } | Sort-Object -Descending)
    if ($older.Count) { $older[0] } else { $out }
  }
  foreach ($folder in $symbolFolders) {
    $v = Get-VersionOf $folder.Name
    if ($v -lt $keepFrom) { Add-Path $folder.FullName "symbols older than $keepFrom (kept: $keepFrom and $Published, the releases people may run)" }
  }
} else {
  Write-Host 'No record of the release published (dist\published-version.txt, written by publish-update.ps1): dist\old and dist\symbols are left.'
}
Add-Path (Join-Path $Dist 'test') 'a test build'
Add-Path (Join-Path $Dist 'android-test') 'a test build''s symbols'

# --- build\ ---
Add-Path (Join-Path $App 'build') 'Flutter makes it again at the next build' $Building

# --- engine\out\*-prev* ---
Get-ChildItem -LiteralPath (Join-Path $App 'engine\out') -Directory -Filter '*-prev*' -ErrorAction SilentlyContinue | ForEach-Object {
  $held = if (-not $EnginePrev) { 'needs -EnginePrev' }
    elseif (-not $Published -or [version]$Published -le [version]$PrevKeptAfter) { "kept until a release after $PrevKeptAfter is published" }
    else { '' }
  Add-Path $_.FullName "an engine kept for going back, from before $PrevKeptAfter's successor" $held
}

# --- Engine sources and work folders: the Dockerfiles download and build them inside Docker, so
# they're in the build cache below; any left on disk go too.
foreach ($name in 'src', 'work', 'sources') {
  foreach ($dir in @((Join-Path $App "engine\$name")) + @(Get-ChildItem -LiteralPath (Join-Path $App 'engine') -Directory -ErrorAction SilentlyContinue |
      Where-Object { $_.Name -ne 'out' } | ForEach-Object { Join-Path $_.FullName $name })) {
    Add-Path $dir 'engine sources the Dockerfiles download again' $Building
  }
}

# --- MoviePedia's old undated row-map backup ---
Add-Path (Join-Path $Projects 'MoviePedia\data\row-map.backup.json') 'replaced by dated backups'

# --- Docker build cache made by Watcher's Dockerfiles ---
# A record is Watcher's when its step names something only Watcher builds, or it was built on one
# that is. Sizes and "last used" come as docker words ("4.378GB", "3 days ago").
function ConvertFrom-DockerSize([string]$s) {
  if ($s -match '^([\d.]+)\s*([kMGT]?B)$') {
    $n = [double]::Parse($Matches[1], [Globalization.CultureInfo]::InvariantCulture)
    switch ($Matches[2]) { 'kB' { $n *= 1e3 } 'MB' { $n *= 1e6 } 'GB' { $n *= 1e9 } 'TB' { $n *= 1e12 } }
    return [long]$n
  }
  return 0
}
function ConvertFrom-DockerAge([string]$s) {
  $n = 1
  if ($s -match '(\d+)') { $n = [double]$Matches[1] }
  if ($s -match 'year') { return $n * 365 }
  if ($s -match 'month') { return $n * 30 }
  if ($s -match 'week') { return $n * 7 }
  if ($s -match 'day') { return $n }
  if ($s -match 'hour') { return $n / 24 }
  return 0
}
$WatcherStep = '(?i)/opt/watcher|watcher|libmpv|\bmpv\b|FFmpeg|ffmpeg-films|libplacebo|harfbuzz|fribidi|freetype|dav1d|curl/curl|openssl|madler/zlib|nghttp|ngtcp|libass|media-kit|android-ndk|\$NDK|flutter|appimage|cargo|rustup|windows-cross|cross\.(ini|cmake)|/samples/|COPY --from=(build|pack|arm64-v8a|armeabi-v7a|x86_64|samples) '
$Docker = Get-Command docker -ErrorAction SilentlyContinue
$DockerNote = ''
if ($Docker) {
  $lines = & docker buildx du --format json 2>$null
  if ($LASTEXITCODE -eq 0 -and $lines) {
    $records = @($lines | Where-Object { $_ -match '^\{' } | ForEach-Object { $_ | ConvertFrom-Json })
    $byId = @{}
    foreach ($r in $records) { $byId[$r.ID] = $r }
    $ours = @{}
    function Test-Ours($r, $depth) {
      if ($ours.ContainsKey($r.ID)) { return $ours[$r.ID] }
      $yes = $r.Description -match $WatcherStep
      if (-not $yes -and $depth -lt 64) {
        foreach ($p in @($r.Parents)) {
          if ($p -and $byId.ContainsKey($p) -and (Test-Ours $byId[$p] ($depth + 1))) { $yes = $true; break }
        }
      }
      $ours[$r.ID] = $yes
      return $yes
    }
    foreach ($r in $records) {
      if (-not (Test-Ours $r 0)) { continue }
      $age = ConvertFrom-DockerAge "$($r.LastUsedAt)"
      $held = if ($age -lt $CacheDays) { "used $($r.LastUsedAt)" } elseif ($Building) { $Building } else { '' }
      [void]$Plan.Add([pscustomobject]@{
        Kind = 'cache'; What = "docker build cache: $($r.Description)"; Why = "Watcher's, unused for $CacheDays days"
        Held = $held; Bytes = (ConvertFrom-DockerSize "$($r.Size)"); Id = $r.ID
      })
    }
  } else { $DockerNote = 'Docker isn''t running: its build cache is left.' }
} else { $DockerNote = 'No docker command: its build cache is left.' }

# --- What would go, and what stays this time ---
$go = @($Plan | Where-Object { -not $_.Held })
$stay = @($Plan | Where-Object { $_.Held })
$mode = if ($Apply) { 'Removing' } else { 'Would remove (run with -Apply to remove)' }
Write-Host "$mode`:"
$go | Where-Object Kind -eq 'path' | ForEach-Object { Write-Host ('  {0,10}  {1}  ({2})' -f (Format-Size $_.Bytes), $_.What, $_.Why) }
$cacheGo = @($go | Where-Object Kind -eq 'cache')
if ($cacheGo.Count) {
  Write-Host ('  {0,10}  {1} Docker build cache records of Watcher''s' -f (Format-Size ($cacheGo | Measure-Object Bytes -Sum).Sum), $cacheGo.Count)
}
$total = ($go | Measure-Object Bytes -Sum).Sum
Write-Host ('  {0,10}  in all' -f (Format-Size $total))
if ($stay.Count) {
  Write-Host 'Left this time:'
  $stay | Where-Object Kind -eq 'path' | ForEach-Object { Write-Host ('  {0,10}  {1}  ({2})' -f (Format-Size $_.Bytes), $_.What, $_.Held) }
  $cacheStay = @($stay | Where-Object Kind -eq 'cache')
  if ($cacheStay.Count) {
    Write-Host ('  {0,10}  {1} Docker build cache records of Watcher''s (used in the last {2} days, or a build runs)' -f (Format-Size ($cacheStay | Measure-Object Bytes -Sum).Sum), $cacheStay.Count, $CacheDays)
  }
}
if ($DockerNote) { Write-Host $DockerNote }
if (-not $Apply) { return }

# Again just before removing: a build started meanwhile keeps its outputs.
if (@(Get-Builds).Count -and -not $Building) {
  $go = @($go | Where-Object { $_.Why -notmatch 'next build|download again' -and $_.Kind -ne 'cache' })
  Write-Host 'A build started: build\ and the Docker cache are left.'
}
$freed = 0
foreach ($item in $go) {
  try {
    if ($item.Kind -eq 'path') {
      if (-not (Test-Inside $item.What)) { throw 'outside the project folders' }
      Remove-Item -LiteralPath $item.What -Recurse -Force
    } else {
      & docker buildx prune --force --filter "id=$($item.Id)" | Out-Null
      if ($LASTEXITCODE) { throw "docker buildx prune said $LASTEXITCODE" }
    }
    $freed += $item.Bytes
  } catch {
    Write-Host "  Left $($item.What): $($_.Exception.Message)"
  }
}
Write-Host ('Freed {0}.' -f (Format-Size $freed))
