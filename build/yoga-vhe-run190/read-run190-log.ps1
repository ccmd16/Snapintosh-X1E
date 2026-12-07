param([long]$After = 115, [string]$OutputDir = $PSScriptRoot)
$ErrorActionPreference='Stop'
. (Join-Path $PSScriptRoot '../../tools/read-yoga-host-profile.ps1')
$p=Get-Partition -DriveLetter F -ErrorAction Stop
if($p.DiskNumber -ne 1 -or $p.PartitionNumber -ne 2 -or $p.Size -ne 3GB){throw 'Unexpected boot USB.'}
$d=Get-Disk -Number 1
if($d.BusType -ne 'USB' -or $d.IsBoot -or $d.IsSystem -or $d.LogicalSectorSize -ne 512){throw 'Expected external USB Disk 1.'}
$q=Get-Partition -DiskNumber 1 -PartitionNumber 3
if($q.DriveLetter -or $q.Size -ne 256MB -or $q.Offset -ne 3238002688L -or $q.GptType -ne '{ebd0a0a2-b9e5-4433-87c0-68b6b72699c7}'){throw 'Unexpected SNAPLOG geometry.'}
$f=[IO.File]::Open('\\?\GLOBALROOT\Device\Harddisk1\Partition3',[IO.FileMode]::Open,[IO.FileAccess]::Read,[IO.FileShare]::ReadWrite)
function Read-Log([long]$off,[int]$n){
    if($off -lt 0 -or $n -le 0 -or $off%512 -or $n%512 -or $off+$n -gt $q.Size){throw 'SNAPLOG bounds.'}
    $b=[byte[]]::new($n)
    [void]$f.Seek($off,[IO.SeekOrigin]::Begin)
    $f.ReadExactly($b,0,$n)
    return ,$b
}
function U($b,[int]$off){[BitConverter]::ToUInt64($b,$off)}
function Hex([uint64]$value){'0x{0:x}' -f $value}
function Ms([uint64]$ticks,[uint64]$hz){if($hz -and $ticks){[math]::Round(1000.0*$ticks/$hz,3)}}
try {
    $sb=Read-Log 0 512
    $ascii=[Text.Encoding]::ASCII
    if($ascii.GetString($sb,0,8) -cne 'SNAPLOG1' -or (U $sb 8) -ne 1 -or [BitConverter]::ToUInt32($sb,16) -ne 512){throw 'Invalid SNAPLOG superblock.'}
    $max=[BitConverter]::ToUInt32($sb,20)
    $slot=U $sb 24
    $seq=U $sb 40
    if(!$max -or $max -gt 1023 -or $slot -ge $max -or (U $sb 32) -ne (($slot+1)%$max) -or !$seq){throw 'Invalid SNAPLOG cursor.'}
    "latest_slot=$slot seq=$seq"
    if($seq -le $After){exit 0}
    $base=($slot+1)*256KB
    $h=Read-Log $base 4096
    if($ascii.GetString($h,0,8) -cne 'SNAPLOGE' -or (U $h 8) -ne 1 -or (U $h 16) -ne $seq){throw 'Invalid slot header.'}
    $rs=U $h 96
    $cs=U $h 112
    if($rs -notin 0,65536 -or $cs -gt (256KB-4096-$rs)){throw 'Invalid report length.'}
    $hz=U $h 80
    $sum=[ordered]@{slot=$slot;seq=$seq;entered=(U $h 48);pt_stage=(U $h 56);terminal=(U $h 32);status=(U $h 40);last_phase=(Hex (U $h 72));monitor_ms=(Ms (U $h 88) $hz);console_bytes=$cs;reported_console_end=(U $h 104)}
    if($ascii.GetString($h,0xa40,8) -ceq 'YOBTIME1'){
        $clock=U $h 0xa50
        $sum.sparse=((U $h 0xa48) -band 1) -ne 0
        $sum.uefi_preflight_ms=Ms (U $h 0xa58) $clock
        $sum.guest_load_ms=Ms (U $h 0xa60) $clock
        $sum.guest_sync_ms=Ms (U $h 0xa68) $clock
        $sum.el2_prepare_ms=Ms (U $h 0xa70) $hz
        $sum.first_sync_ms=Ms (U $h 0xa78) $hz
        if($ascii.GetString($h,0xaa8,8) -ceq 'YOIMGIO1'){
            $sum.guest_sha_enabled=((U $h 0xab0) -band 1) -ne 0
            $sum.guest_buffered=((U $h 0xab0) -band 2) -ne 0
            $sum.guest_read_calls=U $h 0xab8
            $sum.guest_read_bytes=U $h 0xac0
            $sum.guest_file_read_ms=Ms (U $h 0xac8) $clock
            $sum.guest_sha_ms=if($sum.guest_sha_enabled){Ms (U $h 0xad0) $clock}else{0}
            $sum.guest_reserve_ms=Ms (U $h 0xad8) $clock
        }
    }
    if($ascii.GetString($h,1024,8) -ceq 'YBTPROF1'){
        $sum.panel_handoff=U $h 1048
        $sum.amu_mask=U $h 1040
        $count=U $h 1080
        if($count -gt 0 -and $count -le 48){
            $samples=for($n=0;$n -lt $count;$n++){
                $o=1088+32*$n
                [pscustomobject]@{index=$n;elapsed_ticks=(U $h $o);elapsed_ms=(Ms (U $h $o) $hz);phase=(Hex (U $h ($o+8)));core_cycles=(U $h ($o+16));reference_cycles=(U $h ($o+24))}
            }
            @($samples)|Export-Csv -NoTypeInformation -LiteralPath (Join-Path $OutputDir "slot$slot-amu.csv")
            $sum.amu_samples=$count
            $sum.amu_final_phase=@($samples)[-1].phase
        }
    }
    if($rs){
        $r=Read-Log ($base+4096) 65536
        $off=(2+3334)*8
        $kind=U $r $off
        $a=U $r ($off+16)
        $sum.last_kind=$kind
        $sum.last_pc=Hex (U $r ($off+8))
        $sum.last_a=Hex $a
        $sum.last_b=Hex (U $r ($off+24))
        $sum.last_c=Hex (U $r ($off+32))
        $sum.last_d=Hex (U $r ($off+40))
        if($kind -eq 50){$sum.ans_rc=$a -shr 32;$sum.ans_where=Hex ($a -band 0xffffffffL)}
        if(U $h 120){
            $sum.capture_kind=U $h 320
            $sum.capture_pc=Hex (U $h (320+34*8))
            $sum.capture_esr=Hex (U $h (320+35*8))
            $sum.capture_far=Hex (U $h (320+36*8))
            foreach($n in 0,1,2,3,4,5,16,30){$sum["x$n"]=Hex (U $h (320+($n+1)*8))}
        }
    }
    if($ascii.GetString($h,0xa80,8) -ceq 'YOTHERM1'){
        $sum.thermal_before_sensors=U $h 0xa90
        $sum.thermal_after_sensors=U $h 0xaa0
        if($sum.thermal_before_sensors){$sum.thermal_before_c=[BitConverter]::ToInt64($h,0xa88)/10}
        if($sum.thermal_after_sensors){$sum.thermal_after_c=[BitConverter]::ToInt64($h,0xa98)/10}
    }
    $hostProfile = Read-YogaHostProfile $h
    if($null -ne $hostProfile){
        $hostProfile | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath (Join-Path $OutputDir "slot$slot-host-profile.json") -Encoding utf8
    }
    $json=ConvertTo-Json -InputObject $sum
    $json|Set-Content -LiteralPath (Join-Path $OutputDir "slot$slot-summary.json") -Encoding utf8
    $json
    if($rs -and $cs){
        $b=Read-Log ($base+4096+65536) ([int]([math]::Ceiling($cs/512)*512))
        $console=[Text.Encoding]::UTF8.GetString($b,0,$cs)
        [IO.File]::WriteAllText((Join-Path $OutputDir "slot$slot.txt"),$console,[Text.UTF8Encoding]::new($false))
    }
}finally{$f.Dispose()}
