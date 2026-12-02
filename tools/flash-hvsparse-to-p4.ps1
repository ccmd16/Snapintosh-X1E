# SPDX-License-Identifier: MIT
# Safe streaming flasher: Henge disk.img.hvsparse -> Disk 1 (. thinkplus USB SSD) Partition 4 ONLY.
#
# Safety guarantees:
#   1. Requires Administrator PowerShell (unless -DryRun).
#   2. Triple-checks Disk 1 BusType=USB, FriendlyName~thinkplus, P4 GUID & StartLBA=6848512.
#   3. Opens \\?\Volume{992ef378-40a7-4144-bf74-92c243ebcfc9} (kernel-bounded to Partition 4).
#   4. Streams non-zero APFS container records directly from .hvsparse to P4 +513 MiB (no 64 GiB temp file).
param(
    [Parameter(Mandatory = $true)]
    [string]$HvSparsePath,
    [string]$IscPath = "C:\Users\12\Documents\工程机\Snapintosh-X1E\build\yoga-vhe-run66\isc-xart.apfs",
    [switch]$DryRun
)
$ErrorActionPreference = "Stop"

$ExpectedGuid     = "{992ef378-40a7-4144-bf74-92c243ebcfc9}"
$ExpectedStartLba = [int64]6848512
$ExpectedOffset   = $ExpectedStartLba * 512
$IscTargetOff     = [int64]1 * 1024 * 1024
$OsTargetOff      = [int64]513 * 1024 * 1024
$ApfsTypeGuid     = [Guid]"7c3457ef-0000-11aa-aa11-00306543ecac"

if (-not (Test-Path -LiteralPath $HvSparsePath)) {
    throw "HvSparse image not found: $HvSparsePath"
}
if (-not (Test-Path -LiteralPath $IscPath)) {
    throw "ISC APFS image not found: $IscPath"
}

if (-not $DryRun) {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    $pr = New-Object Security.Principal.WindowsPrincipal($id)
    if (-not $pr.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        throw "请以管理员身份运行 PowerShell (Run as Administrator) 再执行刷盘脚本！"
    }
}

# --- Step 1: Index HVSPARSE records & locate GPT APFS Container partition ---
$src = [System.IO.File]::Open($HvSparsePath, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::Read)
try {
    $hdr = New-Object byte[] 16
    if ($src.Read($hdr, 0, 16) -ne 16) { throw "Truncated HVSPARSE header" }
    $magic = [System.Text.Encoding]::ASCII.GetString($hdr, 0, 8)
    if ($magic -ne "HVSPARSE") {
        throw "Invalid magic '$magic' (expected 'HVSPARSE')."
    }
    $logicalSize = [BitConverter]::ToInt64($hdr, 8)

    $records = New-Object 'System.Collections.Generic.List[object]'
    $recHdr = New-Object byte[] 16
    $pos = [int64]16
    $fileLen = $src.Length
    $totalData = [int64]0
    while ($pos + 16 -le $fileLen) {
        [void]$src.Seek($pos, [System.IO.SeekOrigin]::Begin)
        if ($src.Read($recHdr, 0, 16) -lt 16) { break }
        $rOff = [BitConverter]::ToInt64($recHdr, 0)
        $rLen = [BitConverter]::ToInt64($recHdr, 8)
        if ($rLen -eq 0) { break }
        $dataOff = $pos + 16
        if ($dataOff + $rLen -gt $fileLen) {
            throw "Truncated HVSPARSE record at file offset $pos (need $rLen bytes)"
        }
        $records.Add([PSCustomObject]@{ Offset = $rOff; Length = $rLen; FileOff = $dataOff })
        $totalData += $rLen
        $pos = $dataOff + $rLen
    }

    function Read-SparseRange([int64]$offset, [int]$length) {
        $out = New-Object byte[] $length
        $end = $offset + $length
        foreach ($r in $records) {
            $rEnd = $r.Offset + $r.Length
            if ($r.Offset -lt $end -and $rEnd -gt $offset) {
                $lo = [Math]::Max($offset, $r.Offset)
                $hi = [Math]::Min($end, $rEnd)
                $cnt = [int]($hi - $lo)
                [void]$src.Seek($r.FileOff + ($lo - $r.Offset), [System.IO.SeekOrigin]::Begin)
                $got = 0
                while ($got -lt $cnt) {
                    $n = $src.Read($out, [int]($lo - $offset) + $got, $cnt - $got)
                    if ($n -le 0) { throw "Unexpected EOF reading HVSPARSE" }
                    $got += $n
                }
            }
        }
        return $out
    }

    # Auto-detect 4096B or 512B GPT
    $apfsOff = [int64]-1
    $apfsSize = [int64]0
    $gptSec = 0
    foreach ($sec in @(4096, 512)) {
        $g = Read-SparseRange $sec 92
        if ([System.Text.Encoding]::ASCII.GetString($g, 0, 8) -eq "EFI PART") {
            $gptSec = $sec
            $partLba = [BitConverter]::ToInt64($g, 72)
            $numParts = [BitConverter]::ToInt32($g, 80)
            $entSize = [BitConverter]::ToInt32($g, 84)
            $tbl = Read-SparseRange ($partLba * $sec) ($numParts * $entSize)
            for ($i = 0; $i -lt $numParts; $i++) {
                $base = $i * $entSize
                $tb = New-Object byte[] 16
                [Array]::Copy($tbl, $base, $tb, 0, 16)
                $tGuid = [Guid]::new($tb)
                if ($tGuid -eq $ApfsTypeGuid) {
                    $firstLba = [BitConverter]::ToInt64($tbl, $base + 32)
                    $lastLba  = [BitConverter]::ToInt64($tbl, $base + 40)
                    $apfsOff  = $firstLba * $sec
                    $apfsSize = ($lastLba - $firstLba + 1) * $sec
                    break
                }
            }
            break
        }
    }
    if ($apfsOff -lt 0) {
        throw "No Apple APFS Container partition found in GPT of $HvSparsePath"
    }

    # Count bytes to stream from APFS partition
    $apfsEnd = $apfsOff + $apfsSize
    $streamRecords = New-Object 'System.Collections.Generic.List[object]'
    $streamBytes = [int64]0
    foreach ($r in $records) {
        $rEnd = $r.Offset + $r.Length
        if ($r.Offset -lt $apfsEnd -and $rEnd -gt $apfsOff) {
            $lo = [Math]::Max($apfsOff, $r.Offset)
            $hi = [Math]::Min($apfsEnd, $rEnd)
            $len = $hi - $lo
            $streamRecords.Add([PSCustomObject]@{
                FileOff   = $r.FileOff + ($lo - $r.Offset)
                TargetOff = $OsTargetOff + ($lo - $apfsOff)
                Length    = $len
            })
            $streamBytes += $len
        }
    }

    $iscLen = (Get-Item -LiteralPath $IscPath).Length
    Write-Host "=== HVSPARSE Source Verified ==="
    Write-Host ("  File          : {0}" -f $HvSparsePath)
    Write-Host ("  Logical Size  : {0:N2} GiB (non-zero {1:N2} GiB across {2} records)" -f ($logicalSize / 1GB), ($totalData / 1GB), $records.Count)
    Write-Host ("  GPT Sector    : {0} B" -f $gptSec)
    Write-Host ("  APFS Source   : offset=0x{0:X}, size={1:N2} GiB" -f $apfsOff, ($apfsSize / 1GB))
    Write-Host ("  APFS To Write : {0:N2} GiB across {1} non-zero runs -> P4 +513 MiB" -f ($streamBytes / 1GB), $streamRecords.Count)
    Write-Host ("  ISC To Write  : {0} bytes -> P4 +1 MiB" -f $iscLen)

    if ($DryRun) {
        Write-Host "=== DRY RUN COMPLETE (no disk touched) ==="
        return
    }

    # --- Step 2: Triple-check Disk 1 Partition 4 ---
    $disk = Get-Disk -Number 1
    if ($disk.BusType -ne "USB" -or $disk.FriendlyName -notmatch "thinkplus") {
        throw "SAFETY ABORT: Disk 1 is '$($disk.FriendlyName)' (BusType=$($disk.BusType)), NOT thinkplus USB SSD!"
    }
    $part = Get-Partition -DiskNumber 1 -PartitionNumber 4
    if ($part.Guid.ToLower() -ne $ExpectedGuid.ToLower() -or $part.Offset -ne $ExpectedOffset) {
        throw "SAFETY ABORT: Disk 1 P4 mismatch! Guid=$($part.Guid) Offset=$($part.Offset)"
    }
    if ($OsTargetOff + $apfsSize -gt $part.Size) {
        throw "SAFETY ABORT: APFS container ($apfsSize B) at +513 MiB exceeds P4 size ($($part.Size) B)!"
    }

    Write-Host "=== Verified Target: Disk 1 ($($disk.FriendlyName)) Partition 4 ==="
    Write-Host "  GUID     : $($part.Guid)"
    Write-Host "  StartLBA : $ExpectedStartLba (Offset $ExpectedOffset)"

    $volPath = "\\?\Volume$($part.Guid)"
    $dst = [System.IO.File]::Open($volPath, [System.IO.FileMode]::Open, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::ReadWrite)
    try {
        $buf = New-Object byte[] (8 * 1024 * 1024)

        # 2a. Write ISC at +1 MiB
        $iscSrc = [System.IO.File]::OpenRead($IscPath)
        try {
            [void]$dst.Seek($IscTargetOff, [System.IO.SeekOrigin]::Begin)
            while (($n = $iscSrc.Read($buf, 0, $buf.Length)) -gt 0) {
                $dst.Write($buf, 0, $n)
            }
            $dst.Flush()
            Write-Host "  [ISC] Flashed $iscLen bytes to P4 +1 MiB."
        } finally {
            $iscSrc.Close()
        }

        # 2b. Zero first 16 MiB of +513 MiB to wipe any stale superblock/checkpoint blocks
        [Array]::Clear($buf, 0, $buf.Length)
        [void]$dst.Seek($OsTargetOff, [System.IO.SeekOrigin]::Begin)
        $dst.Write($buf, 0, $buf.Length)
        $dst.Write($buf, 0, $buf.Length)
        $dst.Flush()

        # 2c. Stream all non-zero APFS runs
        $done = [int64]0
        $nextReport = [int64]512 * 1024 * 1024
        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        foreach ($sr in $streamRecords) {
            [void]$src.Seek($sr.FileOff, [System.IO.SeekOrigin]::Begin)
            [void]$dst.Seek($sr.TargetOff, [System.IO.SeekOrigin]::Begin)
            $rem = $sr.Length
            while ($rem -gt 0) {
                $want = [int][Math]::Min($rem, $buf.Length)
                $got = 0
                while ($got -lt $want) {
                    $n = $src.Read($buf, $got, $want - $got)
                    if ($n -le 0) { throw "Unexpected EOF streaming HVSPARSE" }
                    $got += $n
                }
                $dst.Write($buf, 0, $want)
                $rem -= $want
                $done += $want
            }
            if ($done -ge $nextReport -or $done -eq $streamBytes) {
                $pct = [math]::Round(100.0 * $done / [Math]::Max($streamBytes, 1), 1)
                $mbps = [math]::Round(($done / 1MB) / [math]::Max($sw.Elapsed.TotalSeconds, 0.001), 1)
                Write-Host ("  [OS-APFS] {0:N1} / {1:N1} MiB ({2}%, {3} MB/s)" -f ($done / 1MB), ($streamBytes / 1MB), $pct, $mbps)
                $nextReport += 512 * 1024 * 1024
            }
        }
        $dst.Flush()

        # 2d. Readback magic check
        $chk = New-Object byte[] 4096
        [void]$dst.Seek($IscTargetOff, [System.IO.SeekOrigin]::Begin); [void]$dst.Read($chk, 0, 4096)
        $m1 = [System.Text.Encoding]::ASCII.GetString($chk, 32, 4)
        [void]$dst.Seek($OsTargetOff, [System.IO.SeekOrigin]::Begin); [void]$dst.Read($chk, 0, 4096)
        $m2 = [System.Text.Encoding]::ASCII.GetString($chk, 32, 4)
        Write-Host "=== Readback Magic Check: ISC='$m1' OS-APFS='$m2' ==="
        if ($m1 -ne "NXSB" -or $m2 -ne "NXSB") {
            throw "Readback magic verification FAILED!"
        }
        Write-Host "=== SUCCESS: Partition 4 flashed & verified! ==="
    } finally {
        $dst.Close()
    }
} finally {
    $src.Close()
}
