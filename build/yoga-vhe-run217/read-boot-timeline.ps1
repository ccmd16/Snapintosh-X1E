function Get-YogaBootTimeline([byte[]]$Report) {
    $magicV1 = 0x314d4954544f4f42L
    $magicV2 = 0x324d4954544f4f42L
    $matches = @(
        for ($offset = 0; $offset -le $Report.Length - 32; $offset += 8) {
            if ([BitConverter]::ToUInt64($Report, $offset) -in $magicV1,$magicV2) { $offset }
        }
    )
    if (!$matches.Count) { return $null }
    if ($matches.Count -ne 1) { throw 'Duplicate Yoga boot timeline.' }
    $offset = $matches[0]
    $hasEc = [BitConverter]::ToUInt64($Report, $offset) -eq $magicV2
    $rowBytes = if ($hasEc) { 136 } else { 96 }
    $bytes = [BitConverter]::ToUInt64($Report, $offset + 8)
    $count = [BitConverter]::ToUInt64($Report, $offset + 16)
    $hz = [BitConverter]::ToUInt64($Report, $offset + 24)
    if ($bytes -ne $rowBytes -or $count -gt 32 -or $hz -gt 10000000000L -or
        ($count -gt 0 -and $hz -eq 0) -or $offset + 32 + $count * $rowBytes -gt $Report.Length) {
        throw 'Invalid Yoga boot timeline header.'
    }
    $names = @('elapsed_ticks', 'lock_acquisitions', 'lock_hold_ticks', 'iabort_wait_ticks',
        'iabort_hold_ticks', 'table0_endpoint_hold_ticks', 'page_table_update_entries',
        'shadow_tlb_syncs', 'ans_xhci_read_calls', 'ans_xhci_read_ticks',
        'ans_xhci_write_or_flush_calls', 'ans_xhci_write_or_flush_ticks')
    if ($hasEc) {
        $names += @('undefined_instruction_hold_ticks','hvc_hold_ticks','sysreg_hold_ticks',
            'data_abort_hold_ticks','single_step_hold_ticks')
    }
    $previous = [UInt64[]]::new($names.Count)
    $intervals = @(
        for ($index = 0; $index -lt $count; $index++) {
            $data = $offset + 32 + $index * $rowBytes
            $stop = [BitConverter]::ToUInt64($Report, $data)
            if ($stop -le $previous[0] -or $stop -lt 15 * $hz) {
                throw 'Non-increasing or too early Yoga boot timeline timestamp.'
            }
            $interval = [ordered]@{
                from_s = $previous[0] / [double]$hz
                to_s = $stop / [double]$hz
            }
            $previous[0] = $stop
            for ($field = 1; $field -lt $names.Count; $field++) {
                $value = [BitConverter]::ToUInt64($Report, $data + 8 * $field)
                if ($value -lt $previous[$field]) {
                    throw "Yoga boot timeline counter moved backward $($names[$field])."
                }
                $interval[$names[$field]] = $value - $previous[$field]
                $previous[$field] = $value
            }
            [pscustomobject]$interval
        }
    )
    $timeline = [ordered]@{clock_hz = $hz; intervals = $intervals}
    $aluOffset = $offset + 32 + 32 * $rowBytes
    if ($aluOffset + 32 -le $Report.Length -and
        [BitConverter]::ToUInt64($Report, $aluOffset) -eq 0x31554c4150455453L) {
        $batches = [BitConverter]::ToUInt64($Report, $aluOffset + 8)
        $instructions = [BitConverter]::ToUInt64($Report, $aluOffset + 16)
        $max = [BitConverter]::ToUInt64($Report, $aluOffset + 24)
        if ($max -gt 16 -or ($batches -eq 0) -ne ($max -eq 0) -or
            $instructions -lt $batches -or $instructions -lt $max -or
            [decimal]$instructions -gt [decimal]$batches * [decimal]$max) {
            throw 'Invalid Yoga step ALU counts.'
        }
        $timeline.step_alu = [pscustomobject]@{batches = $batches; instructions = $instructions; max_batch = $max}
    }
    [pscustomobject]$timeline
}
