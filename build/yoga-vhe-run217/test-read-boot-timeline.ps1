$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'read-boot-timeline.ps1')
function Put-Word([byte[]]$Buffer, [int]$Offset, [UInt64]$Value) {
    [BitConverter]::GetBytes($Value).CopyTo($Buffer, $Offset)
}
function Expect-Failure([byte[]]$Buffer, [string]$Message) {
    try { Get-YogaBootTimeline $Buffer | Out-Null }
    catch {
        if ($_.Exception.Message -notlike "$Message*") { throw }
        return
    }
    throw "Expected rejection $Message"
}

$report = [byte[]]::new(65536)
if ($null -ne (Get-YogaBootTimeline $report)) { throw 'An older report has no timeline.' }
$offset = 40000
Put-Word $report $offset 0x314d4954544f4f42L
Put-Word $report ($offset + 8) 96
Put-Word $report ($offset + 16) 2
Put-Word $report ($offset + 24) 19200000
Put-Word $report ($offset + 32) (15 * 19200000)
Put-Word $report ($offset + 40) 99
Put-Word $report ($offset + 128) (31 * 19200000)
Put-Word $report ($offset + 136) 140
$result = Get-YogaBootTimeline $report
if ($result.intervals.Count -ne 2 -or $result.intervals[0].to_s -ne 15 -or
    $result.intervals[1].from_s -ne 15 -or $result.intervals[1].to_s -ne 31 -or
    $result.intervals[1].lock_acquisitions -ne 41) {
    throw 'Incorrect timeline delta or timestamp.'
}
Put-Word $report ($offset + 136) 98
Expect-Failure $report 'Yoga boot timeline counter moved backward'
Put-Word $report ($offset + 16) 33
Expect-Failure $report 'Invalid Yoga boot timeline header'
Put-Word $report ($offset + 16) 2
Expect-Failure ($report[0..($offset + 150)]) 'Invalid Yoga boot timeline header'
Put-Word $report ($offset + 256) 0x314d4954544f4f42L
Expect-Failure $report 'Duplicate Yoga boot timeline'
'PASS old, valid, decreasing, oversized, truncated and duplicate timeline records'

$report = [byte[]]::new(65536)
Put-Word $report $offset 0x324d4954544f4f42L
Put-Word $report ($offset + 8) 136
Put-Word $report ($offset + 16) 2
Put-Word $report ($offset + 24) 19200000
Put-Word $report ($offset + 32) (15 * 19200000)
Put-Word $report ($offset + 32 + 96) 70
Put-Word $report ($offset + 32 + 128) 69
Put-Word $report ($offset + 168) (30 * 19200000)
Put-Word $report ($offset + 168 + 96) 110
Put-Word $report ($offset + 168 + 128) 90
$result = Get-YogaBootTimeline $report
if ($result.intervals[0].undefined_instruction_hold_ticks -ne 70 -or
    $result.intervals[1].undefined_instruction_hold_ticks -ne 40 -or
    $result.intervals[1].single_step_hold_ticks -ne 21) { throw 'Incorrect v2 EC fields.' }
Put-Word $report ($offset + 8) 96
Expect-Failure $report 'Invalid Yoga boot timeline header'
'PASS v2 trap-category deltas and version-specific stride'

Put-Word $report ($offset + 8) 136
$aluOffset = $offset + 32 + 32 * 136
Put-Word $report $aluOffset 0x31554c4150455453L
Put-Word $report ($aluOffset + 8) 20
Put-Word $report ($aluOffset + 16) 66
Put-Word $report ($aluOffset + 24) 10
$result = Get-YogaBootTimeline $report
if ($result.step_alu.batches -ne 20 -or $result.step_alu.instructions -ne 66 -or
    $result.step_alu.max_batch -ne 10) { throw 'Incorrect step ALU aggregate.' }
Put-Word $report ($aluOffset + 24) 17
Expect-Failure $report 'Invalid Yoga step ALU counts'
'PASS step ALU aggregate and impossible count rejection'
