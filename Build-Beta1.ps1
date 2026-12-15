#requires -Version 5.1
[CmdletBinding()]
param(
    [string] $DevRoot='C:\AppleIIgsDev_02',
    [string] $GowinCli='',
    [string] $SynthLABDisk='',
    [switch] $Offline,
    [string] $GatewayIP='0.0.0.0',
    [ValidateRange(1,32)][int] $Jobs=4,
    [string] $DiskImage='',
    [string] $OutputDir=''
)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$root=$PSScriptRoot
$branch=(& git -C $root branch --show-current | Out-String).Trim()
if($LASTEXITCODE -ne 0 -or $branch -ne 'petar/m9-external-beta1-unified'){throw "Wrong branch: $branch"}
if(-not $DiskImage){$DiskImage=Join-Path $root 'deployment\M7-A6R4-R5.po'}
$DiskImage=(Resolve-Path -LiteralPath $DiskImage).Path
if((Get-Item -LiteralPath $DiskImage).Length -ne 8388608){throw 'Expected 8 MiB ProDOS image'}
$diskHash=(Get-FileHash -LiteralPath $DiskImage -Algorithm SHA256).Hash.ToLowerInvariant()
if($diskHash -ne '4b9b37be4357f1f3588c44709176d00deca359e490ff3d243124224eb0a26bae'){throw 'Disk differs from pinned R5 volume'}
$commit=(& git -C $root rev-parse HEAD | Out-String).Trim()
if($LASTEXITCODE -ne 0){throw 'Cannot resolve source commit'}
if(-not $OutputDir){$OutputDir=Join-Path $DevRoot ('M9-Beta1-'+(Get-Date -Format yyyyMMdd-HHmmss))}
if(Test-Path -LiteralPath $OutputDir){throw "Output already exists: $OutputDir"}
$ip=$null
if(-not [Net.IPAddress]::TryParse($GatewayIP,[ref]$ip) -or $ip.AddressFamily -ne [Net.Sockets.AddressFamily]::InterNetwork){throw 'GatewayIP must be IPv4'}
$env:A2XBUS_SERVER_IP=$GatewayIP
$env:A2XBUS_SERVER_PORT='48721'
$env:A2XBUS_RADIO_IP=$GatewayIP
$env:A2XBUS_RADIO_PORT='48722'
$fpgaArgs=@{Action='Build'}
if($GowinCli){$fpgaArgs.GowinCli=$GowinCli}
if($SynthLABDisk){$fpgaArgs.SynthLABDisk=$SynthLABDisk}
if($Offline){$fpgaArgs.Offline=$true}
& (Join-Path $root 'Build-M4-FPGA.ps1') @fpgaArgs
if($LASTEXITCODE -ne 0){throw 'FPGA build failed'}
& (Join-Path $root 'M4.ps1') Build -DevRoot $DevRoot -Jobs $Jobs
if($LASTEXITCODE -ne 0){throw 'MCU build failed'}
$fpga=Join-Path $root 'boards\a2n20v2-Enhanced\impl\pnr\a2n20v2_enhanced_fb.fs'
$hostOut=Join-Path $root 'boards\a2n20v2-Enhanced\src\a2n20_bl616\firmware_host\build\build_out'
$mcu=Join-Path $hostOut 'a2n20_bl616_host_bl616.bin'
$manifest=Join-Path $hostOut 'm4-stage2-build.json'
foreach($file in @($fpga,$mcu,$manifest)){if(-not (Test-Path -LiteralPath $file -PathType Leaf) -or (Get-Item -LiteralPath $file).Length -eq 0){throw "Missing build output: $file"}}
New-Item -ItemType Directory -Path $OutputDir | Out-Null
Copy-Item -LiteralPath $fpga,$mcu,$manifest,$DiskImage -Destination $OutputDir
if((Split-Path -Leaf $DiskImage) -ne 'M7-A6R4-R5.po'){Rename-Item -LiteralPath (Join-Path $OutputDir (Split-Path -Leaf $DiskImage)) -NewName 'M7-A6R4-R5.po'}
Copy-Item -LiteralPath (Join-Path $root 'deployment\BETA1.md') -Destination $OutputDir
Copy-Item -LiteralPath (Join-Path $root 'tools\a2xbus') -Destination $OutputDir -Recurse
@{sourceCommit=$commit;branch=$branch;gatewayIP=$GatewayIP;diskSha256=$diskHash;builtAt=(Get-Date).ToString('o')} | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $OutputDir 'beta1-build.json') -Encoding UTF8
Get-ChildItem -LiteralPath $OutputDir -File -Recurse | Where-Object { $_.Name -ne 'SHA256SUMS.txt' } | ForEach-Object { '{0}  {1}' -f (Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash.ToLowerInvariant(),$_.FullName.Substring((Get-Item -LiteralPath $OutputDir).FullName.Length+1) } | Set-Content -LiteralPath (Join-Path $OutputDir 'SHA256SUMS.txt') -Encoding ASCII
Write-Host "Deployment files: $OutputDir"
Write-Host 'Review Gowin timing and MCU manifest before programming; no programming performed.'
