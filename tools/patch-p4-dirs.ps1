$ErrorActionPreference = 'Stop'

# Safe 16 KiB APFS Preboot/Data directory patcher for Disk 1 (. thinkplus USB SSD) Partition 4.
$ExpectedGuid = '{992ef378-40a7-4144-bf74-92c243ebcfc9}'
$ExpectedStartLba = [int64]6848512
$Sector = [int64]512
$ApfsBaseRel = [int64]513 * 1024 * 1024
$PatchDir = 'C:\Users\12\Documents\工程机\Snapintosh-X1E\build\yoga-vhe-run117'
$ManifestPath = Join-Path $PatchDir 'p4-dirs-patch.json'
$BlobPath = Join-Path $PatchDir 'p4-dirs-blocks.bin'
$BackupPath = Join-Path $PatchDir 'p4-dirs-orig-backup.bin'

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

$manifest = Get-Content -Raw $ManifestPath | ConvertFrom-Json
$blob = [System.IO.File]::ReadAllBytes($BlobPath)
$sha = [System.Security.Cryptography.SHA256]::Create()
function Get-BytesSha([byte[]]$b) { return ([BitConverter]::ToString($sha.ComputeHash($b))).Replace('-', '').ToLower() }

$p4BaseByte = $p4.Offset + $ApfsBaseRel
$fs = [System.IO.File]::Open('\\.\PhysicalDrive1', [System.IO.FileMode]::Open, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::ReadWrite)
try {
    $origAll = New-Object System.Collections.Generic.List[byte]
    $alreadyPatched = $true
    $allOrig = $true
    foreach ($m in $manifest) {
        $buf = New-Object byte[] 4096
        $pos = $p4BaseByte + ([int64]$m.apfs_block * 4096)
        [void]$fs.Seek($pos, [System.IO.SeekOrigin]::Begin)
        [void]$fs.Read($buf, 0, 4096)
        $h = Get-BytesSha $buf
        if ($h -ne $m.orig_sha256) { $allOrig = $false }
        if ($h -ne $m.new_sha256) { $alreadyPatched = $false }
        $origAll.AddRange($buf)
    }
    if ($alreadyPatched) {
        Write-Host "Partition 4 Preboot/Data directories are ALREADY patched and verified."
        exit 0
    }
    if (-not $allOrig) {
        throw "SAFETY ABORT: existing APFS blocks do not match expected pre-patch SHA-256!"
    }

    [System.IO.File]::WriteAllBytes($BackupPath, $origAll.ToArray())
    foreach ($m in $manifest) {
        $patchBlk = New-Object byte[] 4096
        [Array]::Copy($blob, [int]$m.blob_offset, $patchBlk, 0, 4096)
        $pos = $p4BaseByte + ([int64]$m.apfs_block * 4096)
        [void]$fs.Seek($pos, [System.IO.SeekOrigin]::Begin)
        $fs.Write($patchBlk, 0, 4096)
    }
    $fs.Flush()

    foreach ($m in $manifest) {
        $chk = New-Object byte[] 4096
        $pos = $p4BaseByte + ([int64]$m.apfs_block * 4096)
        [void]$fs.Seek($pos, [System.IO.SeekOrigin]::Begin)
        [void]$fs.Read($chk, 0, 4096)
        $h = Get-BytesSha $chk
        if ($h -ne $m.new_sha256) { throw "VERIFY FAILED for $($m.name)" }
        Write-Host ("  OK {0,-12} blk={1,7} sha256={2}" -f $m.name, $m.apfs_block, $h.Substring(0,16))
    }
    Write-Host "=== APFS Preboot/Data directory patch (16 KiB) APPLIED & VERIFIED PASS ==="
} finally {
    $fs.Close()
}
