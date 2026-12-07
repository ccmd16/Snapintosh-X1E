param([int[]]$Slot = @(), [switch]$FaultDetails, [switch]$BootTimeline)
$ErrorActionPreference = 'Stop'
if ($BootTimeline) { . (Join-Path $PSScriptRoot '../yoga-vhe-run217/read-boot-timeline.ps1') }
$esp = Get-Partition -DriveLetter F
$disk = Get-Disk -Number 1
$part = Get-Partition -DiskNumber 1 -PartitionNumber 3
if ($esp.DiskNumber -ne 1 -or $esp.PartitionNumber -ne 2 -or $esp.Size -ne 3GB -or
    $disk.BusType -ne 'USB' -or $disk.IsBoot -or $disk.IsSystem -or $disk.LogicalSectorSize -ne 512 -or
    $part.DriveLetter -or $part.Size -ne 256MB -or $part.Offset -ne 3238002688L -or
    $part.GptType -ne '{ebd0a0a2-b9e5-4433-87c0-68b6b72699c7}') {
    throw 'Unexpected external USB and SNAPLOG layout.'
}
$file = [IO.File]::Open('\\?\GLOBALROOT\Device\Harddisk1\Partition3',
    [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
function Read-Capture([long]$Offset, [int]$Count) {
    if ($Offset -lt 0 -or $Count -le 0 -or $Offset % 512 -or $Count % 512 -or
        $Offset + $Count -gt $part.Size) { throw 'Invalid SNAPLOG read.' }
    $data = [byte[]]::new($Count)
    [void]$file.Seek($Offset, [IO.SeekOrigin]::Begin)
    $file.ReadExactly($data, 0, $Count)
    return ,$data
}
function U($Data, [int]$Offset) { [BitConverter]::ToUInt64($Data, $Offset) }
try {
    $super = Read-Capture 0 512
    $ascii = [Text.Encoding]::ASCII
    $max = [BitConverter]::ToUInt32($super, 20)
    $head = U $super 24
    $latest = U $super 40
    if ($ascii.GetString($super, 0, 8) -cne 'SNAPLOG1' -or (U $super 8) -ne 1 -or
        [BitConverter]::ToUInt32($super, 16) -ne 512 -or $max -eq 0 -or $max -gt 1023 -or
        $head -ge $max -or (U $super 32) -ne (($head + 1) % $max) -or !$latest) {
        throw 'Invalid SNAPLOG header.'
    }
    if (!$Slot.Count) { $Slot = @([int]$head) }

    # Run172's published report layout uses 128 models and twelve vCPUs.
    # OUT_LAST_EVENT to OUT_GPU_FLOW, plus the report's two-word header.
    $gpu = (2 + 3334 + 6 + 65 + 514 + 5 + 3 + 37 + 3 + 4 + 3 + 8 + 11 +
        257 + 12 + 5 + 386 + 2 + 8 + 8 + 144 + 3 + 28 + 61) * 8
    $indices = [ordered]@{ # indices from Snapintosh/tools/adreno_counters.py
        status=0; fences=3; map_pages=8; refused=11; tlbi_timeouts=14; faults=15; ib_submits=40; ib_dwords=41; ib_errors=43
    }
    $faultIndices = [ordered]@{ fault_fsr=16; fault_far=17; fault_fsynr0=18; fault_cbfrsynra=19; fault_gfsr=20; quiesce=36; halt_ack=37; cb0_after=38 }
    $results = foreach ($index in $Slot) {
        if ($index -lt 0 -or $index -ge $max) { throw "Unexpected slot $index." }
        $start = ($index + 1) * 256KB
        $header = Read-Capture $start 4096
        $seq = U $header 16
        if ($ascii.GetString($header, 0, 8) -cne 'SNAPLOGE' -or (U $header 8) -ne 1 -or
            !$seq -or $seq -gt $latest -or ($index -eq $head -and $seq -ne $latest) -or
            (U $header 96) -ne 65536) { throw "Slot $index has no valid report." }

        $report = Read-Capture ($start + 4096) 65536
        $row = [ordered]@{slot=$index;seq=$seq}
        foreach ($key in $indices.Keys) {
            $row[$key] = U $report ($gpu + 8 * $indices[$key])
        }
        if ($BootTimeline) { $row.boot_timeline = Get-YogaBootTimeline $report }
        if ($FaultDetails) {
            foreach ($key in $faultIndices.Keys) {
                $row[$key] = '0x{0:x}' -f (U $report ($gpu + 8 * $faultIndices[$key]))
            }
            for ($offset = 0; $offset -le $report.Length - 38 * 8; $offset += 8) {
                $magic = U $report $offset
                $size = (U $report ($offset + 8)) -shr 32
                $data = $offset + 16
                if ($magic -eq 0x31544c5541464249 -and $size -in 112,248,280,360,424,456,504,512 -and $data + $size -le $report.Length) {
                    $names = @('marker', 'fsr', 'far', 'fsynr0', 'gfsr', 'ttbr0', 'tcr', 'walk_valid', 'l1', 'l2', 'l3_0', 'l3_1', 'l3_2', 'l3_3')
                    if ($size -ge 248) {
                        $names += @('detail_valid', 'fsynr1', 'uche_pf', 'ib1_base', 'ib1_rem', 'ib2_base', 'ib2_rem',
                                    'dart_valid', 'dart_prev', 'dart_leaf', 'dart_next',
                                    'mirror_alias_1', 'mirror_alias_2', 'mirror_alias_3',
                                    'dart_alias_1', 'dart_alias_2', 'dart_alias_3')
                    }
                    if ($size -ge 280) {
                        $names += @('history_valid', 'history_seen', 'history_lower', 'history_upper')
                    }
                    if ($size -ge 360) {
                        $names += @('package_va', 'package_dwords', 'package_bytes', 'refs_complete', 'refs_draws',
                                    'refs_matches', 'shader_max', 'ubo_max', 'texture_max', 'index_max')
                    }
                    if ($size -ge 424) {
                        $names += @('input_refs_complete', 'vertex_draws', 'vertex_max', 'driver_candidate_tables',
                                    'driver_pointer_count', 'driver_pointer_max', 'driver_pointer_unmapped',
                                    'driver_first_unmapped')
                    }
                    $snapshot = [ordered]@{}
                    for ($field = 0; $field -lt $names.Count; $field++) {
                        $snapshot[$names[$field]] = '0x{0:x}' -f (U $report ($data + $field * 8))
                    }
                    $row.ib_fault_snapshot = $snapshot
                    if ($size -ge 456) {
                        $trace = $data + 424
                        $traceMarker = U $report $trace
                        $traceCount = U $report ($trace + 8)
                        $traceFence = U $report ($trace + 16)
                        $row.ib_checkpoints = [ordered]@{
                            marker = '0x{0:x}' -f $traceMarker
                            count = $traceCount
                            br_fence = '0x{0:x}' -f $traceFence
                            status = [BitConverter]::ToInt64($report, $trace + 24)
                        }
                    }
                    if ($size -ge 504) {
                        $reason = U $report ($data + 456)
                        $reasons = @('none', 'length', 'prefix', 'header', 'draw_boundary', 'payload',
                                     'unsupported_opcode', 'package_read', 'no_draws')
                        $row.ib_checkpoints.skip_reason = if ($reason -lt $reasons.Count) { $reasons[$reason] } else { $reason }
                        $row.ib_checkpoints.skip_dword = U $report ($data + 464)
                        $row.ib_checkpoints.skip_word = '0x{0:x}' -f (U $report ($data + 472))
                        $snapshot.copy_packets = U $report ($data + 480)
                        $snapshot.copy_source_max = '0x{0:x}' -f (U $report ($data + 488))
                        $snapshot.copy_destination_max = '0x{0:x}' -f (U $report ($data + 496))
                    }
                    if ($size -eq 512) {
                        $row.ib_checkpoints.prelude_end_dword = U $report ($data + 504)
                    }
                }
                if ($magic -ne 0x31434e5953414249 -or $size -ne 288) { continue }
                $row.ib_last_va = '0x{0:x}' -f (U $report ($data + 3 * 8))
                $row.ib_last_dwords = U $report ($data + 4 * 8)
                $row.ib_last_marker = '0x{0:x}' -f (U $report ($data + 10 * 8))
                $row.ib_last_status = [BitConverter]::ToInt64($report, $data + 11 * 8)
                $hz = U $header 80
                if ($hz) { $row.ib_last_ms = 1000.0 * (U $report ($data + 12 * 8)) / $hz }
                $row.ib_last_wptr = U $report ($data + 13 * 8)
                $row.ib_polls = U $report ($data + 16 * 8)
                $row.ib_pending_polls = U $report ($data + 17 * 8)
                $row.ib_tlbi_during_flight = U $report ($data + 28 * 8)
                break
            }
        }
        [pscustomobject]$row
    }
    ConvertTo-Json -InputObject @($results) -Depth 6
} finally {
    $file.Dispose()
}
