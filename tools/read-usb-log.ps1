param(
    [string]$OutTxt = "",
    [int]$Slot = -1
)
$ErrorActionPreference = 'Stop'

$SB_MAGIC = [uint64]0x31474F4C50414E53
$ENTRY_MAGIC = [uint64]0x45474F4C50414E53
$PART_START_LBA = [int64]25167872
$SECTOR = 512
$HEADER_BYTES = 4096
$REPORT_BYTES = 65536

$candidates = @(
    @{ Dev = '\\?\Volume{0114761e-34bd-4987-b628-dfa77ce94e86}'; Off = [int64]0; Name = 'SSD P3 Volume GUID (256MiB)' },
    @{ Dev = '\\.\PhysicalDrive2'; Off = [int64]6324224 * $SECTOR; Name = 'SSD Disk2 P3 (256MiB)' },
    @{ Dev = '\\.\PhysicalDrive1'; Off = [int64]6324224 * $SECTOR; Name = 'SSD Disk1 P3 (256MiB)' },
    @{ Dev = '\\.\PhysicalDrive1'; Off = [int64]25167872 * $SECTOR; Name = 'SanDisk Disk1 P2 (1GiB)' },
    @{ Dev = '\\.\E:'; Off = [int64]0; Name = 'Volume E:' }
)
$fs = $null
$partOff = [int64]0
foreach ($c in $candidates) {
    try {
        $tryFs = [System.IO.File]::Open($c.Dev, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
        $trySb = New-Object byte[] $SECTOR
        [void]$tryFs.Seek($c.Off, [System.IO.SeekOrigin]::Begin)
        [void]$tryFs.Read($trySb, 0, $SECTOR)
        if ([BitConverter]::ToUInt64($trySb, 0) -eq $SB_MAGIC) {
            $fs = $tryFs
            $partOff = $c.Off
            Write-Host ("Source         : {0} ({1})" -f $c.Name, $c.Dev)
            break
        }
        $tryFs.Close()
    } catch { }
}
if (-not $fs) {
    Write-Host "No SNAPLOG1 superblock found on SSD (Disk2/1 P3) or SanDisk (Disk1 P2 / E:)."
    exit 1
}

try {
    $sb = New-Object byte[] $SECTOR
    [void]$fs.Seek($partOff, [System.IO.SeekOrigin]::Begin)
    [void]$fs.Read($sb, 0, $SECTOR)
    $magic = [BitConverter]::ToUInt64($sb, 0)
    $ver = [BitConverter]::ToUInt64($sb, 8)
    $slotSec = [BitConverter]::ToUInt32($sb, 16)
    $maxSlots = [BitConverter]::ToUInt32($sb, 20)
    $lastSlot = [BitConverter]::ToUInt64($sb, 24)
    $nextSlot = [BitConverter]::ToUInt64($sb, 32)
    $totalWrites = [BitConverter]::ToUInt64($sb, 40)
    $lastEpoch = [BitConverter]::ToUInt64($sb, 48)
    $lastCons = [BitConverter]::ToUInt64($sb, 56)

    if ($magic -ne $SB_MAGIC) {
        Write-Host ("No SNAPLOG1 superblock found (magic=0x{0:X16})" -f $magic)
        exit 1
    }
    Write-Host ("Superblock: ver={0} total_writes={1} last_slot={2} next_slot={3} max_slots={4} last_console={5}B" -f $ver, $totalWrites, $lastSlot, $nextSlot, $maxSlots, $lastCons)

    $useSlot = if ($Slot -ge 0) { [int64]$Slot } else { [int64]$lastSlot }
    $slotBytes = [int]($slotSec * $SECTOR)
    $raw = New-Object byte[] $slotBytes
    [void]$fs.Seek($partOff + ([int64]512 + $useSlot * [int64]$slotSec) * $SECTOR, [System.IO.SeekOrigin]::Begin)
    $got = 0
    while ($got -lt $slotBytes) {
        $n = $fs.Read($raw, $got, $slotBytes - $got)
        if ($n -le 0) { break }
        $got += $n
    }

    $emagic = [BitConverter]::ToUInt64($raw, 0)
    if ($emagic -ne $ENTRY_MAGIC) {
        Write-Host ("Invalid slot magic: 0x{0:X16}" -f $emagic)
        exit 1
    }
    $ever = [BitConverter]::ToUInt64($raw, 8)
    $seq = [BitConverter]::ToUInt64($raw, 16)
    $epoch = [BitConverter]::ToUInt64($raw, 24)
    $terminal = [BitConverter]::ToUInt64($raw, 32)
    $reportStatus = [BitConverter]::ToUInt64($raw, 40)
    $entered = [BitConverter]::ToUInt64($raw, 48)
    $ptStage = [BitConverter]::ToUInt64($raw, 56)
    $asyncIdx = [BitConverter]::ToUInt64($raw, 64)
    $lastPhase = [BitConverter]::ToUInt64($raw, 72)
    $timerHz = [BitConverter]::ToUInt64($raw, 80)
    $ranTicks = [BitConverter]::ToUInt64($raw, 88)
    $consTotal = [BitConverter]::ToUInt64($raw, 104)
    $consWritten = [BitConverter]::ToUInt64($raw, 112)
    $hasAsync = [BitConverter]::ToUInt64($raw, 120)
    $ranMs = if ($timerHz -gt 0) { [uint64](($ranTicks * 1000) / $timerHz) } else { 0 }

    Write-Host ("=== SNAPLOG ENTRY slot={0} seq={1} ver={2} ===" -f $useSlot, $seq, $ever)
    Write-Host ("Epoch US       : {0}" -f $epoch)
    Write-Host ("Monitor Return : 0x{0:X}  Report Status: 0x{1:X}  Entered: {2}" -f $terminal, $reportStatus, $entered)
    Write-Host ("PT Stage       : {0}  Last Phase: 0x{1:X}  Ran: {2} ms" -f $ptStage, $lastPhase, $ranMs)

    $traps = [BitConverter]::ToUInt64($raw, $HEADER_BYTES + 16)
    $events = [BitConverter]::ToUInt64($raw, $HEADER_BYTES + 24)
    $aborts = [BitConverter]::ToUInt64($raw, $HEADER_BYTES + 32)
    $calls = [BitConverter]::ToUInt64($raw, $HEADER_BYTES + 40)
    $faultEsr = [BitConverter]::ToUInt64($raw, $HEADER_BYTES + 56)
    $excs = [BitConverter]::ToUInt64($raw, $HEADER_BYTES + 64)
    $lastPc = [BitConverter]::ToUInt64($raw, $HEADER_BYTES + 72)
    $lastEsr = [BitConverter]::ToUInt64($raw, $HEADER_BYTES + 80)
    $lastFar = [BitConverter]::ToUInt64($raw, $HEADER_BYTES + 88)
    Write-Host ("Traps          : {0}  Events: {1}  Aborts: {2}  Calls: {3}  Exceptions: {4}" -f $traps, $events, $aborts, $calls, $excs)
    Write-Host ("Last PC        : 0x{0:X16}  ESR: 0x{1:X16}  FAR: 0x{2:X16}  FaultESR: 0x{3:X}" -f $lastPc, $lastEsr, $lastFar, $faultEsr)

    if ($hasAsync -ne 0) {
        $stopLr = [BitConverter]::ToUInt64($raw, 320 + 31 * 8)
        $stopSp = [BitConverter]::ToUInt64($raw, 320 + 32 * 8)
        $stopSpsr = [BitConverter]::ToUInt64($raw, 320 + 33 * 8)
        $stopPc = [BitConverter]::ToUInt64($raw, 320 + 34 * 8)
        $stopEsr = [BitConverter]::ToUInt64($raw, 320 + 35 * 8)
        $stopFar = [BitConverter]::ToUInt64($raw, 320 + 36 * 8)
        Write-Host ("Stop PC        : 0x{0:X16}  LR: 0x{1:X16}  SP: 0x{2:X16}" -f $stopPc, $stopLr, $stopSp)
        Write-Host ("Stop SPSR      : 0x{0:X16}  ESR: 0x{1:X16}  FAR: 0x{2:X16}" -f $stopSpsr, $stopEsr, $stopFar)
        for ($off = $HEADER_BYTES; $off -lt $HEADER_BYTES + $REPORT_BYTES - 40; $off += 8) {
            if ([BitConverter]::ToUInt64($raw, $off) -eq 2 -and [BitConverter]::ToUInt64($raw, $off + 8) -eq $stopPc) {
                $s2Ipa = [BitConverter]::ToUInt64($raw, $off + 16)
                $s2Esr = [BitConverter]::ToUInt64($raw, $off + 24)
                $s2Far = [BitConverter]::ToUInt64($raw, $off + 32)
                Write-Host ("S2 Fault (EV=2): PC=0x{0:X16}  IPA=0x{1:X16}  ESR=0x{2:X16}  FAR=0x{3:X16}" -f $stopPc, $s2Ipa, $s2Esr, $s2Far)
                break
            }
        }
    }

    $svcBase = $HEADER_BYTES + (2 + 4746) * 8
    $acqs = for ($i = 0; $i -lt 6; $i++) { [BitConverter]::ToUInt64($raw, $svcBase + (2 + $i * 2) * 8) }
    $svcBase12 = $HEADER_BYTES + (2 + 4818) * 8
    $acqs12 = for ($i = 0; $i -lt 12; $i++) { [BitConverter]::ToUInt64($raw, $svcBase12 + (2 + $i * 2) * 8) }
    Write-Host ("SMP6 ACQ       : " + ($acqs -join " / "))
    if (($acqs12 | Measure-Object -Sum).Sum -gt 0 -and ($acqs | Measure-Object -Sum).Sum -eq 0) {
        Write-Host ("SMP12 ACQ      : " + ($acqs12 -join " / "))
    }
    Write-Host ("Console Bytes  : {0} captured (of {1} total)" -f $consWritten, $consTotal)

    $consText = [System.Text.Encoding]::UTF8.GetString($raw, $HEADER_BYTES + $REPORT_BYTES, [int]$consWritten)
    if ($OutTxt) {
        $parent = Split-Path -Parent $OutTxt
        if ($parent) { New-Item -ItemType Directory -Force -Path $parent | Out-Null }
        [System.IO.File]::WriteAllText($OutTxt, $consText, [System.Text.Encoding]::UTF8)
        Write-Host ("Saved full XNU console log -> {0}" -f $OutTxt)
    } else {
        $lines = $consText -split "`r?`n"
        Write-Host "`n--- Last 25 lines of XNU console ---"
        $lines | Select-Object -Last 25 | ForEach-Object { Write-Host $_ }
    }
} finally {
    if ($fs) { $fs.Close() }
}
