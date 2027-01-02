#requires -Version 7.0
[CmdletBinding()]
param(
    [ValidateSet('Standard','Left1','Native320','Native640','PhasorSlot','PhasorSlotIIgs')][string]$Profile='Standard',
    [ValidateSet('All','P1R2','P1R1','P1R0','P0R2','P0R1','P0R0')][string]$Variant='All',
    [string]$GowinCli='C:\Gowin\Gowin_V1.9.11.03_Education_x64\IDE\bin\gw_sh.exe',
    [string]$OutputRoot='C:\AppleIIgsDev_02\BuildMatrices',
    [string]$PianoRom='',
    [string]$MegaII='',
    [ValidateRange(1,6)][int]$Parallel=6,
    [ValidateRange(1,60)][int]$RefreshSeconds=3,
    [ValidatePattern('^[0-9]{14}$')][string]$Stamp='20261228160000',
    [switch]$PrepareOnly
)
$ErrorActionPreference='Stop'
$phasorProfile=$Profile -in @('PhasorSlot','PhasorSlotIIgs')
if($phasorProfile -and !$PSBoundParameters.ContainsKey('Stamp')){$Stamp=Get-Date -Format yyyyMMddHHmmss}
$source=$PSScriptRoot
$branch=if($phasorProfile){'petar/m11-a3-slot4-export'}else{'petar/m13-integrated-r70b'}
$board='boards/a2n20v2-Enhanced'
$romRel="$board/hdl/piano_multisustain.mem"
$base='a2n20v2_enhanced_fb'
function Invoke-CheckedGit { & git @args | Out-Host; if($LASTEXITCODE){throw "git failed $args"} }
function Read-RouteTiming([string]$Path) {
    $values=@{}
    $html=Get-Content -LiteralPath $Path -Raw
    foreach($kind in 'Setup','Hold') {
        $match=[regex]::Match($html,"(?is)Numbers of $kind Violated Endpoints\s*</td>\s*<td[^>]*>\s*(\d+)\s*</td>")
        if(!$match.Success){throw "Missing $kind endpoints"}
        $values[$kind]=[int]$match.Groups[1].Value
    }
    foreach($clock in 'clk_logic','clk_sdram','clk_pixel','spi_sclk') {
        $match=[regex]::Match($html,"(?is)<td[^>]*>\s*$clock\s*</td>\s*<td[^>]*>\s*[\d.]+\(MHz\)\s*</td>\s*<td[^>]*>\s*([\d.]+)\(MHz\)\s*</td>")
        if(!$match.Success){throw "Missing Fmax for $clock"}
        $values[$clock]=$match.Groups[1].Value
    }
    return $values
}
$sha=(& git -C $source rev-parse --verify HEAD).Trim()
if($LASTEXITCODE -or !$sha){throw 'No source commit'}
if(!$PrepareOnly){$GowinCli=(Resolve-Path -LiteralPath $GowinCli).Path}
if(!$PianoRom){
    foreach($dir in $source,'C:\AppleIIgsDev_02\a2fpga-m13-video-r69-stripes','C:\AppleIIgsDev_02\a2fpga-m13-video-r69','C:\AppleIIgsDev_02\a2fpga-m13-r70-doc-volume','C:\AppleIIgsDev_02\a2fpga-m13-video-r66-replay','C:\AppleIIgsDev_02\a2fpga-m13-video-r68','C:\AppleIIgsDev_02\a2fpga-m13-video-r67','C:\AppleIIgsDev_02\a2fpga-m13-video-r65-scanline','C:\AppleIIgsDev_02\a2fpga-m13-video-r64-sync','C:\AppleIIgsDev_02\a2fpga-m13-video-r63-stripes','C:\AppleIIgsDev_02\a2fpga-m13-video-r62','C:\AppleIIgsDev_02\a2fpga-m13-video-r5','C:\AppleIIgsDev_02\a2fpga-m13-stripes-r4a','C:\AppleIIgsDev_02\a2fpga-m13-stripes-r4b'){
        if(Test-Path -LiteralPath "$dir/$romRel" -PathType Leaf){$PianoRom="$dir/$romRel";break}
    }
}
if(!$PianoRom){throw 'Supply -PianoRom with a verified piano_multisustain.mem from a prior Enhanced checkout.'}
$PianoRom=(Resolve-Path -LiteralPath $PianoRom).Path
$python=(Get-Command python -CommandType Application -ErrorAction Stop | Select-Object -First 1).Source
$pyArgs=@()
$fontArgs=@()
if($MegaII){
    $MegaII=(Resolve-Path -LiteralPath $MegaII).Path
    $fontArgs=@('--mega-ii',$MegaII)
}
$run=Join-Path $OutputRoot ("R70B-$Profile-$(Get-Date -Format yyyyMMdd-HHmmss)-$([guid]::NewGuid().ToString('N').Substring(0,6))")
$null=New-Item -ItemType Directory -Path $run
$run=(Resolve-Path -LiteralPath $run).Path
$width=switch($Profile){'Native320'{320} 'Native640'{640} default{0}}
$delay=[int]($Profile -eq 'Left1')
@{Commit=$sha;Profile=$Profile;Variant=$Variant;VidexExcluded=($Profile -eq 'PhasorSlotIIgs');LocalMegaII=[bool]$MegaII;Stamp=$Stamp;Gowin=$GowinCli;Piano=(Get-FileHash -LiteralPath $PianoRom).Hash} | ConvertTo-Json | Set-Content "$run/manifest.json"
$jobs=@(foreach($p in 1,0){foreach($r in 1,0,2){
    $name="P$($p)R$($r)"
    if($Variant -ne 'All' -and $Variant -ne $name){continue}
    $dir=Join-Path $run $name
    Write-Host "Preparing $name"
    Invoke-CheckedGit clone --quiet --no-checkout -- $source $dir
    Invoke-CheckedGit -C $dir checkout --quiet -B $branch $sha
    Copy-Item -LiteralPath $PianoRom -Destination "$dir/$romRel" -Force
    # Profiles only modify new, isolated clones. Never edit a live checkout.
    $top="$dir/$board/hdl/top.sv"
    $src=[IO.File]::ReadAllText($top)
    foreach($pair in @(@('int GS_VIEW',$width),@('bit GS_LEFT_DELAY',$delay))){
        $old="parameter $($pair[0]) = 0,"
        if(!$src.Contains($old)){throw "Missing R70B parameter $old"}
        $src=$src.Replace($old,"parameter $($pair[0]) = $($pair[1]),")
    }
    if($phasorProfile){
        $old="parameter bit PHASOR_SLOT_TRACE_ENABLE = 1'b0,"
        if(!$src.Contains($old)){throw "Missing PhasorSlot parameter"}
        $src=$src.Replace($old,"parameter bit PHASOR_SLOT_TRACE_ENABLE = 1'b1,")
    }
    if($Profile -eq 'PhasorSlotIIgs'){
        $old='parameter bit VIDEX_ENABLE = 1,'
        if(!$src.Contains($old) -or !$src.Contains('`ifdef PHASOR_SLOT_IIGS_NO_VIDEX')){throw 'Missing IIgs-only Videx trim guard'}
        $src=$src.Replace($old,'parameter bit VIDEX_ENABLE = 0,')
        $src='`define PHASOR_SLOT_IIGS_NO_VIDEX'+[Environment]::NewLine+$src
    }
    [IO.File]::WriteAllText($top,$src)
    $work="$dir/$board"
    foreach($sub in 'pnr','gwsynthesis'){
        $path="$work/impl/$sub"
        if(Test-Path -LiteralPath $path){Remove-Item -LiteralPath $path -Force -Recurse}
    }
    if($MegaII){
        & $python @pyArgs "$dir/tools/gs_text_rom.py" @fontArgs
        if($LASTEXITCODE){throw 'Character ROM import failed'}
    }
    & $python @pyArgs "$dir/tools/gs_text_rom.py" --check @fontArgs
    if($LASTEXITCODE){throw 'Character ROM check failed'}
    & "$dir/Build-M4-FPGA.ps1" Script -Offline -PlaceOption $p -RouteOption $r -BuildStamp $Stamp *> "$dir/prepare.log"
    'source {impl/m4-headless-build.tcl}' | Set-Content "$dir/input.tcl" -Encoding ascii
    [pscustomobject]@{Name=$name;State='Queued';Timing='PENDING';Elapsed='';Setup=$null;Hold=$null;Logic='';SDRAM='';Pixel='';SPI='';SHA256='';Bitstream='';Dir=$dir;Start=$null;Process=$null}
}})
if($PrepareOnly){Write-Host "Prepared $($jobs.Count) script(s) in $run";return}
try {
    do {
        $slots=$Parallel-@($jobs|Where-Object State -eq 'Running').Count
        foreach($job in $jobs | Where-Object State -eq 'Queued' | Select-Object -First $slots){
            $dir=$job.Dir
            $job.Start=Get-Date
            $job.Process=Start-Process -FilePath $GowinCli -WorkingDirectory "$dir/$board" -RedirectStandardInput "$dir/input.tcl" -RedirectStandardOutput "$dir/gowin.log" -RedirectStandardError "$dir/stderr.log" -PassThru -NoNewWindow
            $job.State='Running'
        }
        foreach($job in $jobs | Where-Object State -eq 'Running'){
            $dir=$job.Dir
            $job.Elapsed=((Get-Date)-$job.Start).ToString('hh\:mm\:ss')
            if(!$job.Process.HasExited){continue}
            $job.Process.WaitForExit()
            $pnr="$dir/$board/impl/pnr/$base"
            $report="$($pnr)_tr_content.html"
            try {
                $log=([string](Get-Content "$dir/gowin.log" -Raw))+" "+([string](Get-Content "$dir/stderr.log" -Raw))
                if($job.Process.ExitCode -or $log -notmatch 'M3_GOWIN_TCL_COMPLETED' -or $log -match '(?im)^\s*(ERROR|FATAL|M3_GOWIN_TCL_FAILED|invalid command name)\b|[1-9]\d* unrouted nets'){throw 'Gowin failed'}
                foreach($file in "$pnr.fs",$report){
                    $info=Get-Item -LiteralPath $file
                    if($info.Length -lt 1000 -or $info.LastWriteTime -lt $job.Start.AddSeconds(-2)){throw 'Missing or stale output'}
                }
                $t=Read-RouteTiming $report
                $job.Setup=$t.Setup; $job.Hold=$t.Hold
                $job.Logic=$t.clk_logic; $job.SDRAM=$t.clk_sdram; $job.Pixel=$t.clk_pixel; $job.SPI=$t.spi_sclk
                & $python @pyArgs "$dir/tools/check_r9b6_timing.py" $report *> "$dir/timing.log"
                $job.State='Complete'
                if($LASTEXITCODE){$job.Timing='FAIL';continue}
                $job.Timing='PASS'
                $job.Bitstream="$run/R70B-$Profile-$($job.Name).fs"
                Copy-Item -LiteralPath "$pnr.fs" -Destination $job.Bitstream
                $job.SHA256=(Get-FileHash -LiteralPath $job.Bitstream).Hash
            } catch {
                $job.State='Error';$job.Timing='ERROR';$_ | Out-String | Set-Content "$dir/error.txt"
            }
        }
        $rows=$jobs | Select-Object Name,State,Timing,Elapsed,Setup,Hold,Logic,SDRAM,Pixel,SPI,SHA256,Bitstream,Dir
        $rows | Export-Csv "$run/summary.csv" -NoTypeInformation
        if(![Console]::IsOutputRedirected){Clear-Host}
        Write-Host "R70B $Profile  $sha  $run"
        foreach($row in $rows | Where-Object State -eq 'Running'){
            $stage=Get-Content "$($row.Dir)/gowin.log" -Tail 250 -ErrorAction SilentlyContinue | Where-Object {$_ -match '^\[\d+%\]|^Running '} | Select-Object -Last 1
            if($stage){$row.State=$stage.Substring(0,[Math]::Min(35,$stage.Length))}
        }
        $rows | Format-Table Name,State,Timing,Elapsed,Setup,Hold,Logic,SDRAM,Pixel,SPI -AutoSize | Out-Host
        $pending=@($jobs|Where-Object Timing -eq 'PENDING').Count
        if($pending){Start-Sleep -Seconds $RefreshSeconds}
    }while($pending)
} finally {
    foreach($job in $jobs){if($job.Process -and !$job.Process.HasExited){$job.Process.Kill($true)}}
}
Write-Host "Only timing-clean images are copied to $run. SRAM tests only."
if(!@($jobs|Where-Object Timing -eq 'PASS').Count){throw 'No passing route'}
