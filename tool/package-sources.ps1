# Makes dist\Watcher-engine-sources.zip, the source offer for the LGPL playback engine that every
# release ships (libmpv-2.dll, libmpv.so.2, the Mac Mpv.framework). It holds the recipes in
# engine/ that build it, SOURCES.txt (every component's exact version, where to download it, and
# how to rebuild the engine and put it in place of Watcher's), the LGPL and the licence texts.
# It never downloads anything: the recipes fetch the upstream sources themselves.
#
#   powershell -ExecutionPolicy Bypass -File tool\package-sources.ps1
#
# With -RustNotices it instead rewrites assets\licences\rust-crates.txt, the notices for the Rust
# crates in the torrent helper, from `cargo metadata` and the licence files cargo has already
# downloaded. Run it after torrent\Cargo.lock changes (it reads the lock file, never updates it).
param(
  [string]$Out = '',
  [switch]$RustNotices
)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$utf8 = New-Object Text.UTF8Encoding($false)
function Write-Text([string]$path, [string]$text) {
  [IO.File]::WriteAllText($path, $text.Replace("`r`n", "`n"), $utf8)
}

# ---- Rust crate notices ----

# Of the licences a crate offers ("MIT OR Apache-2.0"), the first one here is used.
$preferred = 'MIT', 'MIT-0', '0BSD', 'CC0-1.0', 'Unlicense', 'ISC', 'BSD-2-Clause', 'BSD-3-Clause',
  'Zlib', 'BSL-1.0', 'Apache-2.0', 'Unicode-3.0', 'CDLA-Permissive-2.0', 'MPL-2.0'
# File names a crate keeps one licence in, beside a plain LICENSE for the rest.
$licenceFiles = @{
  'MIT' = '^(LICEN[CS]E[-_.]MIT|MIT[-_.]LICEN[CS]E)'; 'Apache-2.0' = '^(LICEN[CS]E[-_.]APACHE|APACHE[-_.]LICEN[CS]E)'
  'ISC' = '^LICEN[CS]E[-_.]ISC'; 'Zlib' = '^LICEN[CS]E[-_.]ZLIB'; 'Unlicense' = '^UNLICEN[CS]E'
  'BSL-1.0' = '^LICEN[CS]E[-_.](BOOST|BSL)'; 'Unicode-3.0' = '^LICEN[CS]E[-_.]UNICODE'
  'BSD-2-Clause' = '^LICEN[CS]E[-_.]BSD'; 'BSD-3-Clause' = '^LICEN[CS]E[-_.]BSD'
  'CC0-1.0' = '^LICEN[CS]E[-_.]CC0'; 'MIT-0' = '^LICEN[CS]E[-_.]MIT-0'; '0BSD' = '^LICEN[CS]E[-_.]0BSD'
}
$separator = '=' * 78

function Get-ShippedCrates {
  # The platforms the helper ships on; their normal dependencies only (no build or dev tools).
  $targets = 'x86_64-pc-windows-msvc', 'x86_64-unknown-linux-gnu', 'aarch64-apple-darwin',
    'x86_64-apple-darwin', 'aarch64-linux-android', 'armv7-linux-androideabi', 'x86_64-linux-android'
  $cargoArgs = @('metadata', '--format-version', '1', '--locked', '--offline',
    '--manifest-path', (Join-Path $root 'torrent\Cargo.toml'))
  foreach ($t in $targets) { $cargoArgs += @('--filter-platform', $t) }
  $json = & cargo @cargoArgs
  if ($LASTEXITCODE -ne 0) { throw 'cargo metadata failed (is torrent\Cargo.lock up to date?)' }
  $meta = ($json -join "`n") | ConvertFrom-Json
  $nodes = @{}
  foreach ($n in $meta.resolve.nodes) { $nodes[$n.id] = $n }
  $packages = @{}
  foreach ($p in $meta.packages) { $packages[$p.id] = $p }
  $seen = @{}
  $queue = New-Object Collections.Queue
  $queue.Enqueue($meta.resolve.root)
  while ($queue.Count) {
    $id = $queue.Dequeue()
    if ($seen.ContainsKey($id)) { continue }
    $seen[$id] = $true
    foreach ($d in $nodes[$id].deps) {
      if (@($d.dep_kinds | Where-Object { $null -eq $_.kind }).Count) { $queue.Enqueue($d.pkg) }
    }
  }
  $seen.Keys | Where-Object { $_ -ne $meta.resolve.root } | ForEach-Object { $packages[$_] } |
    Sort-Object name, version
}

# "(MIT OR Apache-2.0) AND Unicode-3.0" -> MIT, Unicode-3.0
function Select-Licences([string]$expression) {
  $terms = ($expression -replace '/', ' OR ' -replace '[()]', '') -split '\s+AND\s+'
  foreach ($term in $terms) {
    $choices = $term -split '\s+OR\s+' | ForEach-Object { ($_ -replace '\s+WITH\s+.*$', '').Trim() }
    $best = $choices | Sort-Object { $i = [array]::IndexOf($preferred, $_); if ($i -lt 0) { 99 } else { $i } } |
      Select-Object -First 1
    $best
  }
}

function Read-Licence([string]$path) { [IO.File]::ReadAllText($path).Replace("`r`n", "`n").Trim() }

function Write-RustNotices {
  $crates = Get-ShippedCrates
  # Standard licence texts, without anyone's copyright line, taken from crates that ship them.
  $anchors = @{ 'MIT' = 'Permission is hereby granted'; 'Apache-2.0' = 'Apache License'
    'Zlib' = "This software is provided 'as-is'" }
  $standard = @{}
  foreach ($c in $crates) {
    foreach ($id in $anchors.Keys) {
      if ($standard.Contains($id)) { continue }
      $file = Get-ChildItem (Split-Path -Parent $c.manifest_path) -File | Where-Object {
        $_.Name -match $licenceFiles[$id] -or ($c.license -eq $id -and $_.Name -match '^LICEN[CS]E(\.(txt|md))?$')
      } | Select-Object -First 1
      if (-not $file) { continue }
      $text = Read-Licence $file.FullName
      $at = $text.IndexOf($anchors[$id])
      if ($at -ge 0 -and ($id -ne 'Apache-2.0' -or $text -match 'TERMS AND CONDITIONS FOR USE')) {
        $standard[$id] = $text.Substring($at)
      }
    }
  }
  $groups = [ordered]@{}
  $missing = @()
  foreach ($c in $crates) {
    $dir = Split-Path -Parent $c.manifest_path
    $files = @(Get-ChildItem $dir -File | Where-Object { $_.Name -match '^(LICEN[CS]E|COPYING|UNLICEN[CS]E|NOTICE|COPYRIGHT)' })
    $plain = @($files | Where-Object { $_.Name -match '^(LICEN[CS]E|COPYING)(\.(txt|md))?$' })
    $ids = @(if ($c.license) { Select-Licences $c.license } else { 'see file' })
    $chosen = @()
    if ($c.license_file) { $chosen += Get-Item (Join-Path $dir $c.license_file) }
    foreach ($id in $ids) {
      $pattern = $licenceFiles[$id]
      $match = if ($pattern) { @($files | Where-Object { $_.Name -match $pattern }) } else { @() }
      if ($match.Count) { $chosen += $match[0] } elseif ($plain.Count) { $chosen += $plain[0] }
    }
    # Apache-2.0 asks for the NOTICE file to travel with the work.
    $chosen += @($files | Where-Object { $_.Name -match '^NOTICE' })
    $chosen = @($chosen | Sort-Object FullName -Unique)
    $label = "$($c.name) $($c.version)"
    if ($chosen.Count) {
      $text = ($chosen | ForEach-Object { Read-Licence $_.FullName }) -join "`n`n"
    } else {
      # A few crates publish no licence file. Their manifest names the licence, so its
      # standard text goes in, with the authors from the manifest.
      $id = $ids[0]
      if (-not $standard.Contains($id)) { $missing += "$label ($($c.license))"; continue }
      $who = @($c.authors | ForEach-Object { ($_ -replace '\s*<[^>]*>', '').Trim() } | Where-Object { $_ })
      $who = if ($who.Count) { $who -join ', ' } else { "The $($c.name) authors" }
      $text = $(if ($id -ne 'Apache-2.0') { "Copyright (c) $who`n`n" }) + $standard[$id]
      $label += ' [no licence file; licence from its manifest]'
    }
    $text = ($text -split "`n" | ForEach-Object { $_.TrimEnd() }) -join "`n"
    if ($text -match "(?m)^$separator$") { throw "$($c.name)'s licence contains the separator line" }
    $key = "$($ids -join ' AND ')`n$text"
    if (-not $groups.Contains($key)) { $groups[$key] = New-Object Collections.ArrayList }
    [void]$groups[$key].Add($label)
  }
  if ($missing.Count) { throw "No licence file found for: $($missing -join ', ')" }

  $parts = @("Watcher's torrent helper (watcher-torrent) is built from the Rust crates below, each " +
    "used under the licence shown with it. Each crate's source is published at " +
    "https://crates.io/crates/<name>/<version>.")
  foreach ($key in $groups.Keys) {
    $licence, $text = $key -split "`n", 2
    $parts += "$($groups[$key] -join ', ') ($licence)`n`n$text"
  }
  $file = Join-Path $root 'assets\licences\rust-crates.txt'
  Write-Text $file (($parts -join "`n$separator`n") + "`n")
  Write-Host ("Wrote {0}: {1} crates, {2} licence texts" -f $file, @($crates).Count, $groups.Count)
}

if ($RustNotices) { Write-RustNotices; return }

# ---- Engine source bundle ----

# The versions come from engine/macos/build.sh, and both Dockerfiles must build the same tags.
$mac = (Get-Content -Raw (Join-Path $root 'engine\macos\build.sh')).Replace("`r`n", "`n")
$recipes = 'windows.Dockerfile', 'linux.Dockerfile' |
  ForEach-Object { (Get-Content -Raw (Join-Path $root "engine\$_")).Replace("`r`n", "`n") }
$about = [ordered]@{
  zlib       = @('zlib', 'zlib licence', 'https://zlib.net', { "https://zlib.net/fossils/zlib-$($args[0].TrimStart('v')).tar.gz" })
  freetype   = @('FreeType', 'FreeType License (FTL)', 'https://freetype.org',
    { "https://download.savannah.gnu.org/releases/freetype/freetype-$(($args[0] -replace '^VER-', '') -replace '-', '.').tar.xz" })
  fribidi    = @('GNU FriBidi', 'LGPL 2.1 or later', 'https://github.com/fribidi/fribidi',
    { "https://github.com/fribidi/fribidi/releases/download/$($args[0])/fribidi-$($args[0].TrimStart('v')).tar.xz" })
  harfbuzz   = @('HarfBuzz', '"Old MIT" licence', 'https://harfbuzz.github.io',
    { "https://github.com/harfbuzz/harfbuzz/releases/download/$($args[0])/harfbuzz-$($args[0]).tar.xz" })
  libass     = @('libass', 'ISC licence', 'https://github.com/libass/libass',
    { "https://github.com/libass/libass/releases/download/$($args[0])/libass-$($args[0]).tar.xz" })
  dav1d      = @('dav1d', 'BSD 2-clause licence', 'https://code.videolan.org/videolan/dav1d',
    { "https://downloads.videolan.org/pub/videolan/dav1d/$($args[0])/dav1d-$($args[0]).tar.xz" })
  libplacebo = @('libplacebo', 'LGPL 2.1 or later', 'https://code.videolan.org/videolan/libplacebo',
    { 'none with its submodules: use git clone --recurse-submodules (below)' })
  FFmpeg     = @('FFmpeg', 'LGPL 2.1 or later (built without --enable-gpl, --enable-version3 or --enable-nonfree)',
    'https://ffmpeg.org', { "https://ffmpeg.org/releases/ffmpeg-$($args[0].TrimStart('n')).tar.xz" })
  mpv        = @('mpv (libmpv)', 'LGPL 2.1 or later (built with -Dgpl=false)', 'https://mpv.io',
    { "https://github.com/mpv-player/mpv/archive/refs/tags/$($args[0]).tar.gz" })
}
$components = foreach ($m in [regex]::Matches($mac, '(?m)^fetch (\S+) "\$(\w+)" (https://\S+)(.*)$')) {
  $dir = $m.Groups[1].Value
  $tag = [regex]::Match($mac, "(?m)^$($m.Groups[2].Value)=(\S+)$").Groups[1].Value
  $git = $m.Groups[3].Value
  if (-not $tag) { throw "No version for $dir in engine/macos/build.sh" }
  foreach ($r in $recipes) {
    if ($r -notmatch "-b $([regex]::Escape($tag)) $([regex]::Escape($git))(\s|$)") {
      throw "$dir $tag from $git is not what both Dockerfiles build; keep engine/ in step"
    }
  }
  if (-not $about.Contains($dir)) { throw "Add $dir to `$about in tool/package-sources.ps1" }
  $name, $licence, $home_, $tarball = $about[$dir]
  [pscustomobject]@{ Name = $name; Tag = $tag; Git = $git; Licence = $licence; Home = $home_
    Tarball = & $tarball $tag; Submodules = $m.Groups[4].Value -match 'recurse-submodules' }
}
if (@($components).Count -ne $about.Count) { throw 'engine/macos/build.sh fetches a different set of components' }

$lines = @(
  'Watcher playback engine: sources'
  '================================'
  ''
  "Watcher plays video with its own build of libmpv: mpv's library with FFmpeg and the libraries"
  'below linked into one file. libmpv, FFmpeg, libplacebo and FriBidi are under the GNU Lesser'
  'General Public License, version 2.1 or later (COPYING.LGPLv2.1.txt); the rest are under the'
  'permissive licences named below (their texts are in licences/). No GPL or non-free part of'
  'FFmpeg or mpv is built in.'
  ''
  'The engine ships as:'
  '  Windows  libmpv-2.dll, beside watcher.exe'
  '  Linux    lib/libmpv.so.2, inside the AppImage'
  '  macOS    Watcher.app/Contents/Frameworks/Mpv.framework (the library inside it is ours)'
  ''
  'Components'
  '----------'
  ''
  'Every recipe clones these exact tags (git clone --depth 1 -b <tag> <repository>).'
  ''
)
foreach ($c in $components) {
  $lines += "$($c.Name) $($c.Tag)"
  $lines += "  Licence:     $($c.Licence)"
  $lines += "  Home:        $($c.Home)"
  $lines += "  Repository:  $($c.Git) (tag $($c.Tag)$(if ($c.Submodules) { ', with its git submodules' }))"
  $lines += "  Download:    $($c.Tarball)"
  $lines += ''
}
$lines += @(
  'Built with (not part of the engine, except as noted):'
  '  Windows  the mingw-w64 cross compiler from Ubuntu 24.04 (gcc-mingw-w64, posix threads).'
  '           Its winpthreads library (MIT and BSD licences, licences/winpthreads.txt) and the'
  '           GCC runtime (GCC Runtime Library Exception) are linked into libmpv-2.dll.'
  '           Sources: https://www.mingw-w64.org and https://gcc.gnu.org, or on Ubuntu 24.04'
  '           `apt-get source mingw-w64 gcc-mingw-w64`.'
  '  Linux    Ubuntu 24.04 GCC. The system libraries libmpv uses (glibc, libstdc++, EGL,'
  '           fontconfig, PulseAudio, ALSA, GnuTLS) are not shipped: each computer has its own.'
  '  macOS    Apple Xcode command line tools; only Apple system libraries are used at run time.'
  ''
  'Rebuilding the engine'
  '---------------------'
  ''
  'The recipes are in engine/ in this bundle, exactly as used for the release. Docker is needed'
  'for Windows and Linux; a Mac with Xcode and Homebrew for macOS.'
  ''
  '  Windows  docker build -f engine/windows.Dockerfile --output engine/out/windows engine'
  '           -> engine/out/windows/libmpv-2.dll'
  '  Linux    docker build -f engine/linux.Dockerfile --output engine/out/linux engine'
  '           -> engine/out/linux/libmpv.so.2'
  '  macOS    engine/macos/build.sh on an Apple silicon Mac and on an Intel Mac, then'
  '           engine/macos/build.sh merge -> engine/out/macos/libmpv.2.dylib'
  ''
  'Any change is allowed (other versions, other options, your own patches), as long as the'
  'library keeps the libmpv client API version 2 and its OpenGL render API (-Dlibmpv=true,'
  '-Dgl=enabled), which Watcher uses to draw video.'
  ''
  'Using your own engine with Watcher'
  '----------------------------------'
  ''
  '  Windows  Quit Watcher and replace libmpv-2.dll in its folder (the installer puts it in'
  '           %LOCALAPPDATA%\Programs\Watcher; the zip wherever it was unpacked). The file is'
  '           no longer signed by Watcher afterwards, which Windows allows.'
  '  Linux    ./Watcher-x86_64.AppImage --appimage-extract, replace'
  '           squashfs-root/lib/libmpv.so.2, then run squashfs-root/AppRun. Watcher loads'
  '           lib/libmpv.so.2 beside its executable.'
  '  macOS    In Watcher.app/Contents/Frameworks/Mpv.framework, note the library''s name with'
  '           `otool -D Mpv.framework/Mpv`, copy your libmpv.2.dylib over the file that'
  '           Mpv.framework/Mpv points to, give it the same name with'
  '           `install_name_tool -id <that name> <file>`, then sign the app again:'
  '           `codesign --force --deep --sign - Watcher.app`. macos/bundle-engine.sh in this'
  '           bundle does the same during packaging.'
)

if (-not $Out) { $Out = Join-Path $root 'dist\Watcher-engine-sources.zip' }
New-Item -ItemType Directory -Force (Split-Path -Parent $Out) | Out-Null
if (Test-Path $Out) { Remove-Item -Force $Out }

# Published path -> file on disk. Built engines, logs and caches stay out.
$entries = [ordered]@{}
foreach ($f in Get-ChildItem (Join-Path $root 'engine') -Recurse -File) {
  $rel = $f.FullName.Substring($root.Length + 1).Replace('\', '/')
  if ($rel -match '^engine/(out/|build\.log$|\.gitignore$)') { continue }
  $entries[$rel] = $f.FullName
}
$entries['macos/bundle-engine.sh'] = Join-Path $root 'macos\bundle-engine.sh'
foreach ($f in Get-ChildItem (Join-Path $root 'assets\licences') -File) { $entries["licences/$($f.Name)"] = $f.FullName }
$entries['COPYING.LGPLv2.1.txt'] = Join-Path $root 'assets\licences\ffmpeg.txt'
foreach ($needed in 'engine/windows.Dockerfile', 'engine/linux.Dockerfile', 'engine/macos/build.sh') {
  if (-not $entries.Contains($needed)) { throw "$needed is missing" }
}

Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem
$archive = [IO.Compression.ZipFile]::Open($Out, [IO.Compression.ZipArchiveMode]::Create)
try {
  $prefix = 'Watcher-engine-sources/'
  $entry = $archive.CreateEntry($prefix + 'SOURCES.txt', [IO.Compression.CompressionLevel]::Optimal)
  $writer = New-Object IO.StreamWriter($entry.Open(), $utf8)
  try { $writer.Write(($lines -join "`n") + "`n") } finally { $writer.Dispose() }
  foreach ($name in $entries.Keys) {
    [IO.Compression.ZipFileExtensions]::CreateEntryFromFile($archive, $entries[$name], $prefix + $name,
      [IO.Compression.CompressionLevel]::Optimal) | Out-Null
  }
} finally { $archive.Dispose() }
Write-Host ("Made {0} ({1:N0} KB, {2} files)" -f $Out, ((Get-Item $Out).Length / 1KB), ($entries.Count + 1))
