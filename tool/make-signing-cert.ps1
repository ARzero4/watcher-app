# Run once, by hand, to create Watcher's self-signed code-signing certificate and hand it to the
# release workflow. Needs the GitHub CLI (gh), signed in as an account that can set secrets on
# ARzero4/watcher-app.
#   powershell -ExecutionPolicy Bypass -File tool\make-signing-cert.ps1
#
# What it does:
#   1. checks that gh can set secrets on ARzero4/watcher-app, before making anything
#   2. makes the certificate CN=Watcher (ARzero4) (RSA 3072, SHA-256, five years)
#   3. exports it once as a password-protected pfx, with a random password that exists only in
#      this process's memory. The pfx uses TripleDES/SHA1 because macOS's `security import`
#      can't read the AES format Windows uses by default.
#   4. sends the pfx (base64) and the password to the secrets WINDOWS_CERT_PFX,
#      WINDOWS_CERT_PASSWORD, MAC_CERT_P12 and MAC_CERT_PASSWORD through gh's standard input:
#      nothing on a command line, the clipboard or the screen
#   5. puts the key back into Cert:\CurrentUser\My as NON-EXPORTABLE, for signing local test
#      builds (tool\package-windows.ps1 -SignThumbprint <thumbprint>)
#   6. writes only the public certificate: %USERPROFILE%\.watcher-signing\watcher-signing.cer
#
# The password is never written to disk or printed. The only secret that touches the disk is the
# encrypted pfx, for the moment between Export-PfxCertificate (which can only write a file) and
# reading it back; it sits in a new folder under %TEMP% and is deleted straight away.
#
# Why the certificate store rather than a pfx file kept on this PC: Windows already keeps a
# store key encrypted with this user's DPAPI key (the same protection a DPAPI-wrapped pfx would
# get), it additionally refuses to export it, and signtool uses it directly by thumbprint, so
# there's no file that could be copied, synced or committed by mistake. Limits, honestly:
# "non-exportable" is enforced by Windows, not by cryptography, so a program running as this
# user can still sign with the key while it is installed, and one running as administrator can
# extract it. The key also lives in GitHub's encrypted secrets and is loaded on GitHub's runners
# for every release. There is no backup by design: if both the GitHub secrets and this PC's copy
# are lost, run this again with -Force and send friends the new certificate.
param([switch]$Force)
$ErrorActionPreference = 'Stop'

$Repo = 'ARzero4/watcher-app'
$Subject = 'CN=Watcher (ARzero4)'
$folder = Join-Path $env:USERPROFILE '.watcher-signing'
$cer = Join-Path $folder 'watcher-signing.cer'
# Left behind by the first version of this script, which kept the password in a file.
$oldFiles = 'password.txt', 'watcher-signing.pfx.base64', 'watcher-signing.pfx' |
  ForEach-Object { Join-Path $folder $_ } | Where-Object { Test-Path $_ }

$gh = (Get-Command gh.exe -ErrorAction SilentlyContinue).Source
if (-not $gh) { throw 'The GitHub CLI (gh) is not installed: winget install GitHub.cli, then gh auth login' }

# Runs gh with an optional value on its standard input. Output is shown unless -Quiet.
function Invoke-Gh([string]$Arguments, [string]$Stdin = $null, [switch]$Quiet) {
  $psi = New-Object Diagnostics.ProcessStartInfo
  $psi.FileName = $gh
  $psi.Arguments = $Arguments
  $psi.UseShellExecute = $false
  $psi.RedirectStandardInput = $true
  $psi.RedirectStandardOutput = [bool]$Quiet
  $psi.RedirectStandardError = [bool]$Quiet
  $p = [Diagnostics.Process]::Start($psi)
  if ($Quiet) { $out = $p.StandardOutput.ReadToEndAsync(); $err = $p.StandardError.ReadToEndAsync() }
  if ($Stdin) { $p.StandardInput.Write($Stdin) }
  $p.StandardInput.Close()
  $p.WaitForExit()
  if ($Quiet) { [void]$out.Result; [void]$err.Result }
  $p.ExitCode
}

# 1. Can we set secrets there? (Listing them needs the same access; only names are returned.)
if ((Invoke-Gh "secret list --repo $Repo" -Quiet) -ne 0) {
  throw "gh can't manage secrets on $Repo. Run 'gh auth login' (or 'gh auth status') with an account that is an admin of $Repo."
}

$existing = @(Get-ChildItem Cert:\CurrentUser\My | Where-Object { $_.Subject -eq $Subject })
if (($existing.Count -gt 0 -or $oldFiles) -and -not $Force) {
  if ($existing.Count -gt 0) {
    Write-Host "A Watcher signing certificate is already in Cert:\CurrentUser\My ($($existing.Thumbprint -join ', '))."
  }
  if ($oldFiles) {
    Write-Host "Files from the old version of this script are in ${folder}:"
    $oldFiles | ForEach-Object { Write-Host "  $(Split-Path -Leaf $_)" }
  }
  Write-Host 'Re-run with -Force to make a new certificate, replace the four GitHub secrets and delete'
  Write-Host 'the old copies; friends would then have to trust the new certificate.'
  exit 1
}

# 2. The password: 32 characters from a cryptographic source, without modulo bias.
$chars = [char[]]'ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789-_'
$limit = 256 - (256 % $chars.Length)
$rng = [Security.Cryptography.RandomNumberGenerator]::Create()
$one = New-Object byte[] 1
$sb = New-Object Text.StringBuilder
while ($sb.Length -lt 32) {
  $rng.GetBytes($one)
  if ($one[0] -lt $limit) { [void]$sb.Append($chars[$one[0] % $chars.Length]) }
}
$password = $sb.ToString()
[void]$sb.Clear()
$secure = ConvertTo-SecureString $password -AsPlainText -Force

$cert = New-SelfSignedCertificate -Type CodeSigningCert -Subject $Subject `
  -FriendlyName 'Watcher code signing' -KeyAlgorithm RSA -KeyLength 3072 -HashAlgorithm SHA256 `
  -KeyExportPolicy Exportable -CertStoreLocation 'Cert:\CurrentUser\My' `
  -NotAfter (Get-Date).AddYears(5)
$thumbprint = $cert.Thumbprint
$pfxBytes = $null
$b64 = $null
try {
  # 3. The pfx, once, in a private temporary folder that is removed straight away.
  $tmp = Join-Path $env:TEMP ('watcher-signing-' + [Guid]::NewGuid().ToString('N'))
  New-Item -ItemType Directory $tmp | Out-Null
  try {
    $tmpPfx = Join-Path $tmp 'w.pfx'
    Export-PfxCertificate -Cert $cert -FilePath $tmpPfx -Password $secure `
      -CryptoAlgorithmOption TripleDES_SHA1 | Out-Null
    $pfxBytes = [IO.File]::ReadAllBytes($tmpPfx)
  } finally {
    Remove-Item -Recurse -Force -ErrorAction SilentlyContinue $tmp
  }
  $b64 = [Convert]::ToBase64String($pfxBytes)

  # 4. Straight into GitHub's secrets.
  foreach ($secret in @(
      @('WINDOWS_CERT_PFX', $b64), @('WINDOWS_CERT_PASSWORD', $password),
      @('MAC_CERT_P12', $b64), @('MAC_CERT_PASSWORD', $password))) {
    if ((Invoke-Gh "secret set $($secret[0]) --repo $Repo" -Stdin $secret[1]) -ne 0) {
      throw "gh secret set $($secret[0]) failed"
    }
  }

  # 5. Swap the exportable key for a non-exportable copy of the same certificate.
  Remove-Item "Cert:\CurrentUser\My\$thumbprint" -DeleteKey
  $flags = [Security.Cryptography.X509Certificates.X509KeyStorageFlags]'UserKeySet, PersistKeySet'
  # No Exportable flag: Windows will refuse to export this copy of the key.
  $kept = [Security.Cryptography.X509Certificates.X509Certificate2]::new($pfxBytes, $secure, $flags)
  $store = New-Object Security.Cryptography.X509Certificates.X509Store 'My', 'CurrentUser'
  $store.Open('ReadWrite')
  try { $store.Add($kept) } finally { $store.Close() }
  if (-not (Get-Item "Cert:\CurrentUser\My\$thumbprint").HasPrivateKey) {
    throw 'The key did not go back into the certificate store'
  }
} catch {
  # Nothing half-made is kept: no key in the store means a re-run starts clean.
  Remove-Item "Cert:\CurrentUser\My\$thumbprint" -DeleteKey -ErrorAction SilentlyContinue
  Write-Host 'Failed; the new certificate was removed again. Some of the four GitHub secrets may'
  Write-Host 'already hold it, so run this again (with -Force if asked) before the next release.'
  throw
} finally {
  if ($pfxBytes) { [Array]::Clear($pfxBytes, 0, $pfxBytes.Length) }
  Remove-Variable password, b64, pfxBytes -ErrorAction SilentlyContinue
}

# 6. The public certificate, for friends.
New-Item -ItemType Directory -Force $folder | Out-Null
Export-Certificate -Cert (Get-Item "Cert:\CurrentUser\My\$thumbprint") -FilePath $cer -Type CERT | Out-Null

# With -Force: the replaced certificate's copies go.
if ($Force) {
  foreach ($old in $existing) {
    if ($old.Thumbprint -ne $thumbprint) { Remove-Item "Cert:\CurrentUser\My\$($old.Thumbprint)" -DeleteKey }
  }
  $oldFiles | ForEach-Object { Remove-Item -Force $_ }
}

Write-Host ''
Write-Host "Thumbprint:          $thumbprint   (valid until $($cert.NotAfter.ToString('yyyy-MM-dd')))"
Write-Host "Public certificate:  $cer"
Write-Host "GitHub secrets set:  WINDOWS_CERT_PFX, WINDOWS_CERT_PASSWORD, MAC_CERT_P12, MAC_CERT_PASSWORD on $Repo"
Write-Host 'The private key is in Cert:\CurrentUser\My (non-exportable); no pfx or password file was kept.'
Write-Host 'Send friends the thumbprint above by a different route than the download, so they can check it.'
