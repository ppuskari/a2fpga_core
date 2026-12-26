#requires -Version 7.0
[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory)][string]$Root,
    [Parameter(Mandatory)][string]$Gateway,
    [switch]$Replace
)
$ErrorActionPreference = 'Stop'
$address = $null
if (-not [Net.IPAddress]::TryParse($Gateway,[ref]$address) -or
    $address.ToString() -cne $Gateway -or
    $Gateway -notmatch '^(10\.|172\.(1[6-9]|2[0-9]|3[01])\.|192\.168\.)') {
    throw 'Enter the A2XBus gateway IPv4 address on your private LAN.'
}
if (-not (Test-Path -LiteralPath $Root -PathType Container)) { throw 'Volume path missing.' }
$file = Join-Path (Get-Item -LiteralPath $Root).FullName 'A2XBUS.TXT'
if ((Test-Path -LiteralPath $file) -and -not $Replace) {
    throw "Existing $file left intact. To change the address use -Replace."
}
if ($PSCmdlet.ShouldProcess($file, "Set GS1 gateway to $Gateway")) {
    [IO.File]::WriteAllText($file, $Gateway + [Environment]::NewLine, [Text.Encoding]::ASCII)
    if ([IO.File]::ReadAllText($file).Trim() -cne $Gateway) { throw 'Readback failed.' }
    Write-Host "Verified $file. Reboot with this FAT volume selected."
}
