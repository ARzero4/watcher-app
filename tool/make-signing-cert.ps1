# Run once, by hand, to create Watcher's self-signed code-signing certificate.
#   powershell -ExecutionPolicy Bypass -File tool\make-signing-cert.ps1
#
# Writes to %USERPROFILE%\.watcher-signing (outside the project, never committed):
#   watcher-signing.pfx         certificate + private key, password protected (keep it secret)
#   watcher-signing.pfx.base64  the same, as text, for the WINDOWS_CERT_PFX / MAC_CERT_P12 secrets
#   password.txt                the pfx password, for WINDOWS_CERT_PASSWORD / MAC_CERT_PASSWORD
#   watcher-signing.cer         the public certificate only; shipped with every release so
#                               friends can trust it once
#
# The same certificate signs the Windows and Mac builds. It is exported with TripleDES/SHA1
# protection because macOS's `security import` can't read the newer AES format Windows uses
# by default. The password is never printed.
param([switch]$Force)
$ErrorActionPreference = 'Stop'

$folder = Join-Path $env:USERPROFILE '.watcher-signing'
$pfx = Join-Path $folder 'watcher-signing.pfx'
$cer = Join-Path $folder 'watcher-signing.cer'
$b64 = Join-Path $folder 'watcher-signing.pfx.base64'
$pwFile = Join-Path $folder 'password.txt'

if ((Test-Path $pfx) -and -not $Force) {
  Write-Host "A certificate already exists in $folder. Re-run with -Force to replace it;"
  Write-Host 'friends would then have to trust the new one, so only do that if the old one is lost.'
  exit 1
}
New-Item -ItemType Directory -Force $folder | Out-Null

# 32 random characters from a cryptographic source.
$chars = [char[]]'ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789-_'
$bytes = New-Object byte[] 32
[Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($bytes)
$password = -join ($bytes | ForEach-Object { $chars[$_ % $chars.Length] })
[IO.File]::WriteAllText($pwFile, $password)
$secure = ConvertTo-SecureString $password -AsPlainText -Force
Remove-Variable password

$cert = New-SelfSignedCertificate -Type CodeSigningCert -Subject 'CN=Watcher (ARzero4)' `
  -FriendlyName 'Watcher code signing' -KeyAlgorithm RSA -KeyLength 3072 -HashAlgorithm SHA256 `
  -KeyExportPolicy Exportable -CertStoreLocation 'Cert:\CurrentUser\My' `
  -NotAfter (Get-Date).AddYears(5)

Export-PfxCertificate -Cert $cert -FilePath $pfx -Password $secure `
  -CryptoAlgorithmOption TripleDES_SHA1 | Out-Null
Export-Certificate -Cert $cert -FilePath $cer -Type CERT | Out-Null
[IO.File]::WriteAllText($b64, [Convert]::ToBase64String([IO.File]::ReadAllBytes($pfx)))

# The private key now lives only in the pfx; take it out of this PC's certificate store.
Remove-Item "Cert:\CurrentUser\My\$($cert.Thumbprint)"

Write-Host "Created in ${folder}:"
Write-Host '  watcher-signing.pfx, watcher-signing.pfx.base64, password.txt  (secret)'
Write-Host '  watcher-signing.cer  (public)'
Write-Host "Thumbprint: $($cert.Thumbprint)   valid until $($cert.NotAfter.ToString('yyyy-MM-dd'))"
Write-Host 'Next: add the four GitHub secrets as described in docs/releases.md, then copy the'
Write-Host 'folder somewhere safe (a password manager or an encrypted USB stick).'
