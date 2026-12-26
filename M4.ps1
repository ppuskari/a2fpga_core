#requires -Version 5.1
<#
.SYNOPSIS
  Clean M4 BL616 Stage2 build on Windows PowerShell. Programming disabled pending review.
.DESCRIPTION
  SDK and compiler paths are discovered beside the isolated M4 checkout; FPGA SRAM must be programmed separately.
  Only the BL616 Stage2 address (0x40000) can be programmed by this wrapper.
  Stage1, FPGA flash and saved A3 audio config are not modified.

  Flash intentionally bypasses the programmer's post-reboot USB enumeration
  check, which can report PARTIAL before signed Stage1 chains to Stage2.
  A confirmed flash write is NOT the same as byte-for-byte readback.
  Explicit VerifyReadback is separately available, and can fail on some
  Bouffalo tool configurations without establishing a failed flash write.
.EXAMPLE
  .\M4.ps1 Build
  .\M4.ps1 CheckRuntime
.EXAMPLE
  .\M4.ps1 Build -DevRoot 'D:\AppleIIgsDev_02'
#>
[CmdletBinding()]
param(
    [Parameter(Position=0)]
    [ValidateSet('Help','SourceState','Build','Detect','Flash','BuildFlash','CheckRuntime','VerifyReadback')]
    [string] $Action='Help',
    [string] $DevRoot='',
    [string] $SdkRoot='',
    [string] $ToolchainBin='',
    [ValidateRange(1,32)][int] $Jobs=4,
    [ValidateRange(9600,2000000)][int] $BaudRate=500000,
    [string] $Port='',
    [switch] $VerboseFlash
)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'

$requiredBranches=@('petar/m4-upstream-enhanced-integration-20261125','petar/m4-instrument-loader-a1','petar/m4-instrument-loader-a2','petar/m4-instrument-a3-native-a2','petar/m4-instrument-a3-sustain-a1','petar/m4-instrument-transparent-a2','petar/m4-instrument-trace-a1','petar/m4-instrument-trace-a2','petar/m4-instrument-128k-a1','petar/m4-instrument-128k-a2-80col','petar/m4-mockingboard-production','petar/m7-upstream-reliability-a1','petar/m7-upstream-reliability-a2','petar/m7-upstream-reliability-a3','petar/m7-ftp-a1','petar/m7-ftp-a2','petar/m8-videx-a1','petar/m8-split-slots-a2','petar/m8-split-slots-a2r1-lean','petar/m8-split-slots-a2r2-heap','petar/m8-split-slots-a2r3-heap-diag','petar/m8-split-slots-a2r4-packed-picker','petar/m8-split-slots-a2r5-wram','petar/m8-split-slots-a2r6-net-diag','petar/m8-split-slots-a2r7-net-memory','petar/m4-instrument-128k-a3-turbo2k','petar/m8-smm2-shared-sdram-a1','petar/m8-smm-stream-a1','petar/m6d-direct-ntp-a1','petar/m6d-direct-picker-a2','petar/m6d-direct-preflight-a3','petar/m6d-resident-copy-a4','petar/m6d-resident-copy-a4r2','petar/m6d-spi-rate-a4r3','petar/m6d-concurrency-a4r4','petar/m6d-read-diag-a4r5','petar/m6d-storage-qos-a4r6','petar/m6d-stack-hardening-a4r6a','petar/m7-ntp-eight-resident-a1','petar/m9-a2xbus-a1','petar/m9-a2xbus-radio-a1','petar/m9-external-beta1-unified','petar/m10-a2radio-a1','petar/m10-a2radio-a2','petar/m10-a2radio-a3','petar/m10-a2radio-a5r2','petar/m10-a2audio-a7','petar/m10-a2audio-a7r1','petar/m10-a2audio-a7r2','petar/m10-a2audio-a7r3','petar/m10-a2audio-a7r5-vdiag','petar/m10-a2audio-a7r5-vdiag-gs','petar/m10-a2audio-a7r5-vdiag-gs-lite','petar/m10-a2audio-a7r5-vdiag-gs-micro','petar/m10-a2audio-a7r6-catalog','petar/m12-integrated-r9b6-r6r1-m11a2','petar/a2fpga-gs-profile')
$root=$PSScriptRoot
$board=Join-Path $root 'boards\a2n20v2-Enhanced\src\a2n20_bl616'
$hostDir=Join-Path $board 'firmware_host'
$programmer=Join-Path $board 'tools\a2n20-mcu-program'
$buildDir=Join-Path $hostDir 'build\build_out'
$firmware=Join-Path $buildDir 'a2n20_bl616_host_bl616.bin'
$manifest=Join-Path $buildDir 'm4-stage2-build.json'
# Some Gowin-generated FPGA files are tracked by legacy project history.
# Those files change during synthesis/P&R and must not invalidate a BL616
# Stage2 manifest: they are NOT inputs to the firmware_host compilation.
# Keep all actual tracked sources covered, including firmware_host/, shared
# firmware/, M4.ps1, and the rest of the repository.
# The Stage2 .bin itself is independently SHA256-checked at build/flash time.
$generatedBinaryPath='boards/a2n20v2-Enhanced/src/a2n20_bl616/firmware_host/build/build_out/a2n20_bl616_host_bl616.bin'
$firmwareSourcePathspecs=@(
    '.'
    ':(exclude)boards/a2n20v2-Enhanced/src/a2n20_bl616/firmware_host/build/**'
    ':(exclude)boards/a2n20v2-Enhanced/hdl/datetime.svh'
    ':(exclude)boards/a2n20v2-Enhanced/impl/pnr/**'
    ':(exclude)boards/a2n20v2-Enhanced/impl/project_process_config.json'
    ':(exclude)boards/a2n20v2-Enhanced/impl/a2n20v2_enhanced_process_config.json'
)

function Fail([string] $message) { throw $message }

function Show-Help {
    Write-Host ''
    Write-Host 'M4 BL616 - Windows PowerShell single-command helper' -ForegroundColor Cyan
    Write-Host '  .\M4.ps1 SourceState    Show tracked changes and source fingerprint'
    Write-Host '  .\M4.ps1 Build          Configure SDK/compiler and compile MCU Stage2'
    Write-Host '  .\M4.ps1 Detect         Show connected board, without programming'
    Write-Host '  .\M4.ps1 Flash          Disabled for initial integration'
    Write-Host '  .\M4.ps1 BuildFlash     Disabled for initial integration'
    Write-Host '  .\M4.ps1 CheckRuntime  Check USB enumeration after normal reboot'
    Write-Host '  .\M4.ps1 VerifyReadback  Optional byte-for-byte Stage2 readback'
    Write-Host ''
    Write-Host 'Defaults: SDK and compiler under checkout parent (AppleIIgsDev_02).'
    Write-Host 'Overrides: -DevRoot, -SdkRoot, -ToolchainBin, -Jobs, -Port, -BaudRate.'
    Write-Host ''
    Write-Warning 'Programming is disabled for this integration phase.'
    Write-Warning 'CheckRuntime detects USB; only MOD OSD confirms M3 PCM512 + bytewise SDRAM + 2KiB windows.'
    Write-Host ''
}

function Require-Executable([string] $name) {
    if(-not (Get-Command $name -ErrorAction SilentlyContinue)) {
        Fail "Executable '$name' not found on PATH."
    }
}

function Assert-M4-Checkout {
    Require-Executable 'git'
    if(-not (Test-Path -LiteralPath $programmer -PathType Leaf)) {
        Fail "Cannot locate BL616 programmer: $programmer"
    }
    $current=(& git -C $root branch --show-current | Out-String).Trim()
    if($LASTEXITCODE -ne 0 -or $current -notin $requiredBranches) {
        Fail "Wrong repository branch '$current'. Only approved isolated M4 branches may build."
    }
}

function Current-Commit {
    $sha=(& git -C $root rev-parse HEAD | Out-String).Trim()
    if($LASTEXITCODE -ne 0 -or $sha -notmatch '^[a-fA-F0-9]{40}$') {
        Fail 'Could not determine Git HEAD commit.'
    }
    return $sha
}

function Get-Tracked-Source-Fingerprint {
    # A modified checkout is allowed, but its actual source diff MUST be
    # identical at compile time and at flash time. Do not discard edits.
    # HEAD includes both staged and unstaged tracked changes (unlike git diff alone).
    $lines=@(& git -C $root diff --no-ext-diff --no-color --binary HEAD -- @firmwareSourcePathspecs)
    if($LASTEXITCODE -ne 0) {
        Fail 'Could not compute tracked source diff against HEAD.'
    }
    $content=[string]::Join("`n",[string[]]$lines)+"`nM4 helper SHA256: "+(Get-FileHash -LiteralPath $PSCommandPath -Algorithm SHA256).Hash
    $bytes=[Text.Encoding]::UTF8.GetBytes($content)
    $sha=[Security.Cryptography.SHA256]::Create()
    try {
        return ([BitConverter]::ToString($sha.ComputeHash($bytes))).Replace('-','')
    } finally {
        $sha.Dispose()
    }
}

function Show-Tracked-Source-State {
    Assert-M4-Checkout
    $changes=@(& git -C $root status --short --untracked-files=no -- @firmwareSourcePathspecs)
    if($LASTEXITCODE -ne 0) {
        Fail 'Unable to examine tracked Git changes.'
    }
    $changed=@($changes | Where-Object { $_ -and $_.Trim() })
    if($changed.Count -gt 0) {
        Write-Warning "Found $($changed.Count) locally modified tracked file(s)."
        foreach($change in $changed) {
            Write-Host "  $change"
        }
        Write-Warning 'Local changes will be included in the build; no edits will be discarded.'
    } else {
        Write-Host 'Git tracked files are clean.'
    }
    $fingerprint=Get-Tracked-Source-Fingerprint
    Write-Host "Source diff SHA256: $fingerprint"
    Write-Host 'Gowin-generated FPGA outputs are excluded; firmware binary SHA256 is independently checked.'
    return $fingerprint
}

function Configure-Toolchain {
    $parent=$DevRoot
    if(-not $parent) { $parent=Split-Path -Parent $root }
    $sdk=$SdkRoot
    if(-not $sdk) { $sdk=Join-Path $parent 'bouffalo_sdk' }
    $gcc=$ToolchainBin
    if(-not $gcc) {
        $gcc=Join-Path $parent 'bouffalo_tools\xuantie\xuantie-gcc-riscv-v2.10.2-windows-x86_64\bin'
    }
    if(-not (Test-Path -LiteralPath $sdk -PathType Container)) {
        Fail "Bouffalo SDK missing: $sdk. Use -SdkRoot PATH."
    }
    if(-not (Test-Path -LiteralPath $gcc -PathType Container)) {
        Fail "RISC-V toolchain missing: $gcc. Use -ToolchainBin PATH."
    }
    $env:BL_SDK_BASE=(Resolve-Path -LiteralPath $sdk).Path
    $env:PATH=(Join-Path $env:BL_SDK_BASE 'tools\make')+[IO.Path]::PathSeparator+
              (Join-Path $env:BL_SDK_BASE 'tools\cmake\bin')+[IO.Path]::PathSeparator+
              $gcc+[IO.Path]::PathSeparator+$env:PATH
    Require-Executable 'make'
    Require-Executable 'cmake'
    Require-Executable 'riscv64-unknown-elf-gcc'
    Write-Host "SDK: $env:BL_SDK_BASE"
    Write-Host "Toolchain: $gcc"
}

function Get-Verified-Binary-Hash {
    if(-not (Test-Path -LiteralPath $firmware -PathType Leaf)) {
        Fail "Stage2 binary not found: $firmware. Run .\M4.ps1 Build first."
    }
    $bytes=[IO.File]::ReadAllBytes($firmware)
    if($bytes.Length -lt 65536) {
        Fail "Stage2 binary is unexpectedly small: $($bytes.Length) bytes."
    }
    $txt=[Text.Encoding]::ASCII.GetString($bytes)
    foreach($marker in @('PCM RMAX=','MOD SMP CACHE=8x','MOD SMP WIN=4x2048B','MOD LOG=QUIET1HZ','MOD JUKE=STARTFILE','M2 FAT REPLY=YES','MOD MCU CACHE=','MOD SPI=PCM512 SDRAM=BYTE','M3 SD BURST FPGA=')) {
        if(-not $txt.Contains($marker)) {
            Fail "Expected M3 diagnostic '$marker' absent from Stage2 binary."
        }
    }
    # Retain the validated M3 catalog diagnostics in the merged M4 build.
    foreach($marker in @('M2 CAT: CHUNKS=', 'MCU JUKE: DIRS=%u DIRBYTES=%uB FALLBACK=%u')) {
        if(-not $txt.Contains($marker)) {
            Fail "Expected compact dual-catalog firmware marker '$marker' absent. Inspect merged source and build log."
        }
    }
    if((& git -C $root branch --show-current | Out-String).Trim() -in @('petar/m8-smm2-shared-sdram-a1','petar/m8-smm-stream-a1','petar/m6d-direct-ntp-a1','petar/m6d-direct-picker-a2','petar/m6d-direct-preflight-a3','petar/m6d-resident-copy-a4','petar/m6d-resident-copy-a4r2','petar/m6d-spi-rate-a4r3','petar/m6d-concurrency-a4r4','petar/m6d-read-diag-a4r5','petar/m6d-storage-qos-a4r6','petar/m6d-stack-hardening-a4r6a','petar/m7-ntp-eight-resident-a1','petar/m9-a2xbus-a1','petar/m9-a2xbus-radio-a1','petar/m9-external-beta1-unified','petar/m10-a2radio-a1','petar/m10-a2radio-a2','petar/m10-a2radio-a3','petar/m10-a2radio-a5r2','petar/m10-a2audio-a7','petar/m10-a2audio-a7r1','petar/m10-a2audio-a7r2','petar/m10-a2audio-a7r3','petar/m10-a2audio-a7r5-vdiag','petar/m10-a2audio-a7r5-vdiag-gs','petar/m10-a2audio-a7r5-vdiag-gs-lite','petar/m10-a2audio-a7r5-vdiag-gs-micro','petar/m10-a2audio-a7r6-catalog','petar/m12-integrated-r9b6-r6r1-m11a2','petar/a2fpga-gs-profile')) {
        foreach($marker in @('SMM T=','SMM NTP BEGIN','SMM NTP VERIFIED')) {
            if(-not $txt.Contains($marker)) { Fail "Expected SMM diagnostic '$marker' absent from Stage2." }
        }
    }
    if((& git -C $root branch --show-current | Out-String).Trim() -in @('petar/m9-a2xbus-a1','petar/m9-a2xbus-radio-a1','petar/m9-external-beta1-unified','petar/m10-a2radio-a1','petar/m10-a2radio-a2','petar/m10-a2radio-a3','petar/m10-a2radio-a5r2','petar/m10-a2audio-a7','petar/m10-a2audio-a7r1','petar/m10-a2audio-a7r2','petar/m10-a2audio-a7r3','petar/m10-a2audio-a7r5-vdiag','petar/m10-a2audio-a7r5-vdiag-gs','petar/m10-a2audio-a7r5-vdiag-gs-lite','petar/m10-a2audio-a7r5-vdiag-gs-micro','petar/m10-a2audio-a7r6-catalog','petar/m12-integrated-r9b6-r6r1-m11a2','petar/a2fpga-gs-profile')) {
        foreach($marker in @('AXB A1.2','AXB HELLO OK','AXB ECHO')) {
            if(-not $txt.Contains($marker)) { Fail "Expected A2XBus diagnostic '$marker' absent from Stage2." }
        }
    }
    if((& git -C $root branch --show-current | Out-String).Trim() -in @('petar/m9-a2xbus-radio-a1','petar/m9-external-beta1-unified','petar/m10-a2radio-a1','petar/m10-a2radio-a2','petar/m10-a2radio-a3','petar/m10-a2radio-a5r2','petar/m10-a2audio-a7','petar/m10-a2audio-a7r1','petar/m10-a2audio-a7r2','petar/m10-a2audio-a7r3','petar/m10-a2audio-a7r5-vdiag','petar/m10-a2audio-a7r5-vdiag-gs','petar/m10-a2audio-a7r5-vdiag-gs-lite','petar/m10-a2audio-a7r5-vdiag-gs-micro','petar/m10-a2audio-a7r6-catalog','petar/m12-integrated-r9b6-r6r1-m11a2','petar/a2fpga-gs-profile')) {
        foreach($marker in @('AXR A1','AXR OPEN 44100','AXR PLAY PREFILL')) {
            if(-not $txt.Contains($marker)) { Fail "Expected A2XBus radio marker '$marker' absent from Stage2." }
        }
    }
    if((& git -C $root branch --show-current | Out-String).Trim() -in @('petar/m10-a2radio-a5r2','petar/m10-a2audio-a7','petar/m10-a2audio-a7r1','petar/m10-a2audio-a7r2','petar/m10-a2audio-a7r3','petar/m10-a2audio-a7r5-vdiag','petar/m10-a2audio-a7r5-vdiag-gs','petar/m10-a2audio-a7r5-vdiag-gs-lite','petar/m10-a2audio-a7r5-vdiag-gs-micro','petar/m10-a2audio-a7r6-catalog','petar/m12-integrated-r9b6-r6r1-m11a2','petar/a2fpga-gs-profile')) {
        foreach($marker in @('AXR A1 A5R2 DIAG','AXRB N=','AXP RTT=','AXP MODE=','A5R2 ROUTE UDP','A5R2 ROUTE POLL ON')) {
            if(-not $txt.Contains($marker)) { Fail "Expected A5R2 diagnostic marker '$marker' absent from Stage2." }
        }
    }
    if((& git -C $root branch --show-current | Out-String).Trim() -in @('petar/m10-a2audio-a7','petar/m10-a2audio-a7r1','petar/m10-a2audio-a7r2','petar/m10-a2audio-a7r3','petar/m10-a2audio-a7r5-vdiag','petar/m10-a2audio-a7r5-vdiag-gs','petar/m10-a2audio-a7r5-vdiag-gs-lite','petar/m10-a2audio-a7r5-vdiag-gs-micro','petar/m10-a2audio-a7r6-catalog','petar/m12-integrated-r9b6-r6r1-m11a2','petar/a2fpga-gs-profile')) {
        foreach($marker in @('AXPUB OPEN A7','AXPUB FPGA AC V1 REQUIRED','AXPUB SPI CRC RETRY BYTEWISE')) {
            if(-not $txt.Contains($marker)){Fail "Expected A7 publisher marker '$marker' absent from Stage2."}
        }
    }
    if((& git -C $root branch --show-current | Out-String).Trim() -in @('petar/m10-a2audio-a7r1','petar/m10-a2audio-a7r2','petar/m10-a2audio-a7r3','petar/m10-a2audio-a7r5-vdiag','petar/m10-a2audio-a7r5-vdiag-gs','petar/m10-a2audio-a7r5-vdiag-gs-lite','petar/m10-a2audio-a7r5-vdiag-gs-micro','petar/m10-a2audio-a7r6-catalog','petar/m12-integrated-r9b6-r6r1-m11a2','petar/a2fpga-gs-profile')) {
        $pubMarker=if((& git -C $root branch --show-current | Out-String).Trim() -in @('petar/m10-a2audio-a7r2','petar/m10-a2audio-a7r3','petar/m10-a2audio-a7r5-vdiag','petar/m10-a2audio-a7r5-vdiag-gs','petar/m10-a2audio-a7r5-vdiag-gs-lite','petar/m10-a2audio-a7r5-vdiag-gs-micro','petar/m10-a2audio-a7r6-catalog','petar/m12-integrated-r9b6-r6r1-m11a2','petar/a2fpga-gs-profile')){'AXPUB OPEN A7R2'}else{'AXPUB OPEN A7R1'}
        foreach($marker in @($pubMarker,'AXPUB RECONNECT','SMM R1 LAB START','SMM R1 FULL PREFIX')) {
            if(-not $txt.Contains($marker)){Fail "Expected A7R1 diagnostic marker '$marker' absent from Stage2."}
        }
    }
    if((& git -C $root branch --show-current | Out-String).Trim() -in @('petar/m10-a2audio-a7r3','petar/m10-a2audio-a7r5-vdiag','petar/m10-a2audio-a7r5-vdiag-gs','petar/m10-a2audio-a7r5-vdiag-gs-lite','petar/m10-a2audio-a7r5-vdiag-gs-micro','petar/m10-a2audio-a7r6-catalog','petar/m12-integrated-r9b6-r6r1-m11a2','petar/a2fpga-gs-profile')) {
        foreach($marker in @('NTP R7 AUTO GUARD ACTIVE','MOD R7 JUKE PAUSED TRACK','MOD R7 RESTAGE SAME')) {
            if(-not $txt.Contains($marker)){Fail "Expected A7R3 recovery marker '$marker' absent from Stage2."}
        }
    }
    if((& git -C $root branch --show-current | Out-String).Trim() -in @('petar/m10-a2audio-a7r5-vdiag','petar/m10-a2audio-a7r5-vdiag-gs','petar/m10-a2audio-a7r5-vdiag-gs-lite','petar/m10-a2audio-a7r5-vdiag-gs-micro','petar/m10-a2audio-a7r6-catalog','petar/m12-integrated-r9b6-r6r1-m11a2','petar/a2fpga-gs-profile')) {
        if(-not $txt.Contains('VDIAG FPGA V1 REQUIRED')) { Fail 'VDIAG firmware marker missing.' }
    }
    if((& git -C $root branch --show-current | Out-String).Trim() -eq 'petar/a2fpga-gs-profile' -and
       -not $txt.Contains('GS1 NO VIDEX / SSC')) { Fail 'Wrong Stage2 profile.' }
    return (Get-FileHash -LiteralPath $firmware -Algorithm SHA256).Hash
}

function Assert-Built-Manifest {
    Assert-M4-Checkout
    $sourceHash=Show-Tracked-Source-State
    $hash=Get-Verified-Binary-Hash
    if(-not (Test-Path -LiteralPath $manifest -PathType Leaf)) {
        Fail 'Build manifest absent: run .\M4.ps1 Build before Flash.'
    }
    $record=Get-Content -LiteralPath $manifest -Raw | ConvertFrom-Json
    $head=Current-Commit
    $current=(& git -C $root branch --show-current | Out-String).Trim()
    if([string]$record.branch -ne $current -or
       [string]$record.commit -ne $head -or
       [string]$record.sha256 -ne $hash -or
       [string]$record.sourceDiffSha256 -ne $sourceHash -or
       [string]$record.binary -ne $firmware) {
        Fail 'Firmware or repository has changed since Build. Rebuild before Flash.'
    }
    Write-Host "Stage2: $firmware" -ForegroundColor Cyan
    Write-Host "SHA256: $hash"
    Write-Host "Commit: $head"
}

function Build-Stage2 {
    Assert-M4-Checkout
    $unmerged=@(& git -C $root diff --name-only --diff-filter=U)
    if($LASTEXITCODE -ne 0 -or $unmerged.Count -ne 0) { Fail 'Unresolved Git merge conflicts or Git failure.' }
    $sourceBefore=Show-Tracked-Source-State
    if((& git -C $root branch --show-current | Out-String).Trim() -in @('petar/m10-a2radio-a5r2','petar/m10-a2audio-a7','petar/m10-a2audio-a7r1','petar/m10-a2audio-a7r2','petar/m10-a2audio-a7r3','petar/m10-a2audio-a7r5-vdiag','petar/m10-a2audio-a7r5-vdiag-gs','petar/m10-a2audio-a7r5-vdiag-gs-lite','petar/m10-a2audio-a7r5-vdiag-gs-micro','petar/m10-a2audio-a7r6-catalog','petar/m12-integrated-r9b6-r6r1-m11a2')) {
        if($env:A2XBUS_REMOTE_ROUTE -ne '1' -or -not $env:A2XBUS_RADIO_IP -or $env:A2XBUS_RADIO_IP -eq '0.0.0.0') { Fail 'A5R2 requires A2XBUS_REMOTE_ROUTE=1 and fixed A2XBUS_RADIO_IP before Build.' }
    }
    if((& git -C $root branch --show-current | Out-String).Trim() -in @('petar/m10-a2audio-a7','petar/m10-a2audio-a7r1','petar/m10-a2audio-a7r2','petar/m10-a2audio-a7r3','petar/m10-a2audio-a7r5-vdiag','petar/m10-a2audio-a7r5-vdiag-gs','petar/m10-a2audio-a7r5-vdiag-gs-lite','petar/m10-a2audio-a7r5-vdiag-gs-micro','petar/m10-a2audio-a7r6-catalog','petar/m12-integrated-r9b6-r6r1-m11a2')) {
        if(-not $env:A2XBUS_PUBLISH_IP -or $env:A2XBUS_PUBLISH_IP -eq '0.0.0.0'){Fail 'A7 requires explicit fixed A2XBUS_PUBLISH_IP.'}
    }
    $gsProfile=((& git -C $root branch --show-current | Out-String).Trim() -eq 'petar/a2fpga-gs-profile')
    if($gsProfile -and ($env:A2XBUS_SERVER_IP -or $env:A2XBUS_RADIO_IP -or $env:A2XBUS_PUBLISH_IP)) {
        if(-not $env:A2XBUS_RADIO_IP -or $env:A2XBUS_RADIO_IP -eq '0.0.0.0' -or
           -not $env:A2XBUS_PUBLISH_IP -or $env:A2XBUS_PUBLISH_IP -eq '0.0.0.0') {
            Fail 'GS1 requires explicit radio and publish IPs or all three IP variables unset for A2XBUS.TXT.'
        }
    }
    Configure-Toolchain
    if(-not (Test-Path -LiteralPath $hostDir -PathType Container)) {
        Fail "firmware_host project missing: $hostDir"
    }
    # Archive the entire generated build tree outside the worktree.
    # This forces CMake and make to regenerate everything from merged sources.
    $oldBuild=Join-Path $hostDir 'build'
    if(Test-Path -LiteralPath $oldBuild) {
        $archiveRoot=Join-Path (Split-Path -Parent $root) 'M4-MCU-Previous-Builds'
        New-Item -ItemType Directory -Path $archiveRoot -Force | Out-Null
        $archive=Join-Path $archiveRoot ((Get-Date -Format 'yyyyMMdd-HHmmss-fff')+'-'+[guid]::NewGuid().ToString('N'))
        Move-Item -LiteralPath $oldBuild -Destination $archive
        Write-Host "Previous generated build archived: $archive"
    }
    if(Test-Path -LiteralPath $firmware) { Fail 'Old Stage2 binary still exists.' }
    $savedProfile=$env:A2FPGA_GS_PROFILE
    Push-Location $hostDir
    try {
        $env:A2FPGA_GS_PROFILE=if($gsProfile){'1'}else{'0'}
        & make "-j$Jobs" "CHIP=bl616" "BOARD=bl616dk"
        if($LASTEXITCODE -ne 0) {
            Fail "BL616 compiler returned $LASTEXITCODE - nothing flashed."
        }
    } finally {
        $env:A2FPGA_GS_PROFILE=$savedProfile
        Pop-Location
    }
    # Read-only linker audit: keep the generated map, never modify SDK linker files.
    if((& git -C $root branch --show-current | Out-String).Trim() -in @('petar/m8-split-slots-a2r5-wram','petar/m8-split-slots-a2r6-net-diag','petar/m8-split-slots-a2r7-net-memory')) {
        $maps=@(Get-ChildItem -LiteralPath (Join-Path $hostDir 'build') -Filter '*.map' -File -Recurse)
        foreach($map in $maps) {
            Write-Host "Network/heap linker map: $($map.FullName)"
            Select-String -LiteralPath $map.FullName -Pattern '^\s*(ram_wifi\s+0x|wifi_bss\s+0x|\.wifi_bss\s+0x|.*\b_heap_wifi_(start|size)\b|.*\b__Heap(Base|Limit)\b)' -Context 0,2 | ForEach-Object { Write-Host $_.ToString() }
        }
        if($maps.Count -eq 0) { Write-Warning 'No linker map found; runtime pool telemetry is still available.' }
    }
    $hash=Get-Verified-Binary-Hash
    $sourceAfter=Get-Tracked-Source-Fingerprint
    if($sourceBefore -ne $sourceAfter) {
        Fail 'Tracked source inputs changed DURING compilation; run SourceState to inspect changes before retrying.'
    }
    $record=[ordered]@{
        branch=(& git -C $root branch --show-current | Out-String).Trim()
        commit=(Current-Commit)
        sha256=$hash
        sourceDiffSha256=$sourceAfter
        binary=$firmware
        length=(Get-Item -LiteralPath $firmware).Length
        timestampUtc=(Get-Date).ToUniversalTime().ToString('o')
        readbackVerified=$false
    }
    if($record.branch -eq 'petar/m8-split-slots-a2r7-net-memory') {
        $profileLine=@(Get-ChildItem -LiteralPath (Join-Path $hostDir 'build') -Filter 'CMakeCache.txt' -File -Recurse | Select-String -Pattern '^A2_NET_PROFILE:STRING=(BASELINE|HEAP_ONLY|TUNED)$')
        if($profileLine.Count -ne 1) { Fail 'A2R7 network profile missing or ambiguous in generated CMake cache.' }
        $record['networkProfile']=($profileLine[0].Line -split '=',2)[1]
        Write-Host "A2R7 network profile: $($record.networkProfile)"
    }
    if($record.branch -in @('petar/m9-a2xbus-a1','petar/m9-a2xbus-radio-a1','petar/m9-external-beta1-unified','petar/m10-a2radio-a1','petar/m10-a2radio-a2','petar/m10-a2radio-a3','petar/m10-a2radio-a5r2','petar/m10-a2audio-a7','petar/m10-a2audio-a7r1','petar/m10-a2audio-a7r2','petar/m10-a2audio-a7r3','petar/m10-a2audio-a7r5-vdiag','petar/m10-a2audio-a7r5-vdiag-gs','petar/m10-a2audio-a7r5-vdiag-gs-lite','petar/m10-a2audio-a7r5-vdiag-gs-micro','petar/m10-a2audio-a7r6-catalog','petar/m12-integrated-r9b6-r6r1-m11a2','petar/a2fpga-gs-profile')) {
        $record['a2xbusEndpoint']=if($env:A2XBUS_SERVER_IP){$env:A2XBUS_SERVER_IP}else{'0.0.0.0'}
        $record['a2xbusPort']=if($env:A2XBUS_SERVER_PORT){$env:A2XBUS_SERVER_PORT}else{'48721'}
    }
    if($record.branch -in @('petar/m9-a2xbus-radio-a1','petar/m9-external-beta1-unified','petar/m10-a2radio-a1','petar/m10-a2radio-a2','petar/m10-a2radio-a3','petar/m10-a2radio-a5r2','petar/m10-a2audio-a7','petar/m10-a2audio-a7r1','petar/m10-a2audio-a7r2','petar/m10-a2audio-a7r3','petar/m10-a2audio-a7r5-vdiag','petar/m10-a2audio-a7r5-vdiag-gs','petar/m10-a2audio-a7r5-vdiag-gs-lite','petar/m10-a2audio-a7r5-vdiag-gs-micro','petar/m10-a2audio-a7r6-catalog','petar/m12-integrated-r9b6-r6r1-m11a2','petar/a2fpga-gs-profile')) {
        $record['radioEndpoint']=if($env:A2XBUS_RADIO_IP){$env:A2XBUS_RADIO_IP}else{$record['a2xbusEndpoint']}
        $record['radioPort']=if($env:A2XBUS_RADIO_PORT){$env:A2XBUS_RADIO_PORT}else{'48722'}
    }
    if($record.branch -in @('petar/m10-a2radio-a5r2','petar/m10-a2audio-a7','petar/m10-a2audio-a7r1','petar/m10-a2audio-a7r2','petar/m10-a2audio-a7r3','petar/m10-a2audio-a7r5-vdiag','petar/m10-a2audio-a7r5-vdiag-gs','petar/m10-a2audio-a7r5-vdiag-gs-lite','petar/m10-a2audio-a7r5-vdiag-gs-micro','petar/m10-a2audio-a7r6-catalog','petar/m12-integrated-r9b6-r6r1-m11a2','petar/a2fpga-gs-profile')) { $record['remoteRoute']=$env:A2XBUS_REMOTE_ROUTE }
    if($record.branch -in @('petar/m10-a2audio-a7','petar/m10-a2audio-a7r1','petar/m10-a2audio-a7r2','petar/m10-a2audio-a7r3','petar/m10-a2audio-a7r5-vdiag','petar/m10-a2audio-a7r5-vdiag-gs','petar/m10-a2audio-a7r5-vdiag-gs-lite','petar/m10-a2audio-a7r5-vdiag-gs-micro','petar/m10-a2audio-a7r6-catalog','petar/m12-integrated-r9b6-r6r1-m11a2','petar/a2fpga-gs-profile')) {
        $record['publishEndpoint']=$env:A2XBUS_PUBLISH_IP
        $record['publishPort']=if($env:A2XBUS_PUBLISH_PORT){$env:A2XBUS_PUBLISH_PORT}else{'48725'}
    }
    if($gsProfile) {
        $record['remoteRoute']='1'
        $record['profile']='GS1'
        if(-not $env:A2XBUS_RADIO_IP) {
            foreach($field in @('a2xbusEndpoint','radioEndpoint','publishEndpoint')) { $record[$field]='A2XBUS.TXT' }
        }
    }
    $record | ConvertTo-Json | Set-Content -LiteralPath $manifest -Encoding UTF8
    Write-Host "SHA256: $hash"
    Write-Host "Manifest: $manifest"
    Write-Host "Length: $($record.length) bytes"
    Write-Host ''
    Write-Host 'BL616 Stage2 build succeeded. SHA256 manifest saved.' -ForegroundColor Green
    Write-Host "Firmware: $firmware"
    Write-Host 'Next: review build log and manifest; programming is disabled for this integration phase.'
}

function Invoke-Programmer([string[]]$arguments) {
    Require-Executable 'py'
    & py -3 $programmer @arguments
    $status=$LASTEXITCODE
    if($status -ne 0) {
        Fail "MCU programmer returned exit code $status. Inspect its output."
    }
}

function Detect-Device {
    Assert-M4-Checkout
    Invoke-Programmer -arguments @('--detect')
    Write-Host 'Note: USB identification alone does not prove M3 Stage2 is running.'
}

function Flash-Stage2 {
    Fail 'M4 initial integration: programming is disabled pending firmware and protocol review.'
}

function Check-Runtime {
    Assert-M4-Checkout
    Write-Host 'Checking USB identity after normal power-on (no UPDATE)...'
    Invoke-Programmer -arguments @('--detect')
    Write-Host ''
    Write-Warning 'Stage1 may enumerate before Stage2 chain-loads. PARTIAL is not proof of bad flash.'
    Write-Host 'Wait until the normal MCU menu appears; verify M3 cache sizes on the MOD OSD.'
    Write-Host 'This does not byte-verify the flash contents.'
}

function Verify-Readback {
    Assert-Built-Manifest
    Write-Warning 'Optional diagnostic only. The Bouffalo readback path may fail even after a working Stage2 write.'
    Write-Host 'Place BL616 into UPDATE/BootROM mode for the readback.'
    $answer=Read-Host 'To read and compare Stage2 (without writing), type READBACK'
    if($answer -cne 'READBACK') {
        Fail 'Readback cancelled.'
    }
    $verifyArgs=@('--firmware',$firmware,'--addr','0x40000','--verify-flash',
                  '--baudrate',[string]$BaudRate)
    if($Port) { $verifyArgs+=@('--port',$Port) }
    if($VerboseFlash) { $verifyArgs+='--verbose' }
    try {
        Invoke-Programmer -arguments $verifyArgs
        Write-Host 'Stage2 bytes read back and matched the build image.' -ForegroundColor Green
    } catch {
        Write-Warning 'Byte readback NOT verified. This alone does not prove that Stage2 programming failed.'
        throw
    }
}

switch($Action) {
    'Help' { Show-Help }
    'SourceState' { $null=Show-Tracked-Source-State }
    'Build' { Build-Stage2 }
    'Detect' { Detect-Device }
    'Flash' { Flash-Stage2 }
    'BuildFlash' { Fail 'BuildFlash disabled; use Build only.' }
    'CheckRuntime' { Check-Runtime }
    'VerifyReadback' { Verify-Readback }
    default { Show-Help }
}
