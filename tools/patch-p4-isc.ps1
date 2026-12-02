$ErrorActionPreference = 'Stop'

# Safe 3-role iSC APFS container updater for Disk 1 (. thinkplus USB SSD) Partition 4 (+1 MiB).
# Adds empty Preboot (role 16) and Hardware (role 320) volumes alongside Snapintosh-xART (role 256)
# to eliminate the 60-second mount-phase-1 timeout.
# Triple-checks USB BusType, FriendlyName, Partition 4 GUID & StartLBA, NXSB magic at +1 MiB,
# backs up original 360 blocks (1.44 MiB), writes verified 3-role blocks, and verifies SHA-256.

$ExpectedGuid = '{992ef378-40a7-4144-bf74-92c243ebcfc9}'
$ExpectedStartLba = [int64]6848512
$Sector = [int64]512
$IscBaseRel = [int64]1 * 1024 * 1024  # +1 MiB inside Partition 4
$PatchDir = 'C:\Users\12\Documents\工程机\Snapintosh-X1E\build\yoga-vhe-run162'
$BlobPath = Join-Path $PatchDir 'isc-3role-360blks.bin'
$BackupPath = Join-Path $PatchDir 'isc-orig-backup-360blks.bin'

$disk = Get-Disk -Number 1
if ($disk.BusType -ne 'USB' -or $disk.FriendlyName -notmatch 'thinkplus') {
    throw "SAFETY ABORT: Disk 1 is not thinkplus USB SSD (BusType=$($disk.BusType), Name=$($disk.FriendlyName))"
}
$p4 = Get-Partition -DiskNumber 1 -PartitionNumber 4
$startLba = [int64]($p4.Offset / $Sector)
if ($p4.Guid.ToLower() -ne $ExpectedGuid.ToLower() -or $startLba -ne $ExpectedStartLba) {
    throw "SAFETY ABORT: Partition 4 mismatch (Guid=$($p4.Guid), StartLBA=$startLba)"
}
Write-Host ("Verified Disk 1 ({0}, USB) Partition 4 GUID={1} StartLBA={2}" -f $disk.FriendlyName, $p4.Guid, $startLba)

$blob = [System.IO.File]::ReadAllBytes($BlobPath)
if ($blob.Length -ne 360 * 4096) {
    throw "SAFETY ABORT: unexpected blob size $($blob.Length)"
}
$sha = [System.Security.Cryptography.SHA256]::Create()
$expectedSha = ([BitConverter]::ToString($sha.ComputeHash($blob))).Replace('-', '').ToLower()

$iscByte = $p4.Offset + $IscBaseRel
$fs = [System.IO.File]::Open('\\.\PhysicalDrive1', [System.IO.FileMode]::Open, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::ReadWrite)
try {
    $orig = New-Object byte[] ($blob.Length)
    [void]$fs.Seek($iscByte, [System.IO.SeekOrigin]::Begin)
    $n = $fs.Read($orig, 0, $orig.Length)
    if ($n -ne $orig.Length) { throw "Short read: $n" }

    $magic = [System.Text.Encoding]::ASCII.GetString($orig, 32, 4)
    $blkCount = [BitConverter]::ToUInt64($orig, 40)
    if ($magic -ne 'NXSB' -or $blkCount -ne 32768) {
        throw "SAFETY ABORT: expected 128 MiB iSC NXSB at +1 MiB, got magic='$magic' blkCount=$blkCount"
    }

    $origSha = ([BitConverter]::ToString($sha.ComputeHash($orig))).Replace('-', '').ToLower()
    if ($origSha -eq $expectedSha) {
        Write-Host "iSC 3-role container is ALREADY patched and verified (SHA-256 $expectedSha)."
        exit 0
    }

    if (-not (Test-Path $BackupPath)) {
        [System.IO.File]::WriteAllBytes($BackupPath, $orig)
        Write-Host "Backed up original iSC 360 blocks (1.44 MiB) -> $BackupPath"
    }

    [void]$fs.Seek($iscByte, [System.IO.SeekOrigin]::Begin)
    $fs.Write($blob, 0, $blob.Length)
    $fs.Flush()

    $chk = New-Object byte[] ($blob.Length)
    [void]$fs.Seek($iscByte, [System.IO.SeekOrigin]::Begin)
    [void]$fs.Read($chk, 0, $chk.Length)
    $chkSha = ([BitConverter]::ToString($sha.ComputeHash($chk))).Replace('-', '').ToLower()
    if ($chkSha -ne $expectedSha) {
        throw "VERIFY FAILED: got $chkSha, expected $expectedSha"
    }
    Write-Host "=== iSC 3-role APFS patch (xART + Preboot + Hardware, 360 blocks) APPLIED & VERIFIED PASS ==="
    Write-Host "SHA-256: $chkSha"
} finally {
    $fs.Close()
}
