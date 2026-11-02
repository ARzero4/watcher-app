# Copies the newest Watcher backup from the VPS to this PC, into a folder only you can open, and
# keeps the newest 30 there. Run it in PowerShell, or schedule it yourself:
#   powershell -ExecutionPolicy Bypass -File server\deploy\pull-backup.ps1
# Backups hold accounts and password hashes, so keep the folder on an encrypted drive.
param(
  [string]$To = "$HOME\Watcher-backups",
  [int]$Keep = 30
)
$ErrorActionPreference = 'Stop'

$Host_ = 'root@72.60.205.15'
$Key = "$HOME\.ssh\mwk_admin_ed25519"
$Ssh = @('-i', $Key, '-o', 'IdentitiesOnly=yes')
$Name = '^watcher-\d{8}-\d{6}\.db$'

if (-not (Test-Path -LiteralPath $Key)) { throw "Missing: $Key" }
if (-not (Test-Path -LiteralPath $To)) {
  New-Item -ItemType Directory -Path $To | Out-Null
}
# Only this user, with nothing inherited from the folder above.
$Me = [System.Security.Principal.WindowsIdentity]::GetCurrent().Name
& icacls $To /inheritance:r /grant:r "${Me}:(OI)(CI)F" | Out-Null
if ($LASTEXITCODE) { throw "Couldn't limit $To to $Me" }

$Newest = & ssh @Ssh $Host_ "ls -1 /opt/watcher/backups | grep -E '^watcher-[0-9]{8}-[0-9]{6}\.db$' | sort | tail -1"
if ($LASTEXITCODE -or "$Newest" -notmatch $Name) { throw 'No backup found on the VPS.' }
$Newest = "$Newest".Trim()
$Target = Join-Path $To $Newest

if (Test-Path -LiteralPath $Target) {
  Write-Host "Already here: $Newest"
} else {
  # Copied under another name first, so a broken copy never looks like a backup.
  & scp @Ssh "${Host_}:/opt/watcher/backups/$Newest" "$Target.part"
  if ($LASTEXITCODE) {
    Remove-Item -LiteralPath "$Target.part" -ErrorAction SilentlyContinue
    throw 'The copy failed.'
  }
  Move-Item -LiteralPath "$Target.part" $Target
  Write-Host "Copied $Newest to $To"
}

Get-ChildItem -LiteralPath $To -File |
  Where-Object { $_.Name -match $Name } |
  Sort-Object Name -Descending |
  Select-Object -Skip $Keep |
  ForEach-Object {
    Remove-Item -LiteralPath $_.FullName
    Write-Host "Removed the old copy $($_.Name)"
  }
