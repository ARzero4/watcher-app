# Deploys watcher-api to the VPS from this PC. Run it in PowerShell:
#   powershell -ExecutionPolicy Bypass -File server\deploy\deploy.ps1
$ErrorActionPreference = 'Stop'

$Host_ = 'root@72.60.205.15'
$Key = "$HOME\.ssh\mwk_admin_ed25519"
$TunnelKey = "$HOME\.ssh\watcher_tunnel_ed25519"
$Server = Split-Path -Parent $PSScriptRoot
$App = Split-Path -Parent $Server
$Art = Join-Path (Split-Path -Parent $App) 'Watcher\public\art'
$Work = Join-Path $env:TEMP "watcher-deploy-$(Get-Random)"
# Keep-alives carry the connection through quiet steps, such as certbot's dry run.
$Ssh = @('-i', $Key, '-o', 'IdentitiesOnly=yes', '-o', 'ServerAliveInterval=30', '-o', 'ServerAliveCountMax=10')

foreach ($needed in @($Key, "$App\dist\watcher.db.gz", "$App\dist\watcher.db.json", $Art)) {
  if (-not (Test-Path $needed)) { throw "Missing: $needed" }
}

New-Item -ItemType Directory -Path $Work | Out-Null
try {
  if (-not (Test-Path $TunnelKey)) {
    cmd /c "ssh-keygen -q -t ed25519 -C watcher-tunnel -N `"`" -f `"$TunnelKey`""
    Write-Host 'Made the Watcher tunnel key'
  }
  Copy-Item "$TunnelKey.pub" "$Work\tunnel.pub"
  tar -czf "$Work\service.tgz" -C $Server --exclude=node_modules --exclude=test --exclude=data --exclude=api.env .
  tar -czf "$Work\art.tgz" -C (Split-Path -Parent $Art) art
  Copy-Item "$App\dist\watcher.db.gz", "$App\dist\watcher.db.json" $Work
  # The change from the catalogue before, when watcher.db.json names one (tool/build-patch.mjs).
  $Patch = @()
  if (Test-Path "$App\dist\watcher.db.patch.gz") {
    Copy-Item "$App\dist\watcher.db.patch.gz" $Work
    $Patch = @("$Work\watcher.db.patch.gz")
  }

  Write-Host 'Uploading...'
  & ssh @Ssh $Host_ 'mkdir -p /root/watcher-upload && rm -f /root/watcher-upload/watcher.db.patch.gz'
  & scp @Ssh "$Work\service.tgz" "$Work\art.tgz" "$Work\tunnel.pub" "$Work\watcher.db.gz" "$Work\watcher.db.json" @Patch "${Host_}:/root/watcher-upload/"
  if ($LASTEXITCODE) { throw 'Upload failed' }

  & ssh @Ssh $Host_ "tar -xzOf /root/watcher-upload/service.tgz ./deploy/deploy.sh | tr -d '\r' | bash -s"
  if ($LASTEXITCODE) { throw 'Deployment stopped. Everything printed above did happen; nothing after the last line ran.' }
  # The catalogue devices have from now on, for tool/update-catalogue.ps1's next patch.
  Copy-Item "$App\dist\watcher.db" "$App\dist\watcher.db.published" -Force -ErrorAction SilentlyContinue

  # The dashboard reads the service token from its own .env. Only when that doesn't hold the
  # current one are its settings written to a private file, so the token never appears on screen.
  $Token = & ssh @Ssh $Host_ "grep '^WATCHER_DASHBOARD_SERVICE_TOKEN=' /opt/watcher/api.env"
  $Dashboard = Join-Path (Split-Path -Parent (Split-Path -Parent $App)) 'VPS Dashboard\vps-dashboard\.env'
  $Out = "$HOME\.ssh\watcher-dashboard.env"
  if (-not $Token) {
    Write-Host 'Could not read the dashboard token from the VPS.'
  } elseif ((Test-Path -LiteralPath $Dashboard) -and @(Get-Content -LiteralPath $Dashboard) -ccontains $Token) {
    Remove-Item -LiteralPath $Out -ErrorAction SilentlyContinue
    Write-Host 'The dashboard .env already has the current token.'
  } else {
    @(
      'WATCHER_API_URL=http://127.0.0.1:58101'
      $Token
      'WATCHER_TUNNEL_USER=watcher-tunnel'
      "WATCHER_TUNNEL_KEY=$TunnelKey"
    ) | Set-Content -Encoding ascii $Out
    Write-Host ''
    Write-Host "Dashboard settings saved to $Out"
    Write-Host 'Copy those four lines into the dashboard .env. Do not paste them into a chat.'
  }
} finally {
  Remove-Item -Recurse -Force $Work -ErrorAction SilentlyContinue
}
