# SPDX-License-Identifier: MIT
# Safe raw writer for Disk 1 (. thinkplus USB SSD) Partition 4 ONLY.
# Triple-checks BusType=USB, FriendlyName~thinkplus, Partition 4 GUID and StartLBA=6848512.
# NEVER touches Disk 0 (internal NVMe) or Partitions 1, 2, 3.
param(
    [string]$IscPath = "C:\Users\12\Documents\工程机\Snapintosh-X1E\build\yoga-vhe-run66\isc-xart.apfs",
    [string]$OsPath  = "D:\snapintosh-26A428-os\043-70867-635.dmg"
)
$ErrorActionPreference = "Stop"

$ExpectedGuid = "{992ef378-40a7-4144-bf74-92c243ebcfc9}"
$ExpectedStartLba = [int64]6848512
$ExpectedOffset = $ExpectedStartLba * 512

$disk = Get-Disk -Number 1
if ($disk.BusType -ne "USB" -or $disk.FriendlyName -notmatch "thinkplus") {
    throw "SAFETY ABORT: Disk 1 is '$($disk.FriendlyName)' (BusType=$($disk.BusType)), NOT thinkplus USB SSD!"
}
$part = Get-Partition -DiskNumber 1 -PartitionNumber 4
if ($part.Guid.ToLower() -ne $ExpectedGuid.ToLower() -or $part.Offset -ne $ExpectedOffset) {
    throw "SAFETY ABORT: Disk 1 P4 mismatch! Guid=$($part.Guid) Offset=$($part.Offset)"
}
$iscLen = (Get-Item $IscPath).Length
$osLen  = (Get-Item $OsPath).Length
$iscOff = [int64]1 * 1024 * 1024          # +1 MiB inside P4
$osOff  = [int64]513 * 1024 * 1024        # +513 MiB inside P4
if ($osOff + $osLen -gt $part.Size) {
    throw "SAFETY ABORT: OS image ($osLen B) at +513 MiB exceeds P4 size ($($part.Size) B)!"
}

Write-Host "=== Verified Target: Disk 1 ($($disk.FriendlyName)) Partition 4 ==="
Write-Host "  GUID     : $($part.Guid)"
Write-Host "  StartLBA : $ExpectedStartLba (Offset $ExpectedOffset)"
Write-Host "  ISC      : $IscPath ($iscLen B) -> P4 +1 MiB"
Write-Host "  OS APFS  : $OsPath ($osLen B) -> P4 +513 MiB"

$volPath = "\\?\Volume$($part.Guid)"
# Offline/lock check: open PhysicalDrive1? No, Volume GUID handle is strictly bounded to Partition 4!
$dst = [System.IO.File]::Open($volPath, [System.IO.FileMode]::Open, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::ReadWrite)
try {
    $buf = New-Object byte[] (16 * 1024 * 1024)

    function Write-StreamAt([string]$srcPath, [int64]$targetOffset, [string]$label) {
        $src = [System.IO.File]::OpenRead($srcPath)
        try {
            $total = $src.Length
            [void]$dst.Seek($targetOffset, [System.IO.SeekOrigin]::Begin)
            $done = [int64]0
            $sw = [System.Diagnostics.Stopwatch]::StartNew()
            while ($done -lt $total) {
                $n = $src.Read($buf, 0, $buf.Length)
                if ($n -le 0) { break }
                $dst.Write($buf, 0, $n)
                $done += $n
                if (($done % (1024 * 1024 * 1024)) -eq 0 -or $done -eq $total) {
                    $mbps = [math]::Round(($done / 1MB) / [math]::Max($sw.Elapsed.TotalSeconds, 0.001), 1)
                    Write-Host ("  [{0}] {1:N1} / {2:N1} MiB ({3} MB/s)" -f $label, ($done / 1MB), ($total / 1MB), $mbps)
                }
            }
            $dst.Flush()
        } finally {
            $src.Close()
        }
    }

    Write-StreamAt $IscPath $iscOff "ISC"
    Write-StreamAt $OsPath  $osOff  "OS-APFS"

    # Quick readback magic verification ("NXSB" at +32 of both containers)
    $chk = New-Object byte[] 4096
    [void]$dst.Seek($iscOff, [System.IO.SeekOrigin]::Begin); [void]$dst.Read($chk, 0, 4096)
    $m1 = [System.Text.Encoding]::ASCII.GetString($chk, 32, 4)
    [void]$dst.Seek($osOff, [System.IO.SeekOrigin]::Begin); [void]$dst.Read($chk, 0, 4096)
    $m2 = [System.Text.Encoding]::ASCII.GetString($chk, 32, 4)
    Write-Host "=== Readback Magic Check: ISC='$m1' OS-APFS='$m2' ==="
    if ($m1 -ne "NXSB" -or $m2 -ne "NXSB") { throw "Readback magic verification FAILED!" }
    Write-Host "=== SUCCESS: Partition 4 flashed & verified! ==="
} finally {
    $dst.Close()
}
