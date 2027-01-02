#requires -Version 5.1
<#
.SYNOPSIS
  Clean/reproducible M4 Enhanced Tang Nano 20K build with automatic
  SSI263 and Apple SynthLAB piano ROM preparation.
.DESCRIPTION
  The SSI263 original/derived ROMs are committed. Exact Apple SynthLAB
  PCM is verified/locally extracted from pinned synthLAB.po at build time.
  No zero-filled or substitute instrument ROM is ever silently used.
.EXAMPLE
  .\Build-M4-FPGA.ps1 Prepare
  $GowinCli='C:\Gowin\Gowin_V1.9.11.03_Education_x64\IDE\bin\gw_sh.exe'
  .\Build-M4-FPGA.ps1 Build -GowinCli $GowinCli
  .\Build-M4-FPGA.ps1 Prepare -Offline -SynthLABDisk 'D:\Archive\synthLAB.po'
#>
[CmdletBinding()]
param(
    [Parameter(Position=0)]
    [ValidateSet('Prepare','Check','Script','Synthesize','Build')]
    [string] $Action='Prepare',
    [string] $GowinCli='',
    [string] $SynthLABDisk='',
    [ValidatePattern('^[0-9]{14}$')]
    [string] $BuildStamp,
    [switch] $Offline,
    [ValidateRange(-1,1)]
    [int] $PlaceOption=-1,
    [ValidateRange(-1,2)]
    [int] $RouteOption=-1
)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$root=$PSScriptRoot
# M3 production and its explicit isolated audio experiment may build FPGA.
# All other branches fail closed. This exception exists ONLY on the
# experimental branch; the production M3 helper is not modified.
$branch=(& git -C $root branch --show-current | Out-String).Trim()
$allowedFpgaBranches=@('petar/m13-integrated-r70b','petar/m11-a3-slot4-export','petar/m13-r70b-doc-volume','petar/m13-video-r69-stripes','petar/m13-video-r66-replay','petar/m13-video-r61','petar/m13-video-r5','petar/m13-stripes-r4b','petar/m13-stripes-r4a','petar/m4-upstream-enhanced-integration-20261125','petar/m4-p3-speaker-uthernet2','petar/m4-framebuffer-alpha1','petar/m4-framebuffer-beta1-candidate2','petar/m4-framebuffer-beta1-candidate3','petar/m4-storage-alpha1','petar/m4-storage-alpha1-sdram-opt','petar/m4-storage-alpha1-sdram-opt2','petar/m4-audio-bridge-opt1','petar/m4-piano-pervoice-a1','petar/m4-piano-pervoice-a2','petar/m4-piano-gain-cal-a1','petar/m4-hybrid-audio-a1','petar/m4-instrument-loader-a1','petar/m4-instrument-loader-a2','petar/m4-instrument-a3-native-a1','petar/m4-instrument-a3-native-a2','petar/m4-instrument-a3-native-gain-a1','petar/m4-instrument-a3-sustain-a1','petar/m4-instrument-a3-release-a1','petar/m4-instrument-a3-release-a2','petar/m4-instrument-retrigger-a1','petar/m4-instrument-transparent-a1','petar/m4-instrument-transparent-a2','petar/m4-instrument-trace-a1','petar/m4-instrument-trace-a2','petar/m4-instrument-128k-a1','petar/m4-instrument-128k-a2-80col','petar/m4-instrument-128k-a3-turbo2k','petar/m4-mockingboard-production','petar/m7-upstream-reliability-a2','petar/m7-upstream-reliability-a3','petar/m7-ftp-a1','petar/m7-ftp-a2','petar/m8-videx-a1','petar/m8-split-slots-a2','petar/m8-split-slots-a2r1-lean','petar/m8-native-doc-direct-a1','petar/m8-native-doc-direct-a2-retarget','petar/m8-smm-stream-a1','petar/m7-ntp-eight-stream-a3','petar/m7-ntp-eight-stream-a3r1','petar/m9-external-beta1-unified','petar/m10-a2radio-a1','petar/m10-a2radio-a2','petar/m10-a2radio-a3','petar/m10-a2audio-a7','petar/m10-a2audio-a7r1','petar/m10-a2audio-a7r2','petar/m10-a2audio-a7r3','petar/m10-a2audio-a7r5-vdiag','petar/m10-a2audio-a7r5-vdiag-gs','petar/m10-a2audio-a7r5-vdiag-gs-lite','petar/m10-a2audio-a7r5-vdiag-gs-micro','petar/m10-raster-r1','petar/m10-raster-r2','petar/m10-raster-r3','petar/m10-raster-r4','petar/m10-raster-r5','petar/m10-raster-r7','petar/m10-raster-r8','petar/m10-raster-r9','petar/m10-raster-r9a1','petar/m10-raster-r9a4','petar/m10-raster-r9a5','petar/m10-raster-r9a6','petar/m10-raster-r9a7','petar/m10-raster-r9b2','petar/m10-raster-r9b5','petar/m10-raster-r9b6','petar/m10-raster-r9b6-force','petar/m10-raster-r9b7','petar/m10-raster-r9b9','petar/m12-rc1-r9b9')
if($LASTEXITCODE -ne 0 -or $branch -notin $allowedFpgaBranches) {
    throw "M3 FPGA build requires an approved M4 branch; current '$branch'."
}
$board=Join-Path $root 'boards\a2n20v2-Enhanced'
$base=if($branch -in @('petar/m13-integrated-r70b','petar/m11-a3-slot4-export','petar/m13-r70b-doc-volume','petar/m13-video-r69-stripes','petar/m13-video-r66-replay','petar/m13-video-r61','petar/m13-video-r5','petar/m13-stripes-r4b','petar/m13-stripes-r4a','petar/m4-framebuffer-alpha1','petar/m4-framebuffer-beta1-candidate2','petar/m4-framebuffer-beta1-candidate3','petar/m4-storage-alpha1','petar/m4-storage-alpha1-sdram-opt','petar/m4-storage-alpha1-sdram-opt2','petar/m4-audio-bridge-opt1','petar/m4-piano-pervoice-a1','petar/m4-piano-pervoice-a2','petar/m4-piano-gain-cal-a1','petar/m4-hybrid-audio-a1','petar/m4-instrument-loader-a1','petar/m4-instrument-loader-a2','petar/m4-instrument-a3-native-a1','petar/m4-instrument-a3-native-a2','petar/m4-instrument-a3-native-gain-a1','petar/m4-instrument-a3-sustain-a1','petar/m4-instrument-a3-release-a1','petar/m4-instrument-a3-release-a2','petar/m4-instrument-retrigger-a1','petar/m4-instrument-transparent-a1','petar/m4-instrument-transparent-a2','petar/m4-instrument-trace-a1','petar/m4-instrument-trace-a2','petar/m4-instrument-128k-a1','petar/m4-instrument-128k-a2-80col','petar/m4-instrument-128k-a3-turbo2k','petar/m4-mockingboard-production','petar/m7-upstream-reliability-a2','petar/m7-upstream-reliability-a3','petar/m7-ftp-a1','petar/m7-ftp-a2','petar/m8-videx-a1','petar/m8-split-slots-a2','petar/m8-split-slots-a2r1-lean','petar/m8-native-doc-direct-a1','petar/m8-native-doc-direct-a2-retarget','petar/m8-smm-stream-a1','petar/m7-ntp-eight-stream-a3','petar/m7-ntp-eight-stream-a3r1','petar/m9-external-beta1-unified','petar/m10-a2radio-a1','petar/m10-a2radio-a2','petar/m10-a2radio-a3','petar/m10-a2audio-a7','petar/m10-a2audio-a7r1','petar/m10-a2audio-a7r2','petar/m10-a2audio-a7r3','petar/m10-a2audio-a7r5-vdiag','petar/m10-a2audio-a7r5-vdiag-gs','petar/m10-a2audio-a7r5-vdiag-gs-lite','petar/m10-a2audio-a7r5-vdiag-gs-micro','petar/m10-raster-r1','petar/m10-raster-r2','petar/m10-raster-r3','petar/m10-raster-r4','petar/m10-raster-r5','petar/m10-raster-r7','petar/m10-raster-r8','petar/m10-raster-r9','petar/m10-raster-r9a1','petar/m10-raster-r9a4','petar/m10-raster-r9a5','petar/m10-raster-r9a6','petar/m10-raster-r9a7','petar/m10-raster-r9b2','petar/m10-raster-r9b5','petar/m10-raster-r9b6','petar/m10-raster-r9b6-force','petar/m10-raster-r9b7','petar/m10-raster-r9b9','petar/m12-rc1-r9b9')){'a2n20v2_enhanced_fb'}else{'a2n20v2_enhanced'}
$project="$base.gprj"
$assetTool=Join-Path $root 'tools\prepare_enhanced_assets.py'
if(-not (Test-Path -LiteralPath $assetTool -PathType Leaf)) {
    throw "Missing Enhanced FPGA asset preparation script: $assetTool"
}
$python=''
$pyArgs=@()
if($branch -in @('petar/m13-video-r61','petar/m13-integrated-r70b','petar/m11-a3-slot4-export','petar/m13-r70b-doc-volume','petar/m13-video-r69-stripes','petar/m13-video-r66-replay') -and (Get-Command python -CommandType Application -ErrorAction SilentlyContinue)) {
    $python=(Get-Command python -CommandType Application | Select-Object -First 1).Source
} elseif(Get-Command 'py' -ErrorAction SilentlyContinue) {
    $python='py';$pyArgs=@('-3')
} elseif(Get-Command 'python3' -ErrorAction SilentlyContinue) {
    $python='python3'
} elseif(Get-Command 'python' -ErrorAction SilentlyContinue) {
    $python='python'
} else {
    throw "Python 3 not found. Required to verify the ROMs prior to Gowin."
}
$assetArgs=@($assetTool)
if($Action -eq 'Check'){$assetArgs+='--check'}
if($Offline){$assetArgs+='--offline'}
if($SynthLABDisk){$assetArgs+=@('--disk',$SynthLABDisk)}
Write-Host "Preparing SSI263 and SynthLAB piano for $project" -ForegroundColor Cyan
& $python @pyArgs @assetArgs
if($LASTEXITCODE -ne 0){throw "Required ROM preparation failed. FPGA build NOT started."}
if($Action -eq 'Check') {
    Write-Host "SSI263 and SynthLAB piano ROM integrity verified" -ForegroundColor Green
    return
}
& $python @pyArgs $assetTool --check
if($LASTEXITCODE -ne 0){throw "ROM integrity check failed. FPGA build NOT started."}
if($Action -eq 'Prepare'){
    Write-Host 'All Enhanced audio ROM assets are ready. You may now use Gowin GUI.' -ForegroundColor Green
    return
}

# Prefer the installed stable Windows compiler over any beta on PATH.
if (-not $GowinCli -and $env:OS -eq 'Windows_NT') {
    $GowinCli='C:\Gowin\Gowin_V1.9.11.03_Education_x64\IDE\bin\gw_sh.exe'
}
# Generate a Tcl script from the authoritative .gprj to avoid divergence.
$generator=Join-Path $root 'tools\generate_m3_gowin_tcl.py'
$tclScript=Join-Path $board 'impl\m4-headless-build.tcl'
if(-not (Test-Path -LiteralPath $generator -PathType Leaf)) {
    throw "Missing Gowin Tcl generator: $generator"
}
$flow=if($Action -eq 'Synthesize'){'syn'}else{'all'}
# -1 means leave the installed Gowin tool's default alone.
$pnrArgs=@()
if($PlaceOption -ge 0){$pnrArgs+=@('--place-option',"$PlaceOption")}
if($RouteOption -ge 0){$pnrArgs+=@('--route-option',"$RouteOption")}
& $python @pyArgs $generator --project (Join-Path $board $project) --out $tclScript --flow $flow @pnrArgs
if($LASTEXITCODE -ne 0) {
    throw 'Cannot generate complete headless Tcl: inspect missing project files.'
}
# Optional fixed version string for route comparisons. Preserve all ROM checks.
if ($BuildStamp) {
    $null=[DateTime]::ParseExact($BuildStamp,'yyyyMMddHHmmss',[cultureinfo]::InvariantCulture)
    $scriptText=[IO.File]::ReadAllText($tclScript)
    $hook='source {prebuild.tcl}'
    if (-not $scriptText.Contains($hook)) { throw 'Missing ROM prebuild hook' }
    $fixed=@'
source {prebuild.tcl}
    set stamp_fp [open {hdl/datetime.svh} w]
    puts $stamp_fp {// Generated build timestamp}
    puts $stamp_fp {`define BUILD_DATETIME "STAMP_VALUE"}
    close $stamp_fp
'@
    [IO.File]::WriteAllText($tclScript,$scriptText.Replace($hook,$fixed.Replace('STAMP_VALUE',$BuildStamp)))
    Write-Host "Fixed FPGA version string $BuildStamp"
}
if($Action -eq 'Script') {
    Write-Host "Generated Gowin Tcl: $tclScript" -ForegroundColor Green
    if (-not $GowinCli) { $GowinCli='gw_sh' }
    Write-Host "Run manually from the board directory: & `"$GowinCli`" `"$tclScript`""
    return
}

if(-not $GowinCli) {
    foreach($name in @('gw_sh.exe','gw_sh')) {
        $candidate=Get-Command $name -ErrorAction SilentlyContinue
        if($candidate){$GowinCli=$candidate.Source;break}
    }
}
if(-not $GowinCli -or -not (Test-Path -LiteralPath $GowinCli -PathType Leaf)) {
    throw "Gowin executable unavailable at '$GowinCli'. Supply -GowinCli with its full path."
}

# Never allow a prior M2/M3 GUI artifact to impersonate a new headless build.
# Archive rather than destroy the previous bitstream/timing report.
$pnrDir=Join-Path $board 'impl\pnr'
$bitstream=Join-Path $pnrDir "$base.fs"
$binx=Join-Path $pnrDir "$base.binx"
$report=Join-Path $pnrDir "${base}_tr_content.html"
$backupDir=Join-Path $board ('impl\m4-previous-artifacts\'+
                             (Get-Date -Format 'yyyyMMdd-HHmmss-fff'))
$archived=0
foreach($outputFile in @($bitstream,$report,$binx)) {
    if(Test-Path -LiteralPath $outputFile -PathType Leaf) {
        if(-not (Test-Path -LiteralPath $backupDir -PathType Container)) {
            $null=New-Item -ItemType Directory -Path $backupDir -Force
        }
        Move-Item -LiteralPath $outputFile -Destination $backupDir -Force
        $archived++
    }
}
if($archived -gt 0) {
    Write-Warning "Archived $archived previous FPGA artifact(s) in $backupDir. They are NOT a new M4 build."
}

$stdoutPath=Join-Path $board 'impl\m4-gowin-stdout.log'
$stderrPath=Join-Path $board 'impl\m4-gowin-stderr.log'
foreach($file in @($stdoutPath,$stderrPath)) {
    if(Test-Path -LiteralPath $file) {
        Remove-Item -LiteralPath $file -Force
    }
}
Write-Host "Gowin $Action (Tcl): $GowinCli" -ForegroundColor Cyan
Write-Host "Generated source list: $tclScript"
Write-Host "Build stdout: $stdoutPath"

# Give gw_sh a real SCRIPT FILE as its argument, not piped console input.
# Some Gowin versions return process exit code 0 even when Tcl reports an
# invalid command. We require a Tcl completion marker, a clean log AND
# newly produced artifacts. Output remains available for postmortem.
$started=Get-Date
$quotedScript='"'+$tclScript+'"'
$process=Start-Process -FilePath $GowinCli -ArgumentList $quotedScript `
          -WorkingDirectory $board `
          -RedirectStandardOutput $stdoutPath `
          -RedirectStandardError $stderrPath `
          -PassThru -Wait -NoNewWindow
# Get-Content -Raw returns $null for an EXISTING but zero-byte file.
# Gowin often writes stdout only. Never call .Trim() on that null.
# Cast each result explicitly to string before validating the output.
[string]$stdOut=if(Test-Path -LiteralPath $stdoutPath) {
    [string](Get-Content -LiteralPath $stdoutPath -Raw)
} else {''}
[string]$stdErr=if(Test-Path -LiteralPath $stderrPath) {
    [string](Get-Content -LiteralPath $stderrPath -Raw)
} else {''}
Write-Host '--- Gowin stdout (last 100 lines) ---'
$stdOut -split '\r?\n' | Select-Object -Last 100 | ForEach-Object {
    if($_){Write-Host $_}
}
if(-not [string]::IsNullOrWhiteSpace($stdErr)) {
    Write-Warning 'Gowin stderr (last 60 lines):'
    $stdErr -split '\r?\n' | Select-Object -Last 60 | ForEach-Object {
        if($_){Write-Warning $_}
    }
}
$allLog=$stdOut+"`n"+$stdErr
if($process.ExitCode -ne 0) {
    throw "Gowin process exited $($process.ExitCode). Inspect $stdoutPath and $stderrPath; previous bitstream archived."
}
if($allLog -match '(?im)^\s*(?:ERROR\b|FATAL\b|invalid command name\b|M3_GOWIN_TCL_FAILED\b)' -or
   $allLog -match '(?i)No available design files found in this project') {
    throw "Gowin logged a synthesis/project/Tcl error despite exit code 0. Inspect $stdoutPath and $stderrPath; DO NOT program an FPGA."
}
if($allLog -notmatch 'M3_GOWIN_TCL_COMPLETED') {
    throw "Gowin never confirmed completion of run $flow. Inspect $stdoutPath; DO NOT program an FPGA."
}

if($Action -eq 'Build') {
    if(-not (Test-Path -LiteralPath $bitstream -PathType Leaf)) {
        throw "Fresh Gowin run produced no FPGA .fs: $bitstream. DO NOT use an older bitstream."
    }
    if(-not (Test-Path -LiteralPath $report -PathType Leaf)) {
        throw "Fresh Gowin run produced no timing report: $report. DO NOT use an older bitstream."
    }
    foreach($file in @($bitstream,$report)) {
        $item=Get-Item -LiteralPath $file
        if($item.Length -le 1000 -or $item.LastWriteTime -lt $started.AddSeconds(-2)) {
            throw "FPGA output missing, empty or stale: $file. DO NOT program an FPGA."
        }
    }
    $timingText=Get-Content -LiteralPath $report -Raw
    if($timingText -notmatch 'Setup Violated Endpoints' -or
       $timingText -notmatch 'Hold Violated Endpoints') {
        throw "Timing report not verified: $report. DO NOT program until inspected."
    }
    if($branch -in @('petar/m13-integrated-r70b','petar/m11-a3-slot4-export','petar/m13-r70b-doc-volume','petar/m13-video-r69-stripes','petar/m13-video-r66-replay','petar/m10-raster-r9b6','petar/m10-raster-r9b6-force','petar/m10-raster-r9b7','petar/m10-raster-r9b9','petar/m12-rc1-r9b9')) {
        & $python @pyArgs (Join-Path $root 'tools\check_r9b6_timing.py') $report
        if($LASTEXITCODE -ne 0){throw "R9B6 timing check failed. Inspect $report before programming."}
    }
    Write-Host "Fresh FPGA bitstream built: $bitstream" -ForegroundColor Green
    Write-Host "SHA256: $((Get-FileHash -LiteralPath $bitstream -Algorithm SHA256).Hash)"
    Write-Host "Timing report: $report" -ForegroundColor Green
    if(Test-Path -LiteralPath $binx -PathType Leaf) {
        $item=Get-Item -LiteralPath $binx
        if($item.Length -gt 1000 -and $item.LastWriteTime -ge $started.AddSeconds(-2)) {
            Write-Host "Fresh Gowin BINX: $binx" -ForegroundColor Green
            Write-Host "BINX SHA256: $((Get-FileHash -LiteralPath $binx -Algorithm SHA256).Hash)"
        } else { Write-Warning 'BINX output is stale or invalid; use the verified .fs only.' }
    }
    Write-Warning 'Review actual Setup/Hold Violated Endpoints before FPGA SRAM programming.'
    Write-Warning 'PROGRAM VOLATILE FPGA SRAM ONLY: leave the M2 golden FPGA flash untouched.'
} else {
    Write-Host 'Gowin synthesis completed; no bitstream is implied.' -ForegroundColor Green
}
