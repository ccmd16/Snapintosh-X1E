
$ErrorActionPreference='Stop'
$partition=Get-Partition -DiskNumber 1 -PartitionNumber 3
$esp=Get-Partition -DriveLetter F
$disk=Get-Disk -Number 1
if ($esp.DiskNumber -ne 1 -or $esp.PartitionNumber -ne 2 -or $disk.BusType -ne 'USB' -or
    $disk.IsBoot -or $disk.IsSystem -or $disk.LogicalSectorSize -ne 512 -or
    $partition.Guid -ne '{0114761e-34bd-4987-b628-dfa77ce94e86}' -or
    $partition.Offset -ne 3238002688 -or $partition.Size -ne 256MB) { throw 'Unexpected external SNAPLOG device.' }

function Read-SnapRange([IO.Stream]$File,[int64]$At,[int]$Size) {
    $buffer=[byte[]]::new($Size)
    [void]$File.Seek($At,[IO.SeekOrigin]::Begin)
    for($pos=0; $pos -lt $Size; $pos+=$count) {
        $count=$File.Read($buffer,$pos,$Size-$pos)
        if($count -le 0){throw 'Short read of external SNAPLOG range.'}
    }
    return ,$buffer
}
$file=[IO.FileStream]::new('\\.\PhysicalDrive1',[IO.FileMode]::Open,[IO.FileAccess]::Read,[IO.FileShare]::ReadWrite,4096)
try {
    $header=Read-SnapRange $file $partition.Offset 4096
    if ([BitConverter]::ToUInt64($header,0) -ne 0x31474f4c50414e53L) { throw 'Missing SNAPLOG1 header.' }
    $slotBytes=[int64][BitConverter]::ToUInt32($header,16)*512
    $max=[BitConverter]::ToUInt32($header,20)
    $index=[BitConverter]::ToUInt64($header,24)
    if ($slotBytes -lt 69632 -or $slotBytes -gt 1MB -or $index -ge $max -or
        [decimal]262144 + ([decimal]$index+1)*$slotBytes -gt $partition.Size) { throw 'Unexpected latest SNAPLOG slot bounds.' }
    $slot=Read-SnapRange $file ($partition.Offset+262144+[int64]$index*$slotBytes) ([int]$slotBytes)
} finally { $file.Dispose() }

if ([BitConverter]::ToUInt64($slot,0) -ne 0x45474f4c50414e53L) { throw 'Missing SNAPLOG entry header.' }
$seq=[BitConverter]::ToUInt64($slot,16)
$epoch=[BitConverter]::ToUInt64($slot,24)
$timer=[BitConverter]::ToUInt64($slot,80)
$ticks=[BitConverter]::ToUInt64($slot,88)
$written=[Math]::Min([int64][BitConverter]::ToUInt64($slot,112),$slot.Length-69632)
$cons=[Text.Encoding]::UTF8.GetString($slot,69632,[int]$written)
$tag=[regex]::Match($cons,'(?:snapdiag=|SnapintoshGUIProbe)(\d{3})')
$mark=if ($tag.Success) { $tag.Groups[1].Value } else { $null }
if ($seq -le 167 -or ($mark -and $mark -ne '235') -or ($epoch -gt 0 -and
    ($epoch -lt 1796383400000000L -or $epoch -gt 1796385240000000L))) { throw "Latest SNAPLOG entry is not the run235 capture: sequence=$seq epoch_us=$epoch tag=$mark" }

$decoder=[IO.File]::ReadAllText((Join-Path $repo 'build\yoga-vhe-run217\read-boot-timeline.ps1'))
. ([ScriptBlock]::Create($decoder))
$report=[byte[]]::new(65536)
[Array]::Copy($slot,4096,$report,0,$report.Length)
$timeline=Get-YogaBootTimeline $report
if (!$timeline -or $timeline.intervals.Count -lt 27) { throw 'Missing or incomplete run235 boot timeline.' }
[IO.File]::WriteAllText((Join-Path $trial 'run235-boot-timeline.json'),($timeline.intervals | ConvertTo-Json -Depth 6),[Text.UTF8Encoding]::new($false))
$detail=[ordered]@{ slot=$index; sequence=$seq; epoch_us=$epoch; run_tag=$mark; elapsed_s=($ticks/[double]$timer);
stop=([BitConverter]::ToUInt64($slot,32)); report_status=([BitConverter]::ToUInt64($slot,40));
clock_hz=$timeline.clock_hz; step_alu=$timeline.step_alu; interval_count=$timeline.intervals.Count }
[IO.File]::WriteAllText((Join-Path $trial 'run235-stop-timeline.json'),($detail | ConvertTo-Json -Depth 6),[Text.UTF8Encoding]::new($false))
$detail | ConvertTo-Json -Depth 6
