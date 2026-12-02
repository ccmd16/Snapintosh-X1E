$ErrorActionPreference = 'Stop'

# Safe 92 KiB APFS Preboot/Data/VM volume patcher for Disk 1 (. thinkplus USB SSD) Partition 4.
# Triple-checks USB BusType, FriendlyName, Partition 4 GUID & StartLBA, verifies original
# block SHA-256 before writing, backs up original 23 blocks, and verifies written SHA-256.

$ExpectedGuid = '{992ef378-40a7-4144-bf74-92c243ebcfc9}'
$ExpectedStartLba = [int64]6848512
$Sector = [int64]512
$ApfsBaseRel = [int64]513 * 1024 * 1024  # +513 MiB inside Partition 4
$PatchDir = 'C:\Users\12\Documents\工程机\Snapintosh-X1E\build\yoga-vhe-run116'
$ManifestPath = Join-Path $PatchDir 'p4-volumes-patch.json'
$BlobPath = Join-Path $PatchDir 'p4-volumes-blocks.bin'
$BackupPath = Join-Path $PatchDir 'p4-volumes-orig-backup.bin'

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

function Get-BytesSha([byte[]]$b) {
    return ([BitConverter]::ToString($sha.ComputeHash($b))).Replace('-', '').ToLower()
}

$p4BaseByte = $p4.Offset + $ApfsBaseRel
$fs = [System.IO.File]::Open('\\.\PhysicalDrive1', [System.IO.FileMode]::Open, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::ReadWrite)
try {
    $nx = New-Object byte[] 4096
    [void]$fs.Seek($p4BaseByte, [System.IO.SeekOrigin]::Begin)
    [void]$fs.Read($nx, 0, 4096)
    $magic = [System.Text.Encoding]::ASCII.GetString($nx, 32, 4)
    if ($magic -ne 'NXSB') { throw "SAFETY ABORT: expected NXSB at +513 MiB, got '$magic'" }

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
        Write-Host "Partition 4 APFS Preboot/Data/VM volumes are ALREADY patched and verified."
        exit 0
    }
    if (-not $allOrig) {
        throw "SAFETY ABORT: existing APFS blocks do not match expected pre-patch SHA-256!"
    }

    [System.IO.File]::WriteAllBytes($BackupPath, $origAll.ToArray())
    Write-Host "Backed up original 23 blocks (92 KiB) -> $BackupPath"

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
        if ($h -ne $m.new_sha256) {
            throw "VERIFY FAILED for $($m.name) blk=$($m.apfs_block)"
        }
    }
    Write-Host "=== APFS Preboot/Data/VM patch (23 blocks, 92 KiB) APPLIED & VERIFIED PASS ==="
} finally {
    $fs.Close()
}
